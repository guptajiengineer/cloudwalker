variable "aws_region" { type = string }
variable "project" {
  type    = string
  default = "cloudwalker"
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,14}$", var.project))
    error_message = "Use 3 to 15 lowercase letters or digits starting with a letter."
  }
}
variable "environment" {
  type = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{0,7}$", var.environment))
    error_message = "Use a short lowercase environment name (up to eight characters)."
  }
}
variable "availability_zones" {
  description = "Two distinct AZ IDs keyed by a and b."
  type        = map(string)
  validation {
    condition     = keys(var.availability_zones) == tolist(["a", "b"]) && length(distinct(values(var.availability_zones))) == 2
    error_message = "Provide two distinct zone IDs under a and b."
  }
}
variable "vpc_cidr" {
  type = string
  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && can(cidrsubnet(var.vpc_cidr, 8, 130)) && try(tonumber(split("/", var.vpc_cidr)[1]) >= 16, false)
    error_message = "Use an IPv4 VPC with a /16 through /20 prefix."
  }
}
variable "app_port" {
  type    = number
  default = 8080
  validation {
    condition     = var.app_port >= 1024 && var.app_port <= 65535 && floor(var.app_port) == var.app_port
    error_message = "Use an unprivileged TCP port."
  }
}
variable "enable_interface_endpoints" {
  type    = bool
  default = false
}
locals {
  name = "${var.project}-${var.environment}"
  tiers = { for tier in distinct([for subnet in local.subnets : subnet.tier]) :
    tier => [for key, s in local.subnets : aws_subnet.cloudwalker[key].id if s.tier == tier]
  }
}