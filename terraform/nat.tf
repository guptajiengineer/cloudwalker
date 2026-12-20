resource "aws_eip" "nat" {
  for_each = var.availability_zones

  domain = "vpc"

  tags = {
    Name    = "${local.name}-nat-eip-${each.key}"
    Project = var.project
  }
}

resource "aws_nat_gateway" "cloudwalker" {
  for_each = var.availability_zones

  allocation_id     = aws_eip.nat[each.key].id
  subnet_id         = aws_subnet.cloudwalker["public-${each.key}"].id
  connectivity_type = "public"

  depends_on = [aws_internet_gateway.cloudwalker]

  tags = {
    Name    = "${local.name}-nat-${each.key}"
    Project = var.project
  }
}