variable "database" {
  type = object({
    username        = string
    instance_class  = string
    storage_gib     = number
    cache_node_type = string
    backup_days     = optional(number, 7)
  })
  validation {
    condition     = var.database.backup_days >= 1 && var.database.backup_days <= 35 && var.database.storage_gib >= 20
    error_message = "Choose 1-35 backup days and at least 20 GiB of storage."
  }
}

resource "aws_db_subnet_group" "db" {
  name       = local.name
  subnet_ids = local.tiers.rds
}
resource "aws_db_instance" "db" {
  identifier                      = local.name
  engine                          = "postgres"
  username                        = var.database.username
  manage_master_user_password     = true
  instance_class                  = var.database.instance_class
  allocated_storage               = var.database.storage_gib
  storage_type                    = "gp3"
  db_subnet_group_name            = aws_db_subnet_group.db.name
  vpc_security_group_ids          = [aws_security_group.cloudwalker["rds"].id]
  port                            = local.security_connections.ecs_to_rds.port
  multi_az                        = true
  storage_encrypted               = true
  publicly_accessible             = false
  deletion_protection             = true
  backup_retention_period         = var.database.backup_days
  copy_tags_to_snapshot           = true
  final_snapshot_identifier       = "${local.name}-final"
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]
  lifecycle { prevent_destroy = true }
}
resource "aws_elasticache_subnet_group" "cache" {
  name       = local.name
  subnet_ids = local.tiers.redis
}
resource "aws_elasticache_replication_group" "cache" {
  replication_group_id       = local.name
  description                = "${local.name} application cache"
  engine                     = "redis"
  node_type                  = var.database.cache_node_type
  port                       = local.security_connections.ecs_to_redis.port
  num_cache_clusters         = length(local.tiers.redis)
  subnet_group_name          = aws_elasticache_subnet_group.cache.name
  security_group_ids         = [aws_security_group.cloudwalker["redis"].id]
  automatic_failover_enabled = true
  multi_az_enabled           = true
  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  snapshot_retention_limit   = min(var.database.backup_days, 35)
}

# Keep service credentials separate from the RDS administrator.
variable "secret_names" {
  type    = set(string)
  default = []
  validation {
    condition     = alltrue([for key in var.secret_names : can(regex("^[A-Z_][A-Z0-9_]*$", key)) && !contains(["PORT", "DB_HOST", "REDIS_HOST", "TRACE_ENABLED"], key)])
    error_message = "Use distinct uppercase environment keys that do not override task settings."
  }
}
resource "aws_secretsmanager_secret" "app" {
  for_each = var.secret_names
  name     = "${local.name}/${each.key}"
}
output "secret_arns" { value = { for key, s in aws_secretsmanager_secret.app : key => s.arn } }
output "database_host" { value = aws_db_instance.db.address }
output "cache_host" { value = aws_elasticache_replication_group.cache.primary_endpoint_address }
