variable "edge" {
  type = object({
    zone_id                  = string
    hostname                 = string
    regional_certificate_arn = string
    viewer_certificate_arn   = string
    requests_per_ip          = optional(number, 2000)
  })
}
variable "origin_token" {
  description = "Random alphanumeric origin verification value. Protect the remote state."
  type        = string
  sensitive   = true
  validation {
    condition     = can(regex("^[a-zA-Z0-9]{32,128}$", var.origin_token))
    error_message = "Use 32-128 random alphanumeric characters."
  }
}
locals {
  origin      = "origin.${var.edge.hostname}"
  edge_region = "us-east-1" # AWS requires this region for global WAF.
}
resource "aws_lb" "app" {
  name                       = local.name
  subnets                    = local.tiers.public
  security_groups            = [aws_security_group.cloudwalker["alb"].id]
  drop_invalid_header_fields = true
  access_logs {
    bucket  = aws_s3_bucket.logs.bucket
    enabled = true
  }
  depends_on = [aws_s3_bucket_policy.logs, aws_internet_gateway.cloudwalker]
}
resource "aws_lb_target_group" "app" {
  name_prefix = "app-"
  port        = var.app_port
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.cloudwalker.id
  health_check {
    path    = "/health"
    matcher = "200"
  }
  lifecycle { create_before_destroy = true }
}
resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  certificate_arn   = var.edge.regional_certificate_arn
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      status_code  = "403"
    }
  }
}
resource "aws_lb_listener_rule" "verified" {
  listener_arn = aws_lb_listener.https.arn
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
  condition {
    http_header {
      http_header_name = "X-Origin-Verify"
      values           = [var.origin_token]
    }
  }
}
resource "aws_route53_record" "origin" {
  zone_id = var.edge.zone_id
  name    = local.origin
  type    = "A"
  alias {
    name                   = aws_lb.app.dns_name
    zone_id                = aws_lb.app.zone_id
    evaluate_target_health = false
  }
}
resource "aws_wafv2_web_acl" "edge" {
  region = local.edge_region
  name   = local.name
  scope  = "CLOUDFRONT"
  default_action {
    allow {}
  }
  dynamic "rule" {
    for_each = { AWSManagedRulesCommonRuleSet = 1, AWSManagedRulesKnownBadInputsRuleSet = 2, AWSManagedRulesSQLiRuleSet = 3 }
    content {
      name     = rule.key
      priority = rule.value
      override_action {
        none {}
      }
      statement {
        managed_rule_group_statement {
          name        = rule.key
          vendor_name = "AWS"
        }
      }
      visibility_config {
        cloudwatch_metrics_enabled = true
        metric_name                = rule.key
        sampled_requests_enabled   = false
      }
    }
  }
  rule {
    name     = "RateLimit"
    priority = 0
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.edge.requests_per_ip
        aggregate_key_type = "IP"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${local.name}-rate"
      sampled_requests_enabled   = false
    }
  }
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = local.name
    sampled_requests_enabled   = false
  }
}
data "aws_cloudfront_cache_policy" "disabled" { name = "Managed-CachingDisabled" }
data "aws_cloudfront_origin_request_policy" "app" { name = "Managed-AllViewerExceptHostHeader" }
resource "aws_cloudfront_distribution" "app" {
  enabled    = true
  aliases    = [var.edge.hostname]
  web_acl_id = aws_wafv2_web_acl.edge.arn
  origin {
    domain_name = aws_route53_record.origin.fqdn
    origin_id   = local.name
    custom_header {
      name  = "X-Origin-Verify"
      value = var.origin_token
    }
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }
  default_cache_behavior {
    target_origin_id         = local.name
    viewer_protocol_policy   = "redirect-to-https"
    allowed_methods          = ["GET", "HEAD", "OPTIONS", "POST", "PUT", "PATCH", "DELETE"]
    cached_methods           = ["GET", "HEAD"]
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.app.id
    compress                 = true
  }
  restrictions {
    geo_restriction { restriction_type = "none" }
  }
  viewer_certificate {
    acm_certificate_arn      = var.edge.viewer_certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}
resource "aws_route53_record" "app" {
  for_each = local.active
  zone_id  = var.edge.zone_id
  name     = var.edge.hostname
  type     = "A"
  alias {
    name                   = aws_cloudfront_distribution.app.domain_name
    zone_id                = aws_cloudfront_distribution.app.hosted_zone_id
    evaluate_target_health = false
  }
  depends_on = [aws_ecs_service.app]
}
