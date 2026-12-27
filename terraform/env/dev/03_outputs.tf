output "frontend_url" {
  description = "Public HTTPS URL for the unauthenticated SPA."
  value       = var.resource_flag_frontend_edge_enabled == "true" ? "https://${aws_lb.frontend[0].dns_name}" : null
}

output "api_url" {
  description = "Base URL for the API Gateway HTTP API."
  value       = var.resource_flag_api_stack_enabled == "true" ? "${aws_apigatewayv2_api.api[0].api_endpoint}/${aws_apigatewayv2_stage.api[0].name}" : null
}
