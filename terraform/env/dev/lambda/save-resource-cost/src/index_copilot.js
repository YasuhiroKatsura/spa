const crypto = require("crypto");

function verifySlackRequest(headers, rawBody) {
  const signingSecret = process.env.SLACK_SIGNING_SECRET;
  const timestamp = headers["x-slack-request-timestamp"];
  const signature = headers["x-slack-signature"];

  if (!signingSecret || !timestamp || !signature) {
    return false;
  }

  const now = Math.floor(Date.now() / 1000);
  if (Math.abs(now - Number(timestamp)) > 300) {
    return false;
  }

  const baseString = `v0:${timestamp}:${rawBody}`;
  const expected = `v0=${crypto
    .createHmac("sha256", signingSecret)
    .update(baseString)
    .digest("hex")}`;

  if (
    Buffer.byteLength(expected) !== Buffer.byteLength(signature)
  ) {
    return false;
  }

  return crypto.timingSafeEqual(
    Buffer.from(expected),
    Buffer.from(signature),
  );
}

function parseForm(rawBody) {
  return Object.fromEntries(
    rawBody
      .split("&")
      .map((entry) => entry.split("="))
      .map(([key, value]) => [
        decodeURIComponent((key || "").replace(/\+/g, " ")),
        decodeURIComponent((value || "").replace(/\+/g, " ")),
      ]),
  );
}

exports.handler = async (event) => {
  const rawBody = event.isBase64Encoded
    ? Buffer.from(event.body || "", "base64").toString("utf8")
    : event.body || "";

  if (!verifySlackRequest(event.headers || {}, rawBody)) {
    return {
      statusCode: 401,
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ text: "Invalid Slack request" }),
    };
  }

  const form = parseForm(rawBody);
  const action = (form.text || "").trim().toLowerCase();

  if (!["delete", "start"].includes(action)) {
    return {
      statusCode: 200,
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        response_type: "ephemeral",
        text: "利用可能な操作は「delete」または「start」です。",
      }),
    };
  }

  const projectId = encodeURIComponent(process.env.GITLAB_PROJECT_ID);
  const triggerUrl =
    `${(process.env.GITLAB_API_BASE_URL || "https://gitlab.com").replace(/\/$/, "")}` +
    `/api/v4/projects/${projectId}/trigger/pipeline`;

  const params = new URLSearchParams();
  params.set("token", process.env.GITLAB_TRIGGER_TOKEN);
  params.set("ref", process.env.GITLAB_TRIGGER_REF || "main");
  params.set("variables[RESOURCE_ACTION]", action);

  const response = await fetch(triggerUrl, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: params,
  });

  if (!response.ok) {
    const responseText = await response.text();
    console.error("GitLab trigger failed", response.status, responseText);
    return {
      statusCode: 502,
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        response_type: "ephemeral",
        text: "GitLab Pipelineの起動に失敗しました。",
      }),
    };
  }

  const pipeline = await response.json();
  return {
    statusCode: 200,
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      response_type: "ephemeral",
      text: `リソースの${action === "delete" ? "削除" : "起動"}を開始しました。Pipeline: ${pipeline.web_url || "URLなし"}`,
    }),
  };
};
