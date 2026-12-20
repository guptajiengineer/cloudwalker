resource "aws_security_group" "cloudwalker" {
  for_each = toset([
    "alb",
    "ecs",
    "rds",
    "redis",
    "vpce"
  ])

  name        = "${local.name}-${each.key}-sg"
  description = "CloudWalker ${each.key} security group"
  vpc_id      = aws_vpc.cloudwalker.id

  tags = {
    Name    = "${local.name}-${each.key}-sg"
    Project = var.project
  }
}

locals {
  security_connections = {
    alb_to_ecs = {
      source      = "alb"
      destination = "ecs"
      port        = var.app_port
    }

    ecs_to_rds = {
      source      = "ecs"
      destination = "rds"
      port        = 5432
    }

    ecs_to_redis = {
      source      = "ecs"
      destination = "redis"
      port        = 6379
    }

    ecs_to_vpce = {
      source      = "ecs"
      destination = "vpce"
      port        = 443
    }
  }
}


resource "aws_vpc_security_group_ingress_rule" "internal" {
  for_each = local.security_connections

  security_group_id = aws_security_group.cloudwalker[
    each.value.destination
  ].id

  referenced_security_group_id = aws_security_group.cloudwalker[
    each.value.source
  ].id

  ip_protocol = "tcp"
  from_port   = each.value.port
  to_port     = each.value.port

  description = each.key
}

resource "aws_vpc_security_group_egress_rule" "internal" {
  for_each = local.security_connections

  security_group_id = aws_security_group.cloudwalker[
    each.value.source
  ].id

  referenced_security_group_id = aws_security_group.cloudwalker[
    each.value.destination
  ].id

  ip_protocol = "tcp"
  from_port   = each.value.port
  to_port     = each.value.port

  description = each.key
}


data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_vpc_security_group_ingress_rule" "cloudfront_to_alb" {
  security_group_id = aws_security_group.cloudwalker["alb"].id

  prefix_list_id = data.aws_ec2_managed_prefix_list.cloudfront.id

  ip_protocol = "tcp"
  from_port   = 443
  to_port     = 443

  description = "HTTPS from CloudFront"
}


resource "aws_vpc_security_group_egress_rule" "ecs_https" {
  security_group_id = aws_security_group.cloudwalker["ecs"].id

  cidr_ipv4   = "0.0.0.0/0"
  ip_protocol = "tcp"
  from_port   = 443
  to_port     = 443

  description = "Outbound HTTPS"
}