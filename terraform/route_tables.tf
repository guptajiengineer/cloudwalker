resource "aws_route_table" "public" {
  vpc_id = aws_vpc.cloudwalker.id

  tags = {
    Name    = "${local.name}-public-rt"
    Project = var.project
  }
}

resource "aws_route" "public_internet" {
  route_table_id = aws_route_table.public.id

  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.cloudwalker.id
}

resource "aws_route_table_association" "public" {
  for_each = toset(["public-a", "public-b"])

  subnet_id      = aws_subnet.cloudwalker[each.key].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  for_each = var.availability_zones

  vpc_id = aws_vpc.cloudwalker.id

  tags = {
    Name    = "${local.name}-private-rt-${each.key}"
    Project = var.project
  }
}

resource "aws_route" "private_internet" {
  for_each = var.availability_zones

  route_table_id         = aws_route_table.private[each.key].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.cloudwalker[each.key].id
}

resource "aws_route_table_association" "private" {
  for_each = var.availability_zones

  subnet_id      = aws_subnet.cloudwalker["app-${each.key}"].id
  route_table_id = aws_route_table.private[each.key].id
}

resource "aws_route_table" "isolated" {
  vpc_id = aws_vpc.cloudwalker.id

  tags = {
    Name    = "${local.name}-isolated-rt"
    Project = var.project
  }
}

resource "aws_route_table_association" "isolated" {
  for_each = toset([
    "rds-a",
    "rds-b",
    "redis-a",
    "redis-b"
  ])

  subnet_id      = aws_subnet.cloudwalker[each.key].id
  route_table_id = aws_route_table.isolated.id
}