variable "github" {
  type = object({
    repository   = string
    branch       = string
    provider_arn = optional(string)
  })
  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github.repository)) && length(var.github.branch) > 0
    error_message = "Supply owner/repository and a release branch."
  }
}
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.github.provider_arn == null ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}
resource "aws_iam_role" "publisher" {
  name = "${local.name}-publisher"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow", Action = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = var.github.provider_arn == null ? aws_iam_openid_connect_provider.github[0].arn : var.github.provider_arn }
      Condition = { StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:${var.github.repository}:ref:refs/heads/${var.github.branch}"
      } }
    }]
  })
}
resource "aws_iam_role_policy" "publisher" {
  role = aws_iam_role.publisher.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
    { Effect = "Allow", Action = ["ecr:BatchCheckLayerAvailability", "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage", "ecr:DescribeImages"], Resource = aws_ecr_repository.app.arn },
    { Effect = "Allow", Action = "sns:Publish", Resource = aws_sns_topic.alerts.arn }
  ] })
}
output "publisher_role_arn" { value = aws_iam_role.publisher.arn }
