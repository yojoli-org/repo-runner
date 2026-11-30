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

  # The agent must run as uid 1001, which is the uid the approved job image declares (`USER 1001:1001`). That
  # parity is not cosmetic: the agent creates `/__w/_temp/_runner_file_commands` and the container's post-steps
  # write to it, so with the agent on uid 1000 every containerised job failed in its post-step with `EACCES`
  # (run 46425891351). GitHub's hosted runners have this parity for the same reason, and the retired OCI host
  # bought it with a docker wrapper pinning `--user` to its agent's uid.
  #
  # The uid moves on `ec2-user` rather than a new user, because the module's install and start paths are built
  # around that name: it installs the agent as `ec2-user`, chowns to it, and starts the agent as it. A second
  # account therefore has to be threaded through paths that cannot be configured, which is how the first attempt
  # at this left the agent registered and never online.
  #
  # This snippet is spliced into the module's own user-data script, so it carries no shebang and sets no shell
  # options: `set -u` there would abort the rest of that script on the first unset variable it reads.
  #
  # The swap file is why a 2 GiB free-tier instance can run the repository's checks at all. The account is on
  # AWS's Free plan, and every free-tier arm64 type tops out at 2 GiB; the suite installs the locked
  # dependencies and then runs type-checks, tests and a build, which took the node process past 2 GiB and was
  # killed with no failing assertion and no `::error::` (run 46426728867). 4 GiB of swap on the instance's own
  # volume turns that kill into a slower run. It holds nothing across runs because the instance does not
  # survive its job, and it is sized to the volume rather than to the workload so a sweep cannot fill the disk.
  userdata_pre_install = <<-EOT
    usermod --uid 1001 --home /home/ec2-user --move-home ec2-user && groupmod --gid 1001 ec2-user || true
    if [ ! -f /swapfile ]; then
      fallocate -l 4G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=4096
      chmod 600 /swapfile
      mkswap /swapfile
      swapon /swapfile
      echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
    sysctl -w vm.swappiness=10
  EOT

  repository_white_list = [var.repository]
  # One label set, because the module expresses exactly one per queue: `runner_matcher_config` in the root
  # module is built as `labelMatchers : [local.runner_labels]`, and `exactMatch` then demands that a job name
  # the pool's complete set. Advertising a second label does not widen what this pool accepts - it narrows it,
  # and a four-label job is refused outright ("labels ... are not accepted", observed on canary run
  # 46424496901). A heavy lane here would be a second module instance with its own queue, webhook and App,
  # which is a decision rather than a variable.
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
