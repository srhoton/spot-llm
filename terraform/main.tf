locals {
  model    = var.models[var.active_model]
  parallel = coalesce(var.parallel, local.model.parallel)
  # llama-server divides its context between slots, so multiply to give each slot the full window.
  ctx_total = coalesce(var.ctx_size, local.model.ctx_size) * local.parallel
}

# ---------- Network: tagged private subnets, in AZs that offer the instance types ----------

data "aws_vpc" "this" {
  id = var.vpc_id
}

data "aws_ec2_instance_type_offerings" "gpu" {
  location_type = "availability-zone"
  filter {
    name   = "instance-type"
    values = var.instance_types
  }
}

data "aws_subnets" "gpu" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.this.id]
  }
  filter {
    name   = "availability-zone"
    values = distinct(data.aws_ec2_instance_type_offerings.gpu.locations)
  }
  dynamic "filter" {
    for_each = var.subnet_tags
    content {
      name   = "tag:${filter.key}"
      values = [filter.value]
    }
  }
}

# A warning only. Without this endpoint, every start pulls the model through NAT.
check "s3_gateway_endpoint" {
  data "aws_vpc_endpoint" "s3" {
    vpc_id       = data.aws_vpc.this.id
    service_name = "com.amazonaws.${var.region}.s3"
    filter {
      name   = "vpc-endpoint-type"
      values = ["Gateway"]
    }
  }
  assert {
    condition     = length(data.aws_vpc_endpoint.s3.route_table_ids) > 0
    error_message = "The S3 gateway endpoint isn't attached to any route table, so model downloads will go through NAT."
  }
}

resource "aws_security_group" "this" {
  name_prefix = "${var.name}-"
  description = "LLM server"
  vpc_id      = data.aws_vpc.this.id

  ingress {
    description     = "llama-server"
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = var.client_security_group_ids
    cidr_blocks     = var.client_cidrs
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  lifecycle {
    create_before_destroy = true
    precondition {
      condition     = length(var.client_security_group_ids) + length(var.client_cidrs) > 0
      error_message = "Set client_security_group_ids (the Tailscale router's security group) or client_cidrs, or nothing can reach the server."
    }
  }
}

# ---------- Storage: model cache (models/) and your files (work/) ----------

resource "aws_s3_bucket" "this" {
  bucket_prefix = "${var.name}-"
}

resource "aws_s3_bucket_public_access_block" "this" {
  bucket                  = aws_s3_bucket.this.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "this" {
  bucket = aws_s3_bucket.this.id
  rule {
    id     = "abort-stale-uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# ---------- Permissions ----------

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "bucket" {
  statement {
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.this.arn]
  }
  statement {
    actions   = ["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"]
    resources = ["${aws_s3_bucket.this.arn}/models/*", "${aws_s3_bucket.this.arn}/work/*"]
  }
}

# Lets the server point its own DNS record at itself, and nothing else in the zone.
data "aws_iam_policy_document" "dns" {
  count = var.dns == null ? 0 : 1
  statement {
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = ["arn:aws:route53:::hostedzone/${var.dns.zone_id}"]
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsNormalizedRecordNames"
      values   = [lower(trimsuffix(var.dns.name, "."))]
    }
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsRecordTypes"
      values   = ["A"]
    }
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsActions"
      values   = ["UPSERT"]
    }
  }
}

resource "aws_iam_role_policy" "dns" {
  count  = var.dns == null ? 0 : 1
  name   = "dns"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.dns[0].json
}

resource "aws_iam_role" "this" {
  name_prefix        = "${var.name}-"
  assume_role_policy = data.aws_iam_policy_document.assume.json
}

resource "aws_iam_role_policy" "bucket" {
  name   = "bucket"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.bucket.json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.this.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "this" {
  name_prefix = "${var.name}-"
  role        = aws_iam_role.this.name
}

# ---------- Compute ----------

resource "aws_launch_template" "this" {
  name_prefix = "${var.name}-"
  image_id    = var.ami_id

  vpc_security_group_ids = [aws_security_group.this.id]

  user_data = base64encode(templatefile("${path.module}/user_data.sh.tftpl", {
    bucket      = aws_s3_bucket.this.id
    model_name  = var.active_model
    model_main  = local.model.files[0]
    model_files = join(" ", local.model.files)
    hf_repo     = local.model.hf_repo
    hf_revision = local.model.hf_revision
    ctx_size    = local.ctx_total
    parallel    = local.parallel
    extra_args  = local.model.extra_args
    dns_zone_id = var.dns == null ? "" : var.dns.zone_id
    dns_name    = var.dns == null ? "" : var.dns.name
  }))

  iam_instance_profile {
    arn = aws_iam_instance_profile.this.arn
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = var.name, Project = var.name }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Name = var.name, Project = var.name }
  }
}

resource "aws_autoscaling_group" "this" {
  name                = var.name
  min_size            = 0
  max_size            = 1
  desired_capacity    = 0
  vpc_zone_identifier = data.aws_subnets.gpu.ids

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = 0
      on_demand_percentage_above_base_capacity = var.use_spot ? 0 : 100
      spot_allocation_strategy                 = "price-capacity-optimized"
    }
    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.this.id
        version            = aws_launch_template.this.latest_version
      }
      dynamic "override" {
        for_each = var.instance_types
        content {
          instance_type = override.value
        }
      }
    }
  }

  # llmctl and the schedule own these; terraform apply won't start or stop the server.
  lifecycle {
    ignore_changes = [desired_capacity, min_size, max_size]
    precondition {
      condition     = length(data.aws_subnets.gpu.ids) > 0
      error_message = "No subnets in this VPC match subnet_tags in an availability zone that offers these instance types."
    }
  }

  depends_on = [aws_iam_role_policy.bucket, aws_iam_role_policy.dns, aws_iam_role_policy_attachment.ssm]
}

resource "aws_autoscaling_schedule" "this" {
  for_each = var.schedule == null ? {} : {
    start = { cron = var.schedule.start, desired = 1 }
    stop  = { cron = var.schedule.stop, desired = 0 }
  }
  scheduled_action_name  = each.key
  autoscaling_group_name = aws_autoscaling_group.this.name
  recurrence             = each.value.cron
  time_zone              = var.schedule.timezone
  min_size               = 0
  max_size               = 1
  desired_capacity       = each.value.desired
}
