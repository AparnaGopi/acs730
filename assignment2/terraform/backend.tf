terraform {
  backend "s3" {
    bucket       = "acs730-tfstate-532264255350"
    key          = "assignment2/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
