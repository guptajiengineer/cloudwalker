locals {
  interface_endpoint_services = {
    ecr_api        = "ecr.api"
    ecr_dkr        = "ecr.dkr"
    secretsmanager = "secretsmanager"
    logs           = "logs"
    ssm            = "ssm"
    ssmmessages    = "ssmmessages"
    kms            = "kms"
  }
}


resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.cloudwalker.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [for rt in aws_route_table.private : rt.id]
  tags              = { Name = "${local.name}-s3" }
}

resource "aws_vpc_endpoint" "interface" {
  for_each            = var.enable_interface_endpoints ? local.interface_endpoint_services : {}
  vpc_id              = aws_vpc.cloudwalker.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.value}"
  vpc_endpoint_type   = "Interface"
  private_dns_enabled = true
  subnet_ids          = local.tiers.app
  security_group_ids  = [aws_security_group.cloudwalker["vpce"].id]
  tags                = { Name = "${local.name}-${each.key}" }
}
