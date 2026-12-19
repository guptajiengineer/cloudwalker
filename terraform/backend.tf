terraform {
  backend "s3" {
    bucket       = "cloudwalker-tfstate-6a89c823100e2997a11bd9ca9f"
    key          = "dev/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}