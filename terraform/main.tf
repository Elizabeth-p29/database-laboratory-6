terraform {
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 5.0" }
    random = { source = "hashicorp/random" }
  }
}
provider "aws" { region = "us-east-1" }

variable "db_password" {
  type      = string
  sensitive = true #TF_VAR_db_password; лише букви і цифри (потрапляє в env-файл)
}
variable "my_ip_cidr" { type = string } # "1.2.3.4/32" - для SSH
variable "repo_url" { type = string }   #публічний git-репозиторій з кодом
variable "key_name" { default = "vockey" }
variable "mode" { default = "2pc" } #"simple" = рівень 1

data "aws_vpc" "default" { default = true }
data "aws_subnets" "all" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}
data "aws_subnets" "az_a" { #t3.micro доступний не в усіх AZ - фіксуємо us-east-1a
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
  filter {
    name   = "availability-zone"
    values = ["us-east-1a"]
  }
}
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]
  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-x86_64"]
  }
}

resource "random_id" "suffix" { byte_length = 4 }

#Security groups
resource "aws_security_group" "shop" {
  name = "lab6-shop"
  ingress {
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "warehouse" {
  name = "lab6-warehouse"
  ingress {
    from_port       = 8081
    to_port         = 8081
    protocol        = "tcp"
    security_groups = [aws_security_group.shop.id]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "bank" {
  name = "lab6-bank"
  ingress {
    from_port       = 8082
    to_port         = 8082
    protocol        = "tcp"
    security_groups = [aws_security_group.shop.id]
  }
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "aws_security_group" "rds" {
  name = "lab6-rds"
  ingress {
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.shop.id, aws_security_group.warehouse.id, aws_security_group.bank.id]
  }
}

#RDS (один екземпляр, три бази створюють самі сервіси)
resource "aws_db_subnet_group" "db" {
  name       = "lab6-db-subnets"
  subnet_ids = data.aws_subnets.all.ids
}
resource "aws_db_instance" "db" {
  identifier              = "lab6-db"
  engine                  = "mysql"
  engine_version          = "8.0"
  instance_class          = "db.t3.micro"
  allocated_storage       = 20
  username                = "admin"
  password                = var.db_password
  db_subnet_group_name    = aws_db_subnet_group.db.name
  vpc_security_group_ids  = [aws_security_group.rds.id]
  publicly_accessible     = false
  multi_az                = false
  skip_final_snapshot     = true
  backup_retention_period = 0
}

#S3
resource "aws_s3_bucket" "b" {
  bucket        = "lab6-shop-${random_id.suffix.hex}"
  force_destroy = true # terraform destroy видаляє і чеки
}

#EC2
locals {
  db_env = ["DB_HOST=${aws_db_instance.db.address}", "DB_USER=admin", "DB_PASSWORD=${var.db_password}"]
}

resource "aws_instance" "warehouse" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = data.aws_subnets.az_a.ids[0]
  vpc_security_group_ids = [aws_security_group.warehouse.id]
  key_name               = var.key_name
  iam_instance_profile   = "LabInstanceProfile"
  tags                   = { Name = "lab6-warehouse" }
  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    service = "warehouse", repo_url = var.repo_url
    env_lines = join("\n", concat(local.db_env, ["PORT=8081"]))
  })
}
resource "aws_instance" "bank" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = "t3.micro"
  subnet_id              = data.aws_subnets.az_a.ids[0]
  vpc_security_group_ids = [aws_security_group.bank.id]
  key_name               = var.key_name
  iam_instance_profile   = "LabInstanceProfile"
  tags                   = { Name = "lab6-bank" }
  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    service = "bank", repo_url = var.repo_url
    env_lines = join("\n", concat(local.db_env, ["PORT=8082"]))
  })
}
resource "aws_instance" "shop" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = "t3.micro"
  subnet_id                   = data.aws_subnets.az_a.ids[0]
  vpc_security_group_ids      = [aws_security_group.shop.id]
  key_name                    = var.key_name
  iam_instance_profile        = "LabInstanceProfile"
  associate_public_ip_address = true
  tags                        = { Name = "lab6-shop" }
  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    service = "shop", repo_url = var.repo_url
    env_lines = join("\n", concat(local.db_env, [
      "PORT=8080", "MODE=${var.mode}", "DECISION_DELAY=0", "S3_BUCKET=${aws_s3_bucket.b.bucket}",
      "WAREHOUSE_URL=http://${aws_instance.warehouse.private_ip}:8081",
      "BANK_URL=http://${aws_instance.bank.private_ip}:8082"]))
  })
}
#Склад і Банк у публічній підмережі отримують публічну IP лише для встановлення пакетів (egress);
#Вхідний трафік на них дозволений тільки від SG Магазину + SSH з вашої IP.

output "shop_url" { value = "http://${aws_instance.shop.public_ip}:8080" }
output "shop_ip" { value = aws_instance.shop.public_ip }
output "rds_endpoint" { value = aws_db_instance.db.address }
output "bucket" { value = aws_s3_bucket.b.bucket }
