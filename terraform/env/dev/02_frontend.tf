# S3設定
resource "aws_s3_bucket" "frontend" {
  count         = var.resource_flag_s3_enabled == "true" ? 1 : 0
  bucket_prefix = "${var.common.project_name}-okmr-"
}

resource "aws_s3_bucket_versioning" "frontend" {
  count  = var.resource_flag_s3_enabled == "true" ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id

  versioning_configuration {
    status = "Disabled"
  }
}

resource "aws_s3_bucket_public_access_block" "frontend" {
  count                   = var.resource_flag_s3_enabled == "true" ? 1 : 0
  bucket                  = aws_s3_bucket.frontend[0].id
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = false
  restrict_public_buckets = false
}

resource "aws_s3_bucket_policy" "frontend" {
  count  = var.resource_flag_s3_enabled == "true" && var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  bucket = aws_s3_bucket.frontend[0].id
  policy = templatefile("${path.root}/templates/${var.frontend_s3_conf.bucket_policy_file}", {
    bucket_name     = aws_s3_bucket.frontend[0].bucket
    vpc_endpoint_id = aws_vpc_endpoint.s3[0].id
  })
}

resource "aws_vpc_endpoint" "s3" {
  count              = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  vpc_id             = module.vpc.vpc.id
  service_name       = "com.amazonaws.${var.common.region}.s3"
  vpc_endpoint_type  = "Interface"
  subnet_ids         = module.vpc.subnet.public_subnet_ids
  security_group_ids = [module.sg.id["vpc_endpt_for_s3"]]
}

# 自己証明書をACMにインポート
resource "aws_acm_certificate" "frontend" {
  count            = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  private_key      = module.self_signed_cert[0].private_key_pem
  certificate_body = module.self_signed_cert[0].certificate_pem

  lifecycle {
    create_before_destroy = true # 古い証明書を削除する前に新しい証明書を作成する
  }
}

data "aws_network_interface" "vpc_endpt_s3" {
  for_each = var.resource_flag_frontend_edge_enabled == "true" ? var.vpc_conf.public_subnets : {}

  filter {
    name   = "description"
    values = ["VPC Endpoint Interface ${aws_vpc_endpoint.s3[0].id}"]
  }

  filter {
    name   = "subnet-id"
    values = [module.vpc.subnet.public_subnet_ids_by_name[each.key]]
  }

  filter {
    name   = "interface-type"
    values = ["vpc_endpoint"]
  }
}

# ALB設定
resource "aws_lb" "frontend" {
  count              = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  name               = "${var.common.project_name}-okmr"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [module.sg.id["frontend_alb"]]
  subnets            = module.vpc.subnet.public_subnet_ids

  enable_deletion_protection = false
}

resource "aws_lb_listener" "frontend_https" {
  count             = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  load_balancer_arn = aws_lb.frontend[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"
  certificate_arn   = aws_acm_certificate.frontend[0].arn

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Not Found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener" "frontend_http" {
  count             = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  load_balancer_arn = aws_lb.frontend[0].arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener_rule" "frontend" {
  count        = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  listener_arn = aws_lb_listener.frontend_https[0].arn
  priority     = 1

  # action {
  #   type = "authenticate-cognito"

  #   authenticate_cognito {
  #     user_pool_arn       = aws_cognito_user_pool.auth.arn
  #     user_pool_client_id = aws_cognito_user_pool_client.frontend_alb.id
  #     user_pool_domain    = aws_cognito_user_pool_domain.auth.domain
  #     scope               = "openid email profile"
  #   }
  # }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.frontend[0].arn
  }

  condition {
    path_pattern {
      values = ["/*"]
    }
  }

  transform {
    type = "host-header-rewrite"

    host_header_rewrite_config {
      rewrite {
        regex   = "^.*$"
        replace = "${aws_s3_bucket.frontend[0].bucket}.s3.${var.common.region}.amazonaws.com"
      }
    }
  }

  transform {
    type = "url-rewrite"

    url_rewrite_config {
      rewrite {
        regex   = "^/$"
        replace = "/index.html"
      }
    }
  }
}

resource "aws_lb_target_group" "frontend" {
  count       = var.resource_flag_frontend_edge_enabled == "true" ? 1 : 0
  name        = "${var.common.project_name}-for-s3"
  port        = 443
  protocol    = "HTTPS"
  vpc_id      = module.vpc.vpc.id
  target_type = "ip"

  health_check {
    protocol = "HTTPS"
    path     = "/"
    # Health checks go directly to the endpoint IP and do not use the listener's Host rewrite.
    # S3 may return a 4xx for this request even while the endpoint is reachable.
    matcher = "200-499"
  }
}

resource "aws_lb_target_group_attachment" "frontend" {
  for_each = data.aws_network_interface.vpc_endpt_s3

  target_group_arn = aws_lb_target_group.frontend[0].arn
  target_id        = each.value.private_ip
  port             = 443
}
