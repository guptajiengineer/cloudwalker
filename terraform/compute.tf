variable "image_digest" {
  description = "Leave unset during registry and secrets bootstrap."
  type        = string
  default     = null
  validation {
    condition     = var.image_digest == null || can(regex("^sha256:[a-f0-9]{64}$", var.image_digest))
    error_message = "Use an immutable ECR sha256 digest."
  }
}
variable "service" {
  type = object({
    cpu         = optional(number, 256)
    memory      = optional(number, 512)
    min_tasks   = optional(number, 2)
    max_tasks   = optional(number, 6)
    cpu_target  = optional(number, 60)
    log_days    = optional(number, 90)
    keep_images = optional(number, 30)
  })
  default = {}
  validation {
    condition     = var.service.min_tasks >= 2 && var.service.max_tasks >= var.service.min_tasks && var.service.cpu_target > 0 && var.service.cpu_target < 100
    error_message = "Specify at least two tasks, a valid maximum and a CPU percentage between 0 and 100."
  }
}
locals {
  active = var.image_digest == null ? {} : { app = var.image_digest }
}
resource "aws_ecr_repository" "app" {
  name                 = local.name
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration { scan_on_push = true }
}
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({ rules = [
    { rulePriority = 1, selection = { tagStatus = "untagged", countType = "sinceImagePushed", countUnit = "days", countNumber = 7 }, action = { type = "expire" } },
    { rulePriority = 2, selection = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = var.service.keep_images }, action = { type = "expire" } }
  ] })
}
resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/${local.name}"
  retention_in_days = var.service.log_days
}
resource "aws_iam_role" "ecs" {
  for_each = toset(["execution", "task"])
  name     = "${local.name}-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "ecs-tasks.amazonaws.com" }, Action = "sts:AssumeRole",
    Condition = { StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id } } }]
  })
}
resource "aws_iam_role_policy" "execution" {
  role = aws_iam_role.ecs["execution"].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      { Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = "*" },
      { Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:GetDownloadUrlForLayer", "ecr:BatchGetImage"], Resource = aws_ecr_repository.app.arn },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.app.arn}:*" }
    ], length(var.secret_names) == 0 ? [] : [{ Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = [for s in aws_secretsmanager_secret.app : s.arn] }])
  })
}
resource "aws_ecs_cluster" "app" {
  name = local.name
  setting {
    name  = "containerInsights"
    value = "enabled"
  }
}
resource "aws_ecs_task_definition" "app" {
  for_each                 = local.active
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.service.cpu
  memory                   = var.service.memory
  execution_role_arn       = aws_iam_role.ecs["execution"].arn
  task_role_arn            = aws_iam_role.ecs["task"].arn
  container_definitions = jsonencode(concat([{
    name                   = "app"
    image                  = "${aws_ecr_repository.app.repository_url}@${each.value}"
    essential              = true
    readonlyRootFilesystem = true
    healthCheck = {
      command     = ["CMD", "node", "-e", "fetch('http://127.0.0.1:'+process.env.PORT+'/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 15
    }
    portMappings = [{ containerPort = var.app_port, protocol = "tcp" }]
    environment = [
      { name = "PORT", value = tostring(var.app_port) },
      { name = "TRACE_ENABLED", value = tostring(var.xray_image != null) },
      { name = "DB_HOST", value = aws_db_instance.db.address },
    { name = "REDIS_HOST", value = aws_elasticache_replication_group.cache.primary_endpoint_address }]
    secrets = [for key, s in aws_secretsmanager_secret.app : { name = key, valueFrom = s.arn }]
    logConfiguration = { logDriver = "awslogs", options = {
      awslogs-group         = aws_cloudwatch_log_group.app.name
      awslogs-region        = var.aws_region
      awslogs-stream-prefix = "service"
    } }
    }], var.xray_image == null ? [] : [{
    name              = "xray"
    image             = var.xray_image
    essential         = false
    command           = ["-o"]
    memoryReservation = 64
    environment       = [{ name = "AWS_REGION", value = var.aws_region }]
    logConfiguration = { logDriver = "awslogs", options = {
      awslogs-group         = aws_cloudwatch_log_group.app.name
      awslogs-region        = var.aws_region
      awslogs-stream-prefix = "trace"
    } }
  }]))
}
variable "xray_image" {
  description = "Optional public X-Ray daemon image pinned by digest."
  type        = string
  default     = null
  validation {
    condition     = var.xray_image == null || can(regex("^public[.]ecr[.]aws/.+@sha256:[a-f0-9]{64}$", var.xray_image))
    error_message = "Supply a public ECR image pinned by digest."
  }
}
resource "aws_iam_role_policy" "trace" {
  count = var.xray_image == null ? 0 : 1
  role  = aws_iam_role.ecs["task"].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect = "Allow", Action = ["xray:PutTraceSegments", "xray:PutTelemetryRecords"], Resource = "*"
  }] })
}
resource "aws_ecs_service" "app" {
  for_each                          = local.active
  name                              = local.name
  cluster                           = aws_ecs_cluster.app.id
  task_definition                   = aws_ecs_task_definition.app[each.key].arn
  desired_count                     = var.service.min_tasks
  launch_type                       = "FARGATE"
  health_check_grace_period_seconds = 60
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
  network_configuration {
    subnets          = local.tiers.app
    security_groups  = [aws_security_group.cloudwalker["ecs"].id]
    assign_public_ip = false
  }
  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    container_name   = "app"
    container_port   = var.app_port
  }
  lifecycle { ignore_changes = [desired_count] }
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  wait_for_steady_state              = true
  depends_on                         = [aws_lb_listener_rule.verified, aws_iam_role_policy.execution, aws_route.private_internet, aws_vpc_endpoint.interface, aws_vpc_security_group_egress_rule.ecs_https]
}
resource "aws_appautoscaling_target" "app" {
  for_each           = local.active
  resource_id        = "service/${aws_ecs_cluster.app.name}/${aws_ecs_service.app[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
  min_capacity       = var.service.min_tasks
  max_capacity       = var.service.max_tasks
}
resource "aws_appautoscaling_policy" "cpu" {
  for_each           = aws_appautoscaling_target.app
  name               = "${local.name}-cpu"
  policy_type        = "TargetTrackingScaling"
  resource_id        = each.value.resource_id
  scalable_dimension = each.value.scalable_dimension
  service_namespace  = each.value.service_namespace
  target_tracking_scaling_policy_configuration {
    target_value = var.service.cpu_target
    predefined_metric_specification { predefined_metric_type = "ECSServiceAverageCPUUtilization" }
  }
}
output "repository_url" { value = aws_ecr_repository.app.repository_url }
