# -----------------------------------------------------------------------------
# NOMAD-ACLS ENV HELPER
# -----------------------------------------------------------------------------
#
# Provisions Nomad ACL policies + tokens and stashes generated tokens in
# Vault KV. Operator policies (admin/read-only/developer) don't get tokens
# minted -- they're for human SSO via the UI.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//nomad-acls"
}

locals {
  # --- One entry per identity. rules_hcl makes a policy named for the key;
  #     token mints a token and writes it to Vault, defaulting to that policy,
  #     to secret/<key> and to the nomad_token field. An entry can carry either
  #     alone: operator policies have no token, and github-runner borrows
  #     ci-runner's policy. ---
  acl_entries = {
    "admin" = {
      description = "Full cluster administration access"
      rules_hcl   = <<-EOT
        namespace "*" {
          policy       = "write"
          capabilities = ["alloc-exec", "alloc-node-exec", "alloc-lifecycle"]
        }
        node { policy = "write" }
        agent { policy = "write" }
        operator { policy = "write" }
        plugin { policy = "read" }
        host_volume "*" { policy = "write" }
      EOT
    }

    "read-only" = {
      description = "Read-only cluster monitoring access"
      rules_hcl   = <<-EOT
        namespace "*" { policy = "read" }
        node { policy = "read" }
        agent { policy = "read" }
      EOT
    }

    "developer" = {
      description = "Job management in default namespace"
      rules_hcl   = <<-EOT
        namespace "default" {
          policy       = "write"
          capabilities = ["alloc-exec", "alloc-lifecycle"]
        }
        node { policy = "read" }
        agent { policy = "read" }
        host_volume "*" { policy = "read" }
      EOT
    }

    "backup-worker" = {
      description = "Temporal backup worker - snapshot and read access"
      rules_hcl   = <<-EOT
        namespace "*" { policy = "read" }
        node { policy = "read" }
        agent { policy = "write" }
        operator { policy = "write" }
      EOT
      token       = { type = "management", policies = [] }
    }

    "prometheus" = {
      description = "Prometheus metrics scraping access"
      rules_hcl   = <<-EOT
        namespace "*" { policy = "read" }
        node { policy = "read" }
        agent { policy = "read" }
      EOT
      token       = { vault_path = "prometheus-nomad" }
    }

    "nomad-ui" = {
      token = { type = "management", policies = [], field = "token" }
    }

    # --- restart-only: `nomad job restart` needs read-job + alloc-lifecycle, nothing else ---
    "auto-restart-webhook" = {
      description = "AlertManager webhook receiver - restart jobs only"
      rules_hcl   = <<-EOT
        namespace "*" {
          policy       = "read"
          capabilities = ["alloc-lifecycle"]
        }
      EOT
      token       = { vault_path = "nomad/auto-restart-webhook", field = "token" }
    }

    # --- runner autoscaler: dispatch ci-runner + deregister (reap) it ---
    "ci-runner-scaler" = {
      description = "Temporal runner autoscaler - dispatch + reap ephemeral CI runners"
      rules_hcl   = <<-EOT
        namespace "default" {
          policy       = "read"
          capabilities = ["dispatch-job", "submit-job"]
        }
      EOT
      token       = {}
    }

    # --- ci-runner: server-side `nomad job validate`/`plan` from CI. submit-job
    #     is the capability the validate/plan endpoints require; read lists jobs.
    #     ci-runner-nomad, not ci-runner: secret/ci-runner is the image-signing
    #     Vault token (service_tokens in vault-config). ---
    "ci-runner" = {
      description = "CI runner - validate/plan Nomad jobs against the live server"
      rules_hcl   = <<-EOT
        namespace "default" {
          policy       = "read"
          capabilities = ["submit-job"]
        }
      EOT
      token       = { vault_path = "ci-runner-nomad" }
    }

    # --- Vagabond's github-runner: ci-runner's rights, at the prefix Vagabond
    #     lets it read ---
    "github-runner" = {
      token = { policies = ["ci-runner"], vault_path = "vagabond-jobs/default/github-runner/nomad" }
    }

    # --- forgejo-ci-runner: the post-merge deploy runs `nomad job run` against
    #     the live server, which is submit-job. Any workflow on the repo can
    #     read this token, so the point is what it cannot do: no ACL writes, no
    #     node drains, no other namespace. ---
    "forgejo-ci-runner" = {
      description = "Forgejo CI runner - deploy Nomad jobs on merge to main"
      rules_hcl   = <<-EOT
        namespace "default" {
          policy       = "read"
          capabilities = ["submit-job", "dispatch-job"]
        }
      EOT
      token       = { vault_path = "forgejo-ci-runner-nomad" }
    }
  }

  # --- fan acl_entries out into the three module-shape maps ---
  policies = {
    for k, v in local.acl_entries :
    k => { description = v.description, rules_hcl = v.rules_hcl }
    if can(v.rules_hcl)
  }

  tokens = {
    for k, v in local.acl_entries :
    k => {
      type     = try(v.token.type, "client")
      policies = try(v.token.policies, [k])
    }
    if can(v.token)
  }

  vault_secrets = {
    for k, v in local.acl_entries :
    k => {
      vault_path       = try(v.token.vault_path, k)
      token_key        = k
      token_field_name = try(v.token.field, "nomad_token")
    }
    if can(v.token)
  }
}

inputs = {
  nomad_bootstrap_token = get_env("NOMAD_TOKEN", "")
  vault_mount           = "secret"
  policies              = local.policies
  tokens                = local.tokens
  vault_secrets         = local.vault_secrets
}
