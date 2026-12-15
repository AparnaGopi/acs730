# ACS730 final practice -- supporting AWS infrastructure for the deployed app.
#

terraform {
  required_version = "~> 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

variable "aws_region" {
  description = "Region this configuration targets."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Short project name, used as a prefix for every resource name."
  type        = string
  default     = "acs730-final"
}

variable "vpc_cidr" {
  description = "CIDR block for the application VPC."
  type        = string
  default     = "10.40.0.0/16"
}

variable "app_port" {
  description = "TCP port the application container listens on."
  type        = number
  default     = 8000
}

variable "node_port" {
  description = "Kubernetes NodePort the acs730-web Service is exposed on."
  type        = number
  default     = 30080
}

variable "allowed_ingress_cidr" {
  description = "The only CIDR allowed to reach the NodePort (e.g. your own IP as x.x.x.x/32). No default on purpose."
  type        = string

  validation {
    condition     = can(cidrhost(var.allowed_ingress_cidr, 0)) && var.allowed_ingress_cidr != "0.0.0.0/0"
    error_message = "allowed_ingress_cidr must be a valid IPv4 CIDR and must not be 0.0.0.0/0."
  }
}

variable "app_health_check_fqdn" {
  description = "Public DNS name of the node serving the NodePort, probed by the Route 53 health check."
  type        = string
  default     = "app.example.com"
}

variable "alarm_email" {
  description = "Optional e-mail address subscribed to the alarm topic. Empty means no subscription."
  type        = string
  default     = ""
}

data "aws_caller_identity" "current" {}

locals {
  common_tags = {
    Project   = var.project
    ManagedBy = "terraform"
  }
}

resource "aws_vpc" "app" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(local.common_tags, {
    Name = "${var.project}-vpc"
  })
}

resource "aws_subnet" "app" {
  vpc_id            = aws_vpc.app.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 1)
  availability_zone = "${var.aws_region}a"

  tags = merge(local.common_tags, {
    Name = "${var.project}-app"
  })
}

# Ingress only on the NodePort, only from a caller-supplied CIDR.
resource "aws_security_group" "app" {
  name        = "${var.project}-app"
  description = "Application node access"
  vpc_id      = aws_vpc.app.id

  ingress {
    description = "acs730-web NodePort from the trusted CIDR only"
    from_port   = var.node_port
    to_port     = var.node_port
    protocol    = "tcp"
    cidr_blocks = [var.allowed_ingress_cidr]
  }

  egress {
    description = "Package and registry traffic within the VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  tags = merge(local.common_tags, {
    Name = "${var.project}-app"
  })
}

output "vpc_id" {
  description = "ID of the application VPC."
  value       = aws_vpc.app.id
}

output "app_security_group_id" {
  description = "ID of the application security group."
  value       = aws_security_group.app.id
}
