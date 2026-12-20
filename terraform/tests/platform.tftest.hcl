mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_availability_zones" {
    defaults = { zone_ids = ["aps1-az1", "aps1-az2"] }
  }
}
variables {
  aws_region           = "ap-south-1"
  availability_zones   = { a = "aps1-az1", b = "aps1-az2" }
  project              = "example"
  environment          = "test"
  vpc_cidr             = "10.42.0.0/16"
  origin_token         = "0123456789abcdef0123456789abcdef"
  github               = { repository = "example/project", branch = "main" }
  alert_email          = "test@example.org"
  connection_threshold = 80
  database             = { username = "testadmin", instance_class = "db.t4g.small", storage_gib = 30, cache_node_type = "cache.t4g.small" }
  edge = {
    zone_id                  = "Z1234567890"
    hostname                 = "app.example.org"
    regional_certificate_arn = "arn:aws:acm:ap-south-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    viewer_certificate_arn   = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
  }
}
run "bootstrap" {
  command = plan
  assert {
    condition     = length(aws_subnet.cloudwalker) == 8 && length(aws_nat_gateway.cloudwalker) == 2 && length(aws_route_table_association.isolated) == 4 && alltrue([for s in aws_subnet.cloudwalker : !s.map_public_ip_on_launch])
    error_message = "Expected four two-zone subnet tiers without automatic public IPs."
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 0 && aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway" && length(aws_ecs_service.app) == 0
    error_message = "Bootstrap must omit paid endpoints and ECS tasks."
  }
  assert {
    condition     = aws_db_instance.db.multi_az && aws_db_instance.db.storage_encrypted && !aws_db_instance.db.publicly_accessible && aws_db_instance.db.manage_master_user_password && aws_elasticache_replication_group.cache.transit_encryption_enabled && aws_elasticache_replication_group.cache.multi_az_enabled
    error_message = "Data tier protection regressed."
  }
}
run "release" {
  command = plan
  variables {
    image_digest               = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    enable_interface_endpoints = true
    secret_names               = []
    app_port                   = 9000
  }
  assert {
    condition     = length(aws_vpc_endpoint.interface) == 7 && length(aws_ecs_service.app) == 1 && aws_ecs_service.app["app"].deployment_circuit_breaker[0].rollback && aws_lb_target_group.app.port == 9000
    error_message = "Release must connect the selected port and enable rollback."
  }
  assert {
    condition     = aws_cloudfront_distribution.app.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https" && aws_lb_listener.https.default_action[0].fixed_response[0].status_code == "403"
    error_message = "The edge must redirect HTTP and reject unverified origin requests."
  }
}
run "duplicate_zone" {
  command = plan
  variables { availability_zones = { a = "aps1-az1", b = "aps1-az1" } }
  expect_failures = [var.availability_zones]
}
run "instrumented" {
  command = plan
  variables {
    image_digest = "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    xray_image   = "public.ecr.aws/example/daemon@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
    secret_names = ["DATABASE_URL", "API_KEY"]
  }
  assert {
    condition     = length(aws_iam_role_policy.trace) == 1 && length(aws_secretsmanager_secret.app) == 2
    error_message = "Tracing and runtime secret references should be enabled."
  }
}
run "unknown_zone" {
  command = plan
  variables { availability_zones = { a = "aps1-az1", b = "unavailable" } }
  expect_failures = [aws_vpc.cloudwalker]
}
run "reject_mutable_tag" {
  command = plan
  variables { image_digest = "latest" }
  expect_failures = [var.image_digest]
}
