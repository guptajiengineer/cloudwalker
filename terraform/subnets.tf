resource "aws_subnet" "cloudwalker" {
  for_each = local.subnets

  vpc_id = aws_vpc.cloudwalker.id

  cidr_block = cidrsubnet(
    aws_vpc.cloudwalker.cidr_block,
    8,
    each.value.netnum
  )

  availability_zone_id = var.availability_zones[each.value.az]

  map_public_ip_on_launch = false

  tags = {
    Name    = "${local.name}-${each.key}"
    Project = var.project
    Tier    = each.value.tier
  }
}