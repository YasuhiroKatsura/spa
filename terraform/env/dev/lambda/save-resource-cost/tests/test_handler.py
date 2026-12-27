import hashlib
import hmac
import os
import sys
import unittest
from pathlib import Path
from unittest.mock import patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
import handler


class HandlerTests(unittest.TestCase):
    def test_parses_supported_slash_command_forms(self):
        self.assertEqual(
            handler._parse_command("/delete-all", ""),
            ("delete_all", None, None),
        )
        self.assertEqual(
            handler._parse_command("/show-flags", ""),
            ("show_flags", None, None),
        )
        self.assertEqual(
            handler._parse_command(
                "/set",
                "resource_flag_s3_enabled FALSE",
            ),
            ("set_flag", "resource_flag_s3_enabled", "false"),
        )

    def test_rejects_arguments_for_standalone_slash_commands(self):
        with self.assertRaises(handler.CommandError):
            handler._parse_command("/delete-all", "all")
        with self.assertRaises(handler.CommandError):
            handler._parse_command("/show-flags", "flags")

    def test_parses_commands_from_a_single_slash_command(self):
        self.assertEqual(
            handler._parse_command("/save-resource-cost", "set resource_flag_rds_enabled true"),
            ("set_flag", "resource_flag_rds_enabled", "true"),
        )

    def test_rejects_unknown_flags_and_non_boolean_values(self):
        with self.assertRaises(handler.CommandError):
            handler._parse_command("/set", "unknown_flag true")
        with self.assertRaises(handler.CommandError):
            handler._parse_command("/set", "resource_flag_s3_enabled yes")

    def test_verifies_slack_signature_and_rejects_stale_requests(self):
        secret = "test-signing-secret"
        timestamp = "1700000000"
        body = "command=%2Fshow-flags&text="
        signature_base = f"v0:{timestamp}:{body}".encode("utf-8")
        digest = hmac.new(
            secret.encode("utf-8"),
            signature_base,
            hashlib.sha256,
        ).hexdigest()
        headers = {
            "x-slack-request-timestamp": timestamp,
            "x-slack-signature": f"v0={digest}",
        }

        self.assertTrue(
            handler._verify_slack_request(headers, body, secret, now=1700000000)
        )
        self.assertFalse(
            handler._verify_slack_request(headers, body, secret, now=1700000400)
        )

    @patch.object(
        handler,
        "_trigger_gitlab_pipeline",
        return_value="https://gitlab.example/pipeline/1",
    )
    @patch.object(handler, "_update_flags")
    def test_delete_all_updates_every_flag_before_triggering_pipeline(
        self,
        update_flags,
        trigger_pipeline,
    ):
        with patch.dict(
            os.environ,
            {
                "HCP_TERRAFORM_ORGANIZATION": "okamura",
                "HCP_TERRAFORM_WORKSPACE_NAME": "dev",
            },
        ):
            result = handler._execute_command(("delete_all", None, None))

        update_flags.assert_called_once_with(
            {name: "false" for name in handler.RESOURCE_FLAG_NAMES}
        )
        trigger_pipeline.assert_called_once_with()
        self.assertIn("https://gitlab.example/pipeline/1", result)

    @patch.object(
        handler,
        "_trigger_gitlab_pipeline",
        return_value="https://gitlab.example/pipeline/2",
    )
    @patch.object(handler, "_update_flags")
    def test_set_updates_only_the_requested_flag(
        self,
        update_flags,
        trigger_pipeline,
    ):
        result = handler._execute_command(
            ("set_flag", "resource_flag_s3_enabled", "false")
        )

        update_flags.assert_called_once_with(
            {"resource_flag_s3_enabled": "false"}
        )
        trigger_pipeline.assert_called_once_with()
        self.assertIn("resource_flag_s3_enabled", result)

    @patch.object(handler, "_request_json")
    @patch.object(handler, "_workspace_variables")
    def test_updates_hcp_workspace_variable_as_plain_string(
        self,
        workspace_variables,
        request_json,
    ):
        variables = {
            name: {
                "id": f"var-{index}",
                "attributes": {
                    "value": "false",
                    "category": "terraform",
                    "hcl": False,
                    "sensitive": False,
                },
            }
            for index, name in enumerate(handler.RESOURCE_FLAG_NAMES)
        }
        workspace_variables.return_value = ("hcp-token", "ws-123", variables)

        handler._update_flags({"resource_flag_s3_enabled": "true"})

        request_json.assert_called_once_with(
            "PATCH",
            "https://app.terraform.io/api/v2/workspaces/ws-123/vars/var-3",
            "hcp-token",
            {
                "data": {
                    "id": "var-3",
                    "type": "vars",
                    "attributes": {
                        "value": "true",
                        "category": "terraform",
                        "hcl": False,
                        "sensitive": False,
                    },
                }
            },
            "HCP Terraform",
        )

    @patch.object(handler, "_trigger_gitlab_pipeline")
    @patch.object(handler, "_workspace_variables")
    def test_show_flags_lists_workspace_values_without_starting_pipeline(
        self,
        workspace_variables,
        trigger_pipeline,
    ):
        variables = {
            name: {
                "attributes": {
                    "value": "true" if name.endswith("s3_enabled") else "false",
                    "category": "terraform",
                    "hcl": False,
                    "sensitive": False,
                }
            }
            for name in handler.RESOURCE_FLAG_NAMES
        }
        workspace_variables.return_value = ("token", "ws-id", variables)

        with patch.dict(
            os.environ,
            {
                "HCP_TERRAFORM_ORGANIZATION": "okamura",
                "HCP_TERRAFORM_WORKSPACE_NAME": "dev",
            },
        ):
            result = handler._execute_command(("show_flags", None, None))

        for name in handler.RESOURCE_FLAG_NAMES:
            self.assertIn(name, result)
        self.assertIn("`resource_flag_s3_enabled` = `true`", result)
        trigger_pipeline.assert_not_called()


if __name__ == "__main__":
    unittest.main()
