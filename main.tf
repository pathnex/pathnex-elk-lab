terraform {
  required_version = ">= 1.5.0"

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

locals {
  name_prefix      = var.name_prefix
  ssh_ingress_cidr = var.ssh_ingress_cidr != null ? var.ssh_ingress_cidr : var.kibana_ingress_cidr

  target1_service_name = "pathnex-app"
  target2_service_name = "pathnex-payments"

  docker_compose_yml = templatefile("${path.module}/docker-compose.yml.tpl", {
    elastic_version  = var.elastic_version
    elastic_password = var.elastic_password
  })

  logstash_pipeline = templatefile("${path.module}/logstash.conf.tpl", {})

  monitor_user_data = templatefile("${path.module}/user_data_monitor.sh.tpl", {
    docker_compose_yml = local.docker_compose_yml
    logstash_pipeline  = local.logstash_pipeline
    elastic_password   = var.elastic_password
  })

  filebeat_yml = templatefile("${path.module}/filebeat.yml.tpl", {
    logstash_host = aws_instance.monitor.private_ip
  })

  target1_user_data = templatefile("${path.module}/user_data_target.sh.tpl", {
    filebeat_yml    = local.filebeat_yml
    elastic_version = var.elastic_version
    service_name    = local.target1_service_name
  })

  target2_user_data = templatefile("${path.module}/user_data_target.sh.tpl", {
    filebeat_yml    = local.filebeat_yml
    elastic_version = var.elastic_version
    service_name    = local.target2_service_name
  })
}

data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_ami" "ubuntu_2204" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# -------------------------
# Networking: VPC + Subnets
# -------------------------
resource "aws_vpc" "lab" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = { Name = "${local.name_prefix}-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.lab.id
  tags   = { Name = "${local.name_prefix}-igw" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.lab.id
  cidr_block              = var.public_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true

  tags = { Name = "${local.name_prefix}-public" }
}

resource "aws_subnet" "private" {
  vpc_id            = aws_vpc.lab.id
  cidr_block        = var.private_subnet_cidr
  availability_zone = data.aws_availability_zones.available.names[0]

  tags = { Name = "${local.name_prefix}-private" }
}

resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${local.name_prefix}-nat-eip" }
}

resource "aws_nat_gateway" "nat" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public.id
  depends_on    = [aws_internet_gateway.igw]

  tags = { Name = "${local.name_prefix}-nat" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.lab.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = { Name = "${local.name_prefix}-public-rt" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.lab.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat.id
  }

  tags = { Name = "${local.name_prefix}-private-rt" }
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# -------------------------
# Security Groups
# -------------------------
resource "aws_security_group" "monitor" {
  name        = "${local.name_prefix}-monitor-sg"
  description = "Monitor host (SSH, Kibana, optional ES HTTP)"
  vpc_id      = aws_vpc.lab.id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [local.ssh_ingress_cidr]
  }

  ingress {
    description = "Kibana"
    from_port   = 5601
    to_port     = 5601
    protocol    = "tcp"
    cidr_blocks = [var.kibana_ingress_cidr]
  }

  ingress {
    description = "Elasticsearch HTTP (optional)"
    from_port   = 9200
    to_port     = 9200
    protocol    = "tcp"
    cidr_blocks = [local.ssh_ingress_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.name_prefix}-monitor-sg" }
}

resource "aws_security_group" "target" {
  name        = "${local.name_prefix}-target-sg"
  description = "Targets (private) shipping logs to monitor"
  vpc_id      = aws_vpc.lab.id

  ingress {
    description     = "SSH from monitor (ProxyJump)"
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.monitor.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${local.name_prefix}-target-sg" }
}

# -------------------------
# EC2 Instances
# -------------------------
resource "aws_instance" "monitor" {
  ami                         = data.aws_ami.ubuntu_2204.id
  instance_type               = var.monitor_instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.monitor.id]
  associate_public_ip_address = true
  key_name                    = var.key_name
  user_data                   = local.monitor_user_data

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
  }

  tags = {
    Name = "${local.name_prefix}-monitor"
    Role = "monitor"
  }

  depends_on = [aws_route_table_association.public]
}

resource "aws_instance" "target" {
  ami                         = data.aws_ami.ubuntu_2204.id
  instance_type               = var.target_instance_type
  subnet_id                   = aws_subnet.private.id
  vpc_security_group_ids      = [aws_security_group.target.id]
  associate_public_ip_address = false
  key_name                    = var.key_name
  user_data                   = local.target1_user_data

  root_block_device {
    volume_size = 15
    volume_type = "gp3"
  }

  tags = {
    Name = "${local.name_prefix}-target-1"
    Role = "target"
  }

  depends_on = [aws_route_table_association.private, aws_instance.monitor]
}

resource "aws_instance" "target2" {
  count                       = var.create_target2 ? 1 : 0
  ami                         = data.aws_ami.ubuntu_2204.id
  instance_type               = var.target_instance_type
  subnet_id                   = aws_subnet.private.id
  vpc_security_group_ids      = [aws_security_group.target.id]
  associate_public_ip_address = false
  key_name                    = var.key_name
  user_data                   = local.target2_user_data

  tags = {
    Name = "${local.name_prefix}-target-2"
    Role = "target"
  }

  depends_on = [aws_route_table_association.private, aws_instance.monitor]
}

resource "aws_security_group_rule" "monitor_logstash_from_targets" {
  type                     = "ingress"
  description              = "Logstash Beats (5044) from targets"
  security_group_id        = aws_security_group.monitor.id
  from_port                = 5044
  to_port                  = 5044
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.target.id
}

#resource "aws_security_group_rule" "target_ssh_from_monitor" {
#  type                     = "ingress"
#  description              = "SSH from monitor"
#  security_group_id        = aws_security_group.target.id
#  from_port                = 22
#  to_port                  = 22
#  protocol                 = "tcp"
#  source_security_group_id = aws_security_group.monitor.id
#}