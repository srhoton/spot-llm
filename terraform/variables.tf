variable "region" {
  type    = string
  default = "us-west-2"
}

variable "aws_profile" {
  description = "AWS CLI profile to use, including SSO profiles. If unset, AWS_PROFILE and the usual credential sources apply."
  type        = string
  default     = null
}

variable "name" {
  type    = string
  default = "llm-spot"
}

variable "ami_id" {
  description = "AMI built by Packer. Pinned on purpose, so a new build never deploys by itself."
  type        = string
  validation {
    condition     = can(regex("^ami-[0-9a-f]+$", var.ami_id))
    error_message = "ami_id must look like ami-0123456789abcdef0."
  }
}

variable "instance_types" {
  description = "Acceptable sizes, best first. Each needs about 80 GB of total GPU memory for NemoChonk, and a GPU type the AMI was built for."
  type        = list(string)
  default     = ["g7e.2xlarge", "g7e.4xlarge", "g6.12xlarge", "g5.12xlarge"]
}

variable "use_spot" {
  description = "Set to false to fall back to on-demand when spot has no capacity."
  type        = bool
  default     = true
}

variable "vpc_id" {
  type = string
}

variable "subnet_tags" {
  description = "Tags that identify the private subnets. Keys and values are case-sensitive."
  type        = map(string)
  default     = { tier = "private" }
}

variable "client_security_group_ids" {
  description = "Security groups allowed to reach port 8080. Normally the Tailscale subnet router's."
  type        = list(string)
  default     = []
}

variable "client_cidrs" {
  description = "Address ranges allowed to reach port 8080. Use this if the router is in another VPC or has SNAT turned off."
  type        = list(string)
  default     = []
}

variable "dns" {
  description = "Optional Route 53 record that follows the server, such as { zone_id = \"Z123\", name = \"llm.internal.example.com\" }."
  type = object({
    zone_id = string
    name    = string
  })
  default = null
}

variable "active_model" {
  type    = string
  default = "nemochonk"
  validation {
    condition     = can(regex("^[a-z0-9-]+$", var.active_model))
    error_message = "active_model must be a key in var.models, such as nemochonk, muse-glimmer or qwen4."
  }
}

variable "ctx_size" {
  description = "Context window in tokens for each slot. If unset, the active model's own setting applies (256K)."
  type        = number
  default     = null
}

variable "parallel" {
  description = "Slots, meaning requests served at once. Each gets the full ctx_size. If unset, the active model's own setting applies (4)."
  type        = number
  default     = null
  validation {
    condition     = var.parallel == null ? true : var.parallel >= 1 && floor(var.parallel) == var.parallel
    error_message = "parallel must be a whole number, 1 or higher."
  }
}

variable "models" {
  description = "files are paths inside the Hugging Face repo. List the first shard first."
  type = map(object({
    hf_repo     = string
    hf_revision = optional(string, "main")
    files       = list(string)
    ctx_size    = optional(number, 262144)
    parallel    = optional(number, 4)
    extra_args  = optional(string, "")
  }))
  default = {
    nemochonk = {
      hf_repo = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF"
      files = [
        "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00001-of-00002.gguf",
        "UD-Q8_K_XL/NemoChonk-Nano-95B-A7B-Preview-UD-Q8_K_XL-00002-of-00002.gguf",
      ]
      extra_args = "--temp 1.0 --top-p 1.0 --top-k 0 --min-p 0.005"
    }
    muse-glimmer = {
      hf_repo = "unsloth/Muse-Glimmer-1.5-30B-GGUF"
      files   = ["Muse-Glimmer-1.5-30B-Q8_0.gguf"]
    }
    qwen4 = {
      hf_repo = "unsloth/Qwen4-35B-A3B-GGUF"
      files = [
        "UD-Q8_K_XL/Qwen4-35B-A3B-UD-Q8_K_XL-00001-of-00002.gguf",
        "UD-Q8_K_XL/Qwen4-35B-A3B-UD-Q8_K_XL-00002-of-00002.gguf",
      ]
      # Keeps the 22 GB n-gram lookup table in system memory instead of on the GPU.
      extra_args = "--override-tensor per_layer_token_embd=CPU --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0.0"
    }
  }
}

variable "schedule" {
  description = "Optional automatic start and stop, as cron expressions in the given time zone."
  type = object({
    start    = string
    stop     = string
    timezone = optional(string, "America/New_York")
  })
  default = null
}
