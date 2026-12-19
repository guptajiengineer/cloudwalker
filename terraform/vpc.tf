
resource "aws_vpc" "cloudwalker" {
  cidr_block = "10.0.0.0/16"

  tags = {
    Name = "cloudwalker-vpc"
  }
}