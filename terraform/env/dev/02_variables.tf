# リソース起動/停止設定
variable "resource_flag_api_tasks_enabled" {
  type        = string
  description = "Whether to create ECS services and tasks."
  validation {
    condition     = contains(["true", "false"], var.resource_flag_api_tasks_enabled)
    error_message = "resource_flag_api_tasks_enabled must be the string \"true\" or \"false\"."
  }
}

variable "resource_flag_api_stack_enabled" {
  type        = string
  description = "Whether to create the API Gateway and API load balancer stack."
  validation {
    condition     = contains(["true", "false"], var.resource_flag_api_stack_enabled)
    error_message = "resource_flag_api_stack_enabled must be the string \"true\" or \"false\"."
  }
  validation {
    condition     = var.resource_flag_api_stack_enabled != "true" || var.resource_flag_frontend_edge_enabled == "true"
    error_message = "resource_flag_api_stack_enabled requires resource_flag_frontend_edge_enabled to be \"true\" so the API can configure CORS for the SPA origin."
  }
}

variable "resource_flag_frontend_edge_enabled" {
  type        = string
  description = "Whether to create the frontend load balancer and S3 VPC endpoint."
  validation {
    condition     = contains(["true", "false"], var.resource_flag_frontend_edge_enabled)
    error_message = "resource_flag_frontend_edge_enabled must be the string \"true\" or \"false\"."
  }
  validation {
    condition     = var.resource_flag_frontend_edge_enabled != "true" || var.resource_flag_s3_enabled == "true"
    error_message = "resource_flag_frontend_edge_enabled requires resource_flag_s3_enabled to be \"true\" because the frontend edge serves content from the S3 bucket."
  }
}

variable "resource_flag_s3_enabled" {
  type        = string
  description = "Whether to create the frontend S3 bucket."
  validation {
    condition     = contains(["true", "false"], var.resource_flag_s3_enabled)
    error_message = "resource_flag_s3_enabled must be the string \"true\" or \"false\"."
  }
}

variable "resource_flag_rds_enabled" {
  type        = string
  description = "Whether to create the Aurora database."
  validation {
    condition     = contains(["true", "false"], var.resource_flag_rds_enabled)
    error_message = "resource_flag_rds_enabled must be the string \"true\" or \"false\"."
  }
}

# S3設定
variable "frontend_s3_conf" {
  type = object({
    bucket_policy_file = string
  })
}

# ECS設定
variable "api_ecs_conf" {
  type = map(object({
    name               = string
    task_cpu           = number
    task_memory        = number
    desired_count      = number
    container_def_file = string
  }))
}

# RDS設定
variable "database_rds_conf" {
  type = object({
    engine_version               = string
    instance_class               = string
    instance_count               = number
    backup_retention_days        = number
    deletion_protection          = bool
    skip_final_snapshot          = bool
    performance_insights_enabled = bool
  })
}

# Microsoft Entra ID API registration settings
variable "auth_entra_conf" {
  type = object({
    tenant_id    = string
    api_audience = string
    api_scope    = string
  })

  validation {
    condition = var.resource_flag_api_stack_enabled != "true" || (
      trimspace(var.auth_entra_conf.api_audience) != "" &&
      trimspace(var.auth_entra_conf.api_scope) != ""
    )
    error_message = "When resource_flag_api_stack_enabled is true, auth_entra_conf.api_audience and api_scope must be configured."
  }
}

# Lambda (Slackからのリソース管理用)
variable "resource_manage_conf" {
  type = object({
    gitlab_project_id   = string
    gitlab_trigger_ref  = string
    gitlab_api_base_url = string
  })
}

variable "resource_manage_slack_signing_secret" {
  type      = string
  sensitive = true
}

variable "resource_manage_gitlab_trigger_token" {
  type      = string
  sensitive = true
}

variable "resource_manage_hcp_token" {
  type      = string
  sensitive = true
}
