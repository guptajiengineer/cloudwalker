output "available_azs" {
  description = "Available AWS Availability Zone names"
  value       = data.aws_availability_zones.available.names
}

output "available_az_ids" {
  description = "Available AWS Availability Zone IDs"
  value       = data.aws_availability_zones.available.zone_ids
}
output "vpc_id" { value = aws_vpc.cloudwalker.id }
output "subnet_ids" { value = local.tiers }
output "security_group_ids" { value = { for k, sg in aws_security_group.cloudwalker : k => sg.id } }
output "interface_endpoint_ids" { value = { for k, ep in aws_vpc_endpoint.interface : k => ep.id } }
output "s3_endpoint_id" { value = aws_vpc_endpoint.s3.id }
