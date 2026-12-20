
resource "aws_vpc" "cloudwalker" {
  cidr_block = var.vpc_cidr
  lifecycle {
    precondition {
      condition     = alltrue([for id in values(var.availability_zones) : contains(data.aws_availability_zones.available.zone_ids, id)])
      error_message = "Both zones must be available in the selected region."
    }
  }

  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${local.name}-vpc"
  }
}
