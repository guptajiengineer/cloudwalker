resource "aws_flow_log" "vpc" {
  vpc_id               = aws_vpc.cloudwalker.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = "${aws_s3_bucket.flow.arn}/vpc"
  depends_on           = [aws_s3_bucket_public_access_block.flow]
}
resource "aws_s3_bucket" "flow" {
  bucket_prefix = "${local.name}-flow-"
}
resource "aws_s3_bucket_versioning" "flow" {
  bucket = aws_s3_bucket.flow.id
  versioning_configuration { status = "Enabled" }
}
resource "aws_s3_bucket_public_access_block" "flow" {
  bucket                  = aws_s3_bucket.flow.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
