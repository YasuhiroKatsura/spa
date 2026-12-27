# API Gateway設定
resource "aws_apigatewayv2_api" "resource_manage" {
  name          = "${var.common.project_name}-resource-manage"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_stage" "resource_manage" {
  api_id      = aws_apigatewayv2_api.resource_manage.id
  name        = "dev"
  auto_deploy = true
}

resource "aws_apigatewayv2_route" "save-resource-cost" {
  api_id    = aws_apigatewayv2_api.resource_manage.id
  route_key = "POST /save-resource-cost"
  target    = "integrations/${aws_apigatewayv2_integration.save-resource-cost.id}"
}

resource "aws_apigatewayv2_integration" "save-resource-cost" {
  api_id                 = aws_apigatewayv2_api.resource_manage.id
  integration_type       = "AWS_PROXY" # Lambdaへのリクエスト転送 (Mapping Template無し)
  integration_method     = "POST"
  integration_uri        = aws_lambda_function.save-resource-cost.arn # LambdaのARNを指定
  connection_type        = "INTERNET"                                 # VPC Linkを利用しない
  payload_format_version = "2.0"                                      # Lambdaにリクエストを転送する際のペイロード形式を指定
  timeout_milliseconds   = 30000
}

# Lambda設定
data "archive_file" "save-resource-cost" {
  type        = "zip"
  source_dir  = "${path.root}/lambda/save-resource-cost/src"
  output_path = "${path.root}/lambda/save-resource-cost.zip"
}

resource "aws_lambda_function" "save-resource-cost" {
  function_name    = "${var.common.project_name}-save-resource-cost"
  filename         = data.archive_file.save-resource-cost.output_path
  source_code_hash = data.archive_file.save-resource-cost.output_base64sha256
  runtime          = "python3.15"
  role             = module.iam.arn["lambda-resource-manage"]
  handler          = "handler.lambda_handler"
  timeout          = 30

  environment {
    variables = {
      GITLAB_PROJECT_ID            = var.resource_manage_conf.gitlab_project_id
      GITLAB_TRIGGER_REF           = var.resource_manage_conf.gitlab_trigger_ref
      GITLAB_API_BASE_URL          = var.resource_manage_conf.gitlab_api_base_url
      HCP_TERRAFORM_ORGANIZATION   = var.common.hcp_terraform_organization
      HCP_TERRAFORM_WORKSPACE_NAME = var.common.hcp_terraform_workspace_name
      SLACK_SIGNING_SECRET         = var.resource_manage_slack_signing_secret
      GITLAB_TRIGGER_TOKEN         = var.resource_manage_gitlab_trigger_token
      HCP_TERRAFORM_TOKEN          = var.resource_manage_hcp_token
    }
  }
}

data "aws_caller_identity" "current" {}

resource "aws_iam_role_policy" "resource_manage_async_invoke" {
  name = "${var.common.project_name}-resource-manage-async-invoke"
  role = "${var.common.project_name}-lambda-resource-manage"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:InvokeFunction"]
      Resource = "arn:aws:lambda:${var.common.region}:${data.aws_caller_identity.current.account_id}:function:${var.common.project_name}-save-resource-cost"
    }]
  })

  depends_on = [module.iam]
}

resource "aws_lambda_function_event_invoke_config" "resource_manage_async" {
  function_name                = aws_lambda_function.save-resource-cost.function_name
  maximum_retry_attempts       = 0
  maximum_event_age_in_seconds = 60
}

resource "aws_lambda_permission" "save-resource-cost" {
  statement_id  = "AllowExecutionFromApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.save-resource-cost.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.resource_manage.execution_arn}/*/*"
}
