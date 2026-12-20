# ==========================================
# CloudWalker - Database Network ACL
# ==========================================

resource "aws_network_acl" "database" {
  vpc_id = aws_vpc.cloudwalker.id

  tags = {
    Name    = "${local.name}-db-nacl"
    Project = var.project
  }
}

# ==========================================
# Inbound Rule Definitions
# ==========================================

locals {
  db_nacl_ingress = {
    postgres_a = {
      rule_number = 100
      subnet      = "app-a"
      port        = 5432
    }

    postgres_b = {
      rule_number = 110
      subnet      = "app-b"
      port        = 5432
    }

    redis_a = {
      rule_number = 120
      subnet      = "app-a"
      port        = 6379
    }

    redis_b = {
      rule_number = 130
      subnet      = "app-b"
      port        = 6379
    }
  }
}

# ==========================================
# Inbound Rules
# ==========================================

resource "aws_network_acl_rule" "db_ingress" {
  for_each = local.db_nacl_ingress

  network_acl_id = aws_network_acl.database.id
  rule_number    = each.value.rule_number
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = aws_subnet.cloudwalker[each.value.subnet].cidr_block
  from_port      = each.value.port
  to_port        = each.value.port
}

# ==========================================
# Outbound Rules - Ephemeral Ports
# ==========================================

resource "aws_network_acl_rule" "db_egress" {
  for_each = {
    app-a = 100
    app-b = 110
  }

  network_acl_id = aws_network_acl.database.id
  rule_number    = each.value
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = aws_subnet.cloudwalker[each.key].cidr_block
  from_port      = 1024
  to_port        = 65535
}

# ==========================================
# Database Subnet Associations
# ==========================================

resource "aws_network_acl_association" "database" {
  for_each = toset([
    "rds-a",
    "rds-b",
    "redis-a",
    "redis-b"
  ])

  network_acl_id = aws_network_acl.database.id
  subnet_id      = aws_subnet.cloudwalker[each.key].id

  depends_on = [
    aws_network_acl_rule.db_ingress,
    aws_network_acl_rule.db_egress
  ]
}