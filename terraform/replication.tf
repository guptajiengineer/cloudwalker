# Stateless ACLs need both directions for inter-zone replication.
# Per-tier SG references keep the two data services separate.
locals {
  data_tiers   = toset(["rds", "redis"])
  data_subnets = { for key, s in local.subnets : key => s if contains(local.data_tiers, s.tier) }
}
resource "aws_network_acl_rule" "peer_ingress" {
  for_each       = local.data_subnets
  network_acl_id = aws_network_acl.database.id
  rule_number    = 200 + each.value.netnum
  egress         = false
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = aws_subnet.cloudwalker[each.key].cidr_block
  from_port      = 1024
  to_port        = 65535
}
resource "aws_network_acl_rule" "peer_egress" {
  for_each       = local.data_subnets
  network_acl_id = aws_network_acl.database.id
  rule_number    = 200 + each.value.netnum
  egress         = true
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = aws_subnet.cloudwalker[each.key].cidr_block
  from_port      = 1024
  to_port        = 65535
}
resource "aws_vpc_security_group_ingress_rule" "peer" {
  for_each                     = local.data_tiers
  security_group_id            = aws_security_group.cloudwalker[each.key].id
  referenced_security_group_id = aws_security_group.cloudwalker[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = local.security_connections["ecs_to_${each.key}"].port
  to_port                      = local.security_connections["ecs_to_${each.key}"].port
}
resource "aws_vpc_security_group_egress_rule" "peer" {
  for_each                     = local.data_tiers
  security_group_id            = aws_security_group.cloudwalker[each.key].id
  referenced_security_group_id = aws_security_group.cloudwalker[each.key].id
  ip_protocol                  = "tcp"
  from_port                    = local.security_connections["ecs_to_${each.key}"].port
  to_port                      = local.security_connections["ecs_to_${each.key}"].port
}
