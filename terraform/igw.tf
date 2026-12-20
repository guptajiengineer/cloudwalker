resource "aws_internet_gateway" "cloudwalker" {
  vpc_id = aws_vpc.cloudwalker.id

  tags = {
    Name    = "${local.name}-igw"
    Project = var.project
  }
}
