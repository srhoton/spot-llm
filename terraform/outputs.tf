output "asg_name" {
  value = aws_autoscaling_group.this.name
}

output "bucket" {
  value = aws_s3_bucket.this.id
}

output "region" {
  value = var.region
}

output "url" {
  value = var.dns == null ? "" : "http://${trimsuffix(var.dns.name, ".")}:8080"
}

output "subnet_ids" {
  description = "Subnets the server can launch in. Check these are the ones you expect."
  value       = data.aws_subnets.gpu.ids
}

output "aws_profile" {
  value = var.aws_profile == null ? "" : var.aws_profile
}
