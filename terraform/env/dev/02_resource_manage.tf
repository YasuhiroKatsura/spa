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
  output_path = "${path.root}/lambda/save-resource-cost/src/save-resource-cost.zip"
}

resource "aws_lambda_function" "save-resource-cost" {
  function_name    = "${var.common.project_name}-save-resource-cost"
  filename         = data.archive_file.save-resource-cost.output_path
  source_code_hash = data.archive_file.save-resource-cost.output_base64sha256
  runtime          = "python3.15"
  role             = module.iam.arn["lambda-resource-manage"]
  handler          = "save-resource-cost.handler"

  environment {
    variables = {
      GITLAB_PROJECT_ID    = var.resource_manage_conf.gitlab_project_id
      GITLAB_TRIGGER_REF   = var.resource_manage_conf.gitlab_trigger_ref
      GITLAB_API_BASE_URL  = var.resource_manage_conf.gitlab_api_base_url
      SLACK_SIGNING_SECRET = var.resource_manage_secret.slack_signing_secret
      GITLAB_TRIGGER_TOKEN = var.resource_manage_secret.gitlab_trigger_token
    }
  }
}

resource "aws_lambda_permission" "save-resource-cost" {
  statement_id  = "AllowExecutionFromApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.save-resource-cost.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.resource_manage.execution_arn}/*/*"
}
