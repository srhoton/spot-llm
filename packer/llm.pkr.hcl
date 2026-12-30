packer {
  required_plugins {
    amazon = {
      source  = "github.com/hashicorp/amazon"
      version = ">= 1.3.0"
    }
  }
}

variable "region" {
  type    = string
  default = "us-west-2"
}

# An AWS CLI profile, including SSO profiles. If unset, AWS_PROFILE applies.
variable "aws_profile" {
  type    = string
  default = null
}

variable "instance_type" {
  type    = string
  default = "g6.2xlarge"
}

variable "llama_tag" {
  type    = string
  default = "b13816"
}

variable "cuda_archs" {
  type    = string
  default = "86;89;120"
}

variable "vpc_id" {
  type = string
}

# build.sh sets this, trying one zone at a time.
variable "subnet_id" {
  type    = string
  default = ""
  validation {
    condition     = length(var.subnet_id) > 0
    error_message = "Run ./build.sh VPC_ID instead of packer build. It finds a zone with capacity. To pick the subnet yourself, set subnet_id with -var."
  }
}

data "amazon-parameterstore" "base" {
  profile = var.aws_profile
  region  = var.region
  name    = "/aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-24.04/latest/ami-id"
}

locals {
  stamp = formatdate("YYYYMMDD-hhmm", timestamp())
}

source "amazon-ebs" "llm" {
  profile       = var.aws_profile
  region        = var.region
  instance_type = var.instance_type
  source_ami    = data.amazon-parameterstore.base.value
  vpc_id        = var.vpc_id
  subnet_id     = var.subnet_id
  ami_name      = "llm-server-${var.llama_tag}-${local.stamp}"

  # Connects through SSM, so the build needs no public IP or inbound rule.
  ssh_username              = "ubuntu"
  ssh_interface             = "session_manager"
  ssh_clear_authorized_keys = true
  pause_before_ssm          = "30s"
  temporary_iam_instance_profile_policy_document {
    Version = "2012-10-17"
    Statement {
      Effect = "Allow"
      Action = [
        "ssm:UpdateInstanceInformation",
        "ssmmessages:CreateControlChannel",
        "ssmmessages:CreateDataChannel",
        "ssmmessages:OpenControlChannel",
        "ssmmessages:OpenDataChannel",
        "ec2messages:*",
      ]
      Resource = ["*"]
    }
  }

  imds_support = "v2.0"
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  launch_block_device_mappings {
    device_name           = "/dev/sda1"
    volume_size           = 100
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  tags = {
    Name      = "llm-server"
    LlamaTag  = var.llama_tag
    SourceAMI = data.amazon-parameterstore.base.value
  }
}

build {
  sources = ["source.amazon-ebs.llm"]

  provisioner "file" {
    source      = "${path.root}/../image"
    destination = "/tmp"
  }

  provisioner "shell" {
    inline = [
      "sudo LLAMA_TAG='${var.llama_tag}' CUDA_ARCHS='${var.cuda_archs}' bash /tmp/image/setup.sh",
      "rm -rf /tmp/image",
      "sudo apt-get clean",
      "sudo cloud-init clean --logs --machine-id",
    ]
  }

  post-processor "manifest" {
    output = "${path.root}/manifest.json"
  }
}
