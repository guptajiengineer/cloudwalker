resource "aws_backup_vault" "db" { name = local.name }
resource "aws_backup_plan" "db" {
  name = local.name
  rule {
    rule_name         = "daily"
    target_vault_name = aws_backup_vault.db.name
    schedule          = "cron(0 5 * * ? *)"
    lifecycle { delete_after = var.database.backup_days }
  }
}
resource "aws_iam_role" "backup" {
  name               = "${local.name}-backup"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "backup.amazonaws.com" } }] })
}
resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}
resource "aws_backup_selection" "db" {
  name         = local.name
  plan_id      = aws_backup_plan.db.id
  iam_role_arn = aws_iam_role.backup.arn
  resources    = [aws_db_instance.db.arn]
  depends_on   = [aws_iam_role_policy_attachment.backup]
}
