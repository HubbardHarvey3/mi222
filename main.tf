terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.28" # 6.28.0 added invoked_via_function_url (lambda.tf)
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
  required_version = ">= 1.4"
  backend "s3" {
    bucket = "my-precious-state-bucket-hhh"
    key    = "222commission-site"
    region = "us-east-1"
  }
}

provider "aws" {
  profile = "default"
  region  = "us-east-1"
}

data "aws_caller_identity" "current" {}

locals {
  domain    = "222commission.org"
  canonical = "www.${local.domain}" # existing site and links use www

  default_tags = {
    Lightsail = "222WP"
  }
}

# Set in terraform.tfvars (not committed; see terraform.tfvars.example).
variable "notify_recipients" {
  description = "Addresses that receive prayer-letter signup notifications"
  type        = list(string)
}

variable "notify_from" {
  description = "Sender for notifications; must be on the SES-verified domain"
  type        = string
  default     = "website@222commission.org"
}
