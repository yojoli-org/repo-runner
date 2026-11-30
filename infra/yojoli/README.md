# The Yojoli installation

The first real installation of Repo Runner, and the pool the Yojoli repository's checks and deploy
workflows run on. It is the pilot's shape with three differences that matter:

1. **Its own GitHub App, installed on one repository.** The pilot's App is installed for
   `repo-runner-pilot` and its webhook points at the pilot's endpoint; a GitHub App has exactly one
   webhook, so one App is one pool. This stack gets `yojoli-runners`, installed on
   `yojoli-org/yojoli` only.
2. **Its own prefix and state.** `prefix = "yojoli"`, its own state key, its own SSM parameter
   prefix. Nothing is shared with the pilot, so the pilot can be torn down per
   [Yojoli #1841](https://github.com/yojoli-org/yojoli/issues/1841) without touching this.
3. **The container stays.** The module bootstraps a runner through instance metadata tags and the
   instance identity, so IMDS must stay enabled; the job container is what keeps IMDS out of a job's
   reach. Workflows keep their `container:` block. See the comment in `main.tf`.

## The label

`yojoli-aws`, and the name is a boundary rather than a preference. The Yojoli repository already has two runner
profiles: a persistent OCI host that advertises `yojoli` and is retired, and a disposable OCI host that
advertises `yojoli-ephemeral`. Its own test refuses any workflow that names `- yojoli`
(`tools/maintainer-agent/runner-isolation-diagnostic.test.mjs`), because a job naming that label could be
placed on a host that keeps state between runs.

So this pool advertises a label no other runner carries, and a job that names it can only land here. Two
runners advertising one label is the failure this avoids: GitHub matches a job's labels against a runner's as a
subset, so a shared label makes every placement ambiguous at once, in both directions.

## Instance size and the account's plan

`t4g.small` (2 vCPU, 2 GiB) — not `t4g.medium`, which is what the job would want. The sandbox account is
on AWS's **Free plan**, and Fleet's `CreateFleet` refuses every instance type outside the free-tier list with
`InvalidParameterCombination: The specified instance type is not eligible for Free Tier`. The eligible arm64
types in `us-east-2` are `t4g.small`, `t4g.micro`, `t9g.small` and `t9g.micro`; `t4g.small` is the 2 GiB one and
the type the pilot ran, so it is the only choice that both boots and has precedent.

Two consequences, both real:

- A job that installs the locked dependencies may not fit in 2 GiB. The canary does, because it installs
  nothing. Whether the checks leg does is a question to answer with a measurement, not an assumption.
- The ceiling is the account plan, not the module. Upgrading to a paid plan lifts it and `t4g.medium` returns
  with a one-variable change; until then every type listed here has to be free-tier eligible.

### The measurement: 2 GiB is enough, with two host settings

The checks leg did not fit at first. Run `46426728867` finished `npm ci` and then died three and a half minutes
into the suite with no failing assertion and no `::error::` — the OOM killer. Two changes in this root fixed it
without touching the account plan:

- **The agent runs as uid 1001** (`usermod` on `ec2-user`, in `userdata_pre_install`), which is the uid the
  approved job image declares (`USER 1001:1001`). Without it every containerised job failed in its post-step with
  `EACCES` on `/__w/_temp/_runner_file_commands`: the agent's directory and the container's user were different
  accounts. GitHub's hosted runners have this parity by construction; the retired OCI host bought it with a
  docker wrapper pinning `--user`. The uid moves on `ec2-user` rather than a second account because the module's
  install and start paths are built around that name — a second account registers and never comes online.
- **The instance carries 4 GiB of swap**, created in the same pre-install snippet, so the suite pages instead of
  being killed. It costs nothing on an instance that is destroyed when its job ends.

With both, `pull-request-checks` run `46466533204` and `main-quality` run `46483631340` are green on 2 GiB
`t4g.small` instances, with no instances left behind. **`t4g.medium` is not needed for this work**, and neither
is a paid plan.

Two ways to get this wrong, both recorded because both happened: a snippet carrying `set -euo pipefail` aborts
the module's own user-data on the first unset variable it reads (`cloud-final` fails and the agent never starts),
and `usermod --move-home` without an explicit `--home` silently does nothing — put behind a `|| true`, it fails
without a word.

## How events reach this stack

A **repository webhook** on `yojoli-org/yojoli` (id `718774057`, event `workflow_job`, this stack's
`webhook_endpoint`, the secret in `/yojoli/webhook-secret`) — not the App's own webhook.

That is a deviation from the module's documented shape, and it is recorded rather than tidied away. The App's
webhook was configured correctly and delivered until four failed deliveries (the secret and the Lambda's copy
disagreed during setup) left GitHub flagging it: `GET /app` reported `hook: null` while
`GET /app/hook/config` still returned the URL and secret, new events stopped arriving, and an explicit
redelivery of the last event returned `OK`. Rewriting the config through `PATCH /app/hook/config` returned
200 and changed nothing; there is no API that re-enables a flagged hook, and the UI is the only place that
does.

A repository webhook is API-creatable, carries the same signature (the Lambda verifies one secret either way),
and receives `workflow_job` — so it drives the same queue with no App state involved.

Two consequences worth knowing:

- **Do not re-enable the App webhook while this exists.** Both would deliver the same job, and the dispatcher
  would enqueue it twice, launching two instances for one job.
- **The App is still needed**, for a different reason: the scale-up Lambda mints JIT tokens with the App's
  credentials. Only the *event delivery* moved.

## The host image is the module's default

The instance that serves a job runs **Amazon Linux 2023 arm64** — the module's own default AMI, resolved
through `/github-action-runners/yojoli/runners/config/ami_id`. The baked Debian image in the Yojoli repository
(`ami-0ad57b633e19681d3`) is not used by this stack yet; pointing at it is an `ami_id` change when the
containerless path is decided, not before. The kernel a job reports (`6.12…amzn2023.aarch64`) is how you tell
which image actually booted.

## The App this stack needs

Create one GitHub App, install it on `yojoli-org/yojoli` **only**, and give it exactly:

| Permission | Access | Why |
| --- | --- | --- |
| Actions | Read | read queued jobs |
| Administration | Write | register and deregister the runner in the repository |
| Checks | Read | report the runner's own health |
| Metadata | Read | mandatory |

Webhook event: **`workflow_job`**, and nothing else. Webhook URL: the `webhook_endpoint` output of
this stack — which means the stack is applied first and the App's webhook is set afterwards, or the
App is created first with a placeholder and updated after the apply.

`Administration: write` is the permission that matters for scope. Do not add a second repository to
the installation to "save an App": that widens the credential to both repositories, and a second
repository is meant to be a second installation with its own stack.

## Credentials

Store the App's values in SSM under this installation's prefix, and pass only their identifiers:

```
/yojoli/app-id
/yojoli/app-key-base64
/yojoli/webhook-secret
```

They are supplied through `github_app_parameters`, which takes ARNs and names. No value belongs in
Terraform, in this repository, or in a pull request.

## Applying it

```sh
mkdir -p artifacts
gh release download v8.1.1 --repo github-aws-runners/terraform-aws-github-runner \
  --pattern webhook.zip --pattern runners.zip \
  --pattern runner-binaries-syncer.zip --dir artifacts
shasum -a 256 -c artifacts.sha256
terraform init -backend=false -lockfile=readonly
terraform validate
```

For a live plan, initialise against the approved state bucket with a backend configuration supplied
outside the repository:

```sh
AWS_PROFILE=repo-runner-sandbox terraform init -reconfigure -lockfile=readonly \
  -backend-config="bucket=$STATE_BUCKET" \
  -backend-config=key=repo-runner/yojoli/terraform.tfstate \
  -backend-config="region=$AWS_REGION"
```

Then `terraform plan` and, once the plan has been reviewed and the spend approved, `terraform apply`.
An apply creates chargeable infrastructure: the control plane exists even at zero workers, which is
why it is a separate approval from any code change.

## What it deliberately does not do

- **It does not serve a second repository.** A second repository means a second App, a second stack
  and a second prefix.
- **It does not remove the container.** A containerless pool would let a job reach the instance
  profile through IMDS; the baked `images/runner-host` AMI and its drift guard live in the Yojoli
  repository as the fallback for a launcher that hands the JIT token over in user data and disables
  the endpoint.
- **It does not cap spend.** `runners_maximum_count` is a ceiling on concurrency, not a budget. The
  budget is the operator's, recorded before the apply.

## After the apply

1. Set the App's webhook URL to `webhook_endpoint` and confirm a `workflow_job` delivery arrives
   with a 2xx.
2. Dispatch a job that names the label — a smoke run first, then the repository's real checks.
3. Add the required status checks to the `main` ruleset once the checks leg runs green on a pull
   request. That is the step that turns "green" from an observation into an enforcement.
4. Read the placement back: record the run, the label and the timing in the installing repository's
   placement document.
