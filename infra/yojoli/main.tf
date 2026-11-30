terraform {
  required_version = ">= 1.10, < 2.0"

  backend "s3" {
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.33"
    }
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

# One installation, one repository, one pool.
#
# A second repository is a second installation with its own GitHub App and its own stack, never
# another entry in this list: the App carries `administration=write`, so its repository scope is
# exactly the blast radius of a leaked key. The whitelist is a list because the module takes one,
# not because more entries belong here.
module "yojoli" {
  source  = "github-aws-runners/github-runner/aws"
  version = "8.1.1"

  prefix     = var.prefix
  aws_region = var.aws_region
  vpc_id     = var.vpc_id
  subnet_ids = var.subnet_ids

  github_app                = var.github_app_parameters
  role_permissions_boundary = var.runtime_permissions_boundary_arn

  repository_white_list       = [var.repository]
  runner_extra_labels         = [var.runner_label]
  enable_organization_runners = false

  runner_os                               = "linux"
  runner_architecture                     = "arm64"
  instance_types                          = var.instance_types
  instance_target_capacity_type           = "on-demand"
  runners_maximum_count                   = var.runners_maximum_count
  scale_up_reserved_concurrent_executions = var.scale_up_reserved_concurrent_executions
  enable_ephemeral_runners                = true
  enable_jit_config                       = true
  enable_job_queued_check                 = true
  enable_runner_bidirectional_label_match = true
  enable_dynamic_labels                   = false
  enable_ssm_on_runners                   = false
  associate_public_ipv4_address           = true
  enable_managed_runner_security_group    = true
  pool_config                             = []
  idle_config                             = []
  logging_retention_in_days               = 7

  # `runner_metadata_options` is deliberately not set. The module starts a runner by reading its
  # instance metadata tags and instance identity from IMDS, so the endpoint has to stay enabled and
  # the default (IMDSv2 required, hop limit 1) is the strictest form that still boots. What keeps
  # IMDS out of a job's reach is the job container the workflow declares, not the endpoint: a
  # containerless pool would let a job holding no credentials mint the instance role's. That is why
  # the workflows keep their `container:` block and why the baked Debian AMI is a fallback rather
  # than the plan.

  webhook_lambda_zip                = "${path.module}/artifacts/webhook.zip"
  runners_lambda_zip                = "${path.module}/artifacts/runners.zip"
  runner_binaries_syncer_lambda_zip = "${path.module}/artifacts/runner-binaries-syncer.zip"
}

output "webhook_endpoint" {
  description = "URL to configure as the GitHub App's webhook for this installation."
  value       = module.yojoli.webhook.endpoint
}

output "runner_label" {
  description = "The extra label a workflow names to select this pool, beside self-hosted/Linux/ARM64."
  value       = var.runner_label
}

output "runners_maximum_count" {
  description = "The ceiling this pool scales to. Raise it deliberately, with the budget recorded."
  value       = var.runners_maximum_count
}
