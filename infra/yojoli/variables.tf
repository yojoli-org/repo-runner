variable "aws_region" {
  description = "Approved AWS region for this installation."
  type        = string
}

variable "aws_account_id" {
  description = "AWS account that owns this installation's runner infrastructure."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "Provide the approved 12-digit AWS account ID."
  }
}

variable "prefix" {
  description = "Unique resource prefix in the account and region. One per installation."
  type        = string
  default     = "yojoli"
}

variable "vpc_id" {
  description = "ID of an existing VPC with public subnets and an internet gateway route."
  type        = string
}

variable "subnet_ids" {
  description = "Existing public subnets. The managed runner security group allows no inbound traffic."
  type        = list(string)
}

variable "repository" {
  description = "The one repository this installation serves, as owner/repo."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.repository))
    error_message = "Use the full GitHub owner/repo name."
  }
}

# The label is not `yojoli`. The installing repository's own test refuses any workflow that names `- yojoli`,
# because that label belongs to the retired persistent OCI profile and a job naming it could be placed on a
# host that keeps state between runs (`tools/maintainer-agent/runner-isolation-diagnostic.test.mjs`). A label
# this pool advertises therefore has to be one no other runner carries, and a job naming it has to be a job
# that can only land here. Renaming it later is a label change on both sides, never an alias: two runners
# advertising the same label make every placement ambiguous at once.
variable "runner_label" {
  description = "Extra label this pool advertises, beside self-hosted/Linux/ARM64. One per installation, and never one another runner already carries."
  type        = string
  default     = "yojoli-aws"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.runner_label))
    error_message = "Use a lowercase label, 2-21 characters, letters, digits and hyphens."
  }
}

variable "github_app_parameters" {
  description = "References to this installation's own GitHub App secrets. Supply identifiers only, never values."
  type = object({
    id_ssm             = object({ arn = string, name = string })
    key_base64_ssm     = object({ arn = string, name = string })
    webhook_secret_ssm = object({ arn = string, name = string })
  })
}

variable "instance_types" {
  description = "On-demand instance types for the pool, in preference order. Every type must be free-tier eligible while the account is on AWS's Free plan."
  type        = list(string)
  default     = ["t4g.small"]

  validation {
    condition     = length(var.instance_types) > 0
    error_message = "Name at least one instance type."
  }
}

variable "runners_maximum_count" {
  description = "Ceiling the pool scales to. Zero idle workers is the default; raising this is a budget decision."
  type        = number
  default     = 1

  validation {
    condition     = var.runners_maximum_count >= 1 && var.runners_maximum_count <= 20
    error_message = "Use a ceiling between 1 and 20, and record the budget that supports it."
  }
}

variable "scale_up_reserved_concurrent_executions" {
  description = "Reserve one scale-up Lambda slot, or use shared concurrency for an isolated smoke test."
  type        = number
  default     = 1

  validation {
    condition     = contains([-1, 1], var.scale_up_reserved_concurrent_executions)
    error_message = "Use 1 for a reserved slot or -1 for shared concurrency."
  }
}

variable "runtime_permissions_boundary_arn" {
  description = "Customer-managed permissions boundary for the roles this stack creates."
  type        = string
  default     = null

  validation {
    condition = var.runtime_permissions_boundary_arn == null ? true : can(regex(
      "^arn:aws:iam::${var.aws_account_id}:policy/[A-Za-z0-9_+=,.@/-]+$",
      var.runtime_permissions_boundary_arn,
    ))
    error_message = "The permissions boundary must be a managed policy in this installation's account."
  }
}
