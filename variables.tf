variable "aws_region" {
  description = "AWS region for the lab"
  type        = string
  default     = "us-east-1"
}

variable "name_prefix" {
  description = "Prefix applied to AWS resource names/tags"
  type        = string
  default     = "pathnex-elk-lab"
}

variable "vpc_cidr" {
  description = "CIDR block for the lab VPC"
  type        = string
  default     = "10.52.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block for the public subnet (monitor host)"
  type        = string
  default     = "10.52.1.0/24"
}

variable "private_subnet_cidr" {
  description = "CIDR block for the private subnet (target hosts)"
  type        = string
  default     = "10.52.2.0/24"
}

variable "monitor_instance_type" {
  description = "EC2 instance type for the monitoring VM (Elastic stack)"
  type        = string
  default     = "t3.micro"
}

variable "target_instance_type" {
  description = "EC2 instance type for the target VMs"
  type        = string
  default     = "t3.micro"
}

variable "key_name" {
  description = "Existing EC2 key pair name for SSH access"
  type        = string
  default     = "Demo"
}

variable "kibana_ingress_cidr" {
  description = "CIDR allowed to access Kibana on port 5601 (set to your IP/32 for safety)"
  type        = string
  default     = "0.0.0.0/0"

  validation {
    condition     = can(cidrhost(var.kibana_ingress_cidr, 0))
    error_message = "kibana_ingress_cidr must be a valid CIDR, e.g. 203.0.113.10/32."
  }
}

variable "ssh_ingress_cidr" {
  description = "CIDR allowed to SSH into the monitor host. Defaults to kibana_ingress_cidr when null."
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.ssh_ingress_cidr == null ? true : can(cidrhost(var.ssh_ingress_cidr, 0))
    error_message = "ssh_ingress_cidr must be null or a valid CIDR."
  }
}

variable "elastic_version" {
  description = "Elastic Stack version (must match across ES/Kibana/Logstash/Filebeat)"
  type        = string
  default     = "8.13.4"
}

variable "elastic_password" {
  description = "Password for the built-in elastic user"
  type        = string
  default     = "Pathnex@2026!"
  sensitive   = true
}

variable "create_target2" {
  description = "Create a second target instance to demo multi-host/service dashboards"
  type        = bool
  default     = true
}