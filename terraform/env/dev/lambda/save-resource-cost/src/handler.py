import base64
import binascii
import hashlib
import hmac
import json
import os
import time
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, quote, urlencode, urljoin, urlparse
from urllib.request import Request, urlopen


HCP_API_BASE_URL = "https://app.terraform.io/api/v2"
RESOURCE_FLAG_NAMES = (
    "resource_flag_api_tasks_enabled",
    "resource_flag_api_stack_enabled",
    "resource_flag_frontend_edge_enabled",
    "resource_flag_s3_enabled",
    "resource_flag_rds_enabled",
)
HTTP_TIMEOUT_SECONDS = 2
SLACK_REQUEST_MAX_AGE_SECONDS = 300


class CommandError(Exception):
    pass


class IntegrationError(Exception):
    pass


def _required_env(name):
    value = os.environ.get(name)
    if not value:
        raise IntegrationError(f"Lambda environment variable {name} is not configured.")
    return value


def _json_response(status_code, response_type, text):
    return {
        "statusCode": status_code,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(
            {"response_type": response_type, "text": text},
            ensure_ascii=False,
        ),
    }


def _verify_slack_request(headers, raw_body, signing_secret, now=None):
    timestamp = headers.get("x-slack-request-timestamp")
    signature = headers.get("x-slack-signature")
    if not timestamp or not signature:
        return False

    try:
        request_time = int(timestamp)
    except ValueError:
        return False

    current_time = int(time.time()) if now is None else now
    if abs(current_time - request_time) > SLACK_REQUEST_MAX_AGE_SECONDS:
        return False

    base_string = f"v0:{timestamp}:{raw_body}".encode("utf-8")
    digest = hmac.new(
        signing_secret.encode("utf-8"),
        base_string,
        hashlib.sha256,
    ).hexdigest()
    expected_signature = f"v0={digest}"
    return hmac.compare_digest(expected_signature, signature)


def _parse_command(command_name, text):
    tokens = text.strip().split()
    slash_command = command_name.strip().split(" ", 1)[0]
    if slash_command == "/delete-all":
        if not tokens:
            return ("delete_all", None, None)
        raise CommandError(
            "使い方: `/delete-all`、`/show-flags`、`/set <resource_flag_name> <true|false>`"
        )

    if slash_command == "/show-flags":
        if not tokens:
            return ("show_flags", None, None)
        raise CommandError(
            "使い方: `/delete-all`、`/show-flags`、`/set <resource_flag_name> <true|false>`"
        )

    if slash_command == "/set":
        tokens.insert(0, slash_command[1:])

    if not tokens:
        raise CommandError(
            "使い方: `/delete-all`、`/show-flags`、`/set <resource_flag_name> <true|false>`"
        )

    action = tokens[0].lower()
    if action == "delete-all" and len(tokens) == 1:
        return ("delete_all", None, None)

    if action == "show-flags" and len(tokens) == 1:
        return ("show_flags", None, None)

    if action == "set" and len(tokens) == 3:
        flag_name = tokens[1]
        flag_value = tokens[2].lower()
        if flag_name not in RESOURCE_FLAG_NAMES:
            raise CommandError(
                "不明なフラグです。指定可能な名前: "
                + ", ".join(RESOURCE_FLAG_NAMES)
            )
        if flag_value not in {"true", "false"}:
            raise CommandError("値には`true`または`false`を指定してください。")
        return ("set_flag", flag_name, flag_value)

    raise CommandError(
        "使い方: `/delete-all`、`/show-flags`、`/set <resource_flag_name> <true|false>`"
    )


def _request_json(method, url, token, payload, service_name):
    body = None
    headers = {"Accept": "application/vnd.api+json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if payload is not None:
        body = json.dumps(payload).encode("utf-8")
        headers["Content-Type"] = "application/vnd.api+json"

    request = Request(url, data=body, headers=headers, method=method)
    try:
        with urlopen(request, timeout=HTTP_TIMEOUT_SECONDS) as response:
            response_body = response.read()
    except HTTPError as error:
        raise IntegrationError(
            f"{service_name} returned HTTP {error.code}."
        ) from error
    except (URLError, TimeoutError) as error:
        raise IntegrationError(f"{service_name} request failed.") from error

    if not response_body:
        return {}
    try:
        return json.loads(response_body)
    except json.JSONDecodeError as error:
        raise IntegrationError(f"{service_name} returned invalid JSON.") from error


def _workspace_variables():
    token = _required_env("HCP_TERRAFORM_TOKEN")
    organization = quote(_required_env("HCP_TERRAFORM_ORGANIZATION"), safe="")
    workspace_name = quote(
        _required_env("HCP_TERRAFORM_WORKSPACE_NAME"),
        safe="",
    )
    workspace_url = (
        f"{HCP_API_BASE_URL}/organizations/{organization}/workspaces/{workspace_name}"
    )
    workspace = _request_json("GET", workspace_url, token, None, "HCP Terraform")
    workspace_id = workspace.get("data", {}).get("id")
    if not workspace_id:
        raise IntegrationError("HCP Terraform did not return a workspace ID.")

    variables_url = f"{HCP_API_BASE_URL}/workspaces/{quote(workspace_id, safe='')}/vars"
    variables = {}
    while variables_url:
        result = _request_json(
            "GET",
            variables_url,
            token,
            None,
            "HCP Terraform",
        )
        for variable in result.get("data", []):
            attributes = variable.get("attributes", {})
            key = attributes.get("key")
            if key in RESOURCE_FLAG_NAMES:
                variables[key] = variable
        next_page = result.get("links", {}).get("next")
        variables_url = urljoin(variables_url, next_page) if next_page else None

    missing = [name for name in RESOURCE_FLAG_NAMES if name not in variables]
    if missing:
        raise IntegrationError(
            "HCP Terraform workspace is missing flag variables: "
            + ", ".join(missing)
        )
    return token, workspace_id, variables


def _flag_values(variables):
    values = {}
    for name in RESOURCE_FLAG_NAMES:
        attributes = variables[name].get("attributes", {})
        value = attributes.get("value")
        if (
            attributes.get("category") != "terraform"
            or attributes.get("hcl") is True
            or attributes.get("sensitive") is True
            or value not in {"true", "false"}
        ):
            raise IntegrationError(
                f"HCP Terraform variable {name} must be a readable, non-sensitive string set to true or false."
            )
        values[name] = value
    return values


def _update_flags(updates):
    token, workspace_id, variables = _workspace_variables()
    _flag_values(variables)
    workspace_id = quote(workspace_id, safe="")

    for name, value in updates.items():
        variable_id = quote(variables[name]["id"], safe="")
        url = f"{HCP_API_BASE_URL}/workspaces/{workspace_id}/vars/{variable_id}"
        try:
            _request_json(
                "PATCH",
                url,
                token,
                {
                    "data": {
                        "id": variables[name]["id"],
                        "type": "vars",
                        "attributes": {
                            "value": value,
                            "category": "terraform",
                            "hcl": False,
                            "sensitive": False,
                        },
                    },
                },
                "HCP Terraform",
            )
        except IntegrationError as error:
            raise IntegrationError(
                f"Could not update {name}; earlier flags may already have changed, and no GitLab pipeline was started."
            ) from error


def _trigger_gitlab_pipeline():
    api_base_url = _required_env("GITLAB_API_BASE_URL").rstrip("/")
    project_id = quote(_required_env("GITLAB_PROJECT_ID"), safe="")
    trigger_url = f"{api_base_url}/api/v4/projects/{project_id}/trigger/pipeline"
    form = urlencode(
        {
            "token": _required_env("GITLAB_TRIGGER_TOKEN"),
            "ref": _required_env("GITLAB_TRIGGER_REF"),
            "variables[RESOURCE_ACTION]": "manage",
        }
    ).encode("utf-8")
    request = Request(
        trigger_url,
        data=form,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
        method="POST",
    )
    try:
        with urlopen(request, timeout=HTTP_TIMEOUT_SECONDS) as response:
            response_body = response.read()
    except HTTPError as error:
        raise IntegrationError(
            f"GitLab pipeline trigger returned HTTP {error.code}."
        ) from error
    except (URLError, TimeoutError) as error:
        raise IntegrationError("GitLab pipeline trigger request failed.") from error

    try:
        result = json.loads(response_body)
    except json.JSONDecodeError as error:
        raise IntegrationError("GitLab returned invalid pipeline JSON.") from error
    if not result.get("web_url"):
        raise IntegrationError("GitLab did not return a pipeline URL.")
    return result["web_url"]


def _execute_command(command):
    action, flag_name, flag_value = command

    if action == "show_flags":
        _, _, variables = _workspace_variables()
        flags = _flag_values(variables)
        organization = _required_env("HCP_TERRAFORM_ORGANIZATION")
        workspace = _required_env("HCP_TERRAFORM_WORKSPACE_NAME")
        lines = [
            f"HCP Terraform `{organization}/{workspace}` resource flags:",
        ]
        lines.extend(f"`{name}` = `{flags[name]}`" for name in RESOURCE_FLAG_NAMES)
        return "\n".join(lines)

    if action == "delete_all":
        updates = {name: "false" for name in RESOURCE_FLAG_NAMES}
        _update_flags(updates)
        pipeline_url = _trigger_pipeline_after_flag_update()
        return (
            "全resource flagを`false`に更新し、GitLab pipelineを起動しました。"
            f" AuroraとS3も削除対象です: {pipeline_url}"
        )

    _update_flags({flag_name: flag_value})
    pipeline_url = _trigger_pipeline_after_flag_update()
    return f"`{flag_name}`を`{flag_value}`に更新し、GitLab pipelineを起動しました: {pipeline_url}"


def _trigger_pipeline_after_flag_update():
    try:
        return _trigger_gitlab_pipeline()
    except IntegrationError as error:
        raise IntegrationError(
            "HCP Terraform flags were updated, but the GitLab pipeline could not be started."
        ) from error


def _validate_response_url(response_url):
    parsed_url = urlparse(response_url)
    if parsed_url.scheme != "https" or parsed_url.hostname not in {
        "hooks.slack.com",
        "hooks.slack-gov.com",
    }:
        raise CommandError("Slack response URLが無効です。")


def _send_slack_response(response_url, text):
    _validate_response_url(response_url)
    request = Request(
        response_url,
        data=json.dumps(
            {"response_type": "ephemeral", "text": text},
            ensure_ascii=False,
        ).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urlopen(request, timeout=HTTP_TIMEOUT_SECONDS) as response:
            response.read()
    except HTTPError as error:
        raise IntegrationError(
            f"Slack response URL returned HTTP {error.code}."
        ) from error
    except (URLError, TimeoutError) as error:
        raise IntegrationError("Slack response URL request failed.") from error


def _enqueue_command(command, response_url, function_name):
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError

    payload = json.dumps(
        {
            "async_slack_command": True,
            "command": command,
            "response_url": response_url,
        }
    ).encode("utf-8")
    try:
        result = boto3.client("lambda").invoke(
            FunctionName=function_name,
            InvocationType="Event",
            Payload=payload,
        )
    except (BotoCoreError, ClientError) as error:
        raise IntegrationError("Could not queue the Slack command.") from error

    if result.get("StatusCode") != 202:
        raise IntegrationError("Could not queue the Slack command.")


def _process_async_event(event):
    response_url = event["response_url"]
    try:
        text = _execute_command(event["command"])
    except (CommandError, IntegrationError) as error:
        print(f"Slack resource-management command failed: {error}")
        text = f"処理に失敗しました: {error}"
    _send_slack_response(response_url, text)


def lambda_handler(event, context):
    if event.get("async_slack_command") is True:
        _process_async_event(event)
        return

    body = event.get("body") or ""
    try:
        raw_body = (
            base64.b64decode(body, validate=True).decode("utf-8")
            if event.get("isBase64Encoded")
            else body
        )
    except (binascii.Error, UnicodeDecodeError):
        return _json_response(400, "ephemeral", "リクエスト形式が不正です。")

    headers = {
        key.lower(): value
        for key, value in (event.get("headers") or {}).items()
    }
    signing_secret = os.environ.get("SLACK_SIGNING_SECRET", "")
    if not signing_secret or not _verify_slack_request(
        headers,
        raw_body,
        signing_secret,
    ):
        return _json_response(401, "ephemeral", "Slack署名を検証できませんでした。")

    form = {
        key: values[0] if values else ""
        for key, values in parse_qs(raw_body, keep_blank_values=True).items()
    }
    try:
        command = _parse_command(form.get("command", ""), form.get("text", ""))
        response_url = form.get("response_url", "")
        _validate_response_url(response_url)
        _enqueue_command(command, response_url, context.function_name)
    except CommandError as error:
        return _json_response(200, "ephemeral", str(error))
    except IntegrationError as error:
        print(f"Could not accept Slack resource-management command: {error}")
        return _json_response(503, "ephemeral", "処理を受け付けられませんでした。")

    return _json_response(
        200,
        "ephemeral",
        "処理を受け付けました。完了後に結果を通知します。",
    )
