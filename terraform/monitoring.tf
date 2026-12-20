variable "alert_email" { type = string }
resource "aws_sns_topic" "alerts" { name = "${local.name}-alerts" }
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}
locals {
  ecs_dimensions = { ClusterName = aws_ecs_cluster.app.name, ServiceName = local.name }
  lb_dimensions  = { LoadBalancer = aws_lb.app.arn_suffix, TargetGroup = aws_lb_target_group.app.arn_suffix }
  db_dimensions  = { DBInstanceIdentifier = aws_db_instance.db.identifier }
  alarms = {
    cpu         = ["AWS/ECS", "CPUUtilization", local.ecs_dimensions, 85, "Average", "GreaterThanThreshold"]
    memory      = ["AWS/ECS", "MemoryUtilization", local.ecs_dimensions, 85, "Average", "GreaterThanThreshold"]
    unhealthy   = ["AWS/ApplicationELB", "UnHealthyHostCount", local.lb_dimensions, 0, "Maximum", "GreaterThanThreshold"]
    database    = ["AWS/RDS", "CPUUtilization", local.db_dimensions, 85, "Average", "GreaterThanThreshold"]
    storage     = ["AWS/RDS", "FreeStorageSpace", local.db_dimensions, var.database.storage_gib * 1073741824 * 0.15, "Minimum", "LessThanThreshold"]
    connections = ["AWS/RDS", "DatabaseConnections", local.db_dimensions, var.connection_threshold, "Maximum", "GreaterThanThreshold"]
  }
}
variable "connection_threshold" { type = number }
resource "aws_cloudwatch_metric_alarm" "health" {
  for_each            = local.alarms
  alarm_name          = "${local.name}-${each.key}"
  namespace           = each.value[0]
  metric_name         = each.value[1]
  dimensions          = each.value[2]
  threshold           = each.value[3]
  statistic           = each.value[4]
  comparison_operator = each.value[5]
  evaluation_periods  = 2
  period              = 300
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}
resource "aws_cloudwatch_metric_alarm" "errors" {
  alarm_name          = "${local.name}-5xx-percent"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 1
  evaluation_periods  = 2
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  metric_query {
    id          = "rate"
    expression  = "IF(requests>0,100*(FILL(errors,0)+FILL(targets,0))/requests,0)"
    return_data = true
  }
  dynamic "metric_query" {
    for_each = { requests = "RequestCount", errors = "HTTPCode_ELB_5XX_Count", targets = "HTTPCode_Target_5XX_Count" }
    content {
      id          = metric_query.key
      return_data = false
      metric {
        metric_name = metric_query.value
        namespace   = "AWS/ApplicationELB"
        period      = 300
        stat        = "Sum"
        dimensions  = { LoadBalancer = aws_lb.app.arn_suffix }
      }
    }
  }
}
resource "aws_cloudwatch_dashboard" "app" {
  dashboard_name = local.name
  dashboard_body = jsonencode({ widgets = [for i, k in keys(local.alarms) : {
    type       = "metric", width = 12, height = 6, x = (i % 2) * 12, y = floor(i / 2) * 6,
    properties = { title = k, region = var.aws_region, stat = local.alarms[k][4], metrics = [concat(slice(local.alarms[k], 0, 2), flatten([for d, v in local.alarms[k][2] : [d, v]]))] }
  }] })
}
output "alert_topic_arn" { value = aws_sns_topic.alerts.arn }
