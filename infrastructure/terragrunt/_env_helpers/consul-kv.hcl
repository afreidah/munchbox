# -----------------------------------------------------------------------------
# CONSUL-KV ENV HELPER
# -----------------------------------------------------------------------------
#
# Composition for the generic consul-kv module. Path-keyed on the leaf dir name:
# each consuming leaf gets its own branch that assembles the keys map. The module
# stays generic; which keys and what values is decided here, from the repository
# catalog in _catalogs/repositories.hcl.
#
#   github-token-renewer -> the newline-separated owner/repo list the
#   ghtokenrenewer worker reads at github/token-renewer/repos (REPO_LIST_KEY).
#
#   ci-runner-scaler -> the JSON per-repo provisioning config the runnerscaler
#   worker reads at runners/config. Each repo picks a mode: "app" (poll the
#   GitHub App, mint a registration token per dispatch), "vault" (poll with a
#   PAT from the secret store, dispatch a self-registering job that mints
#   nothing), or "forgejo" (poll a Forgejo instance with a stored API token and
#   mint per dispatch), with an optional ordered label->job profile list.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//consul-kv"
}

locals {
  leaf         = basename(get_terragrunt_dir())
  repositories = read_terragrunt_config("${get_repo_root()}/infrastructure/terragrunt/_catalogs/repositories.hcl").locals.repositories

  # --- ghtokenrenewer: repos it mints GitHub App tokens into ---
  github_token_renewer_repos = [
    for name, repo in local.repositories : "afreidah/${name}" if try(repo.token_renewal, false)
  ]

  # --- GitHub repos, polled and minted through the shared GitHub App ---
  github_runner_config = {
    for name, repo in local.repositories :
    "afreidah/${name}" => merge({ mode = "app" }, repo.github.runner)
    if can(repo.github.runner)
  }

  # --- Forgejo mirrors, kept in sync from GitHub by gitgogit. The instance is
  #     addressed internally: the public host sits behind oauth2-proxy, which
  #     the scaler cannot authenticate through. ---
  forgejo_runner_config = {
    for name, repo in local.repositories :
    "alex/${name}" => merge(
      {
        mode       = "forgejo"
        forgejoUrl = "http://forgejo.service.consul:30028"
        vaultPath  = "forgejo/scaler"
      },
      repo.forgejo.runner,
    )
    if can(repo.forgejo.runner)
  }

  # --- ev-the-dev/moat is not ours, so the App can't be installed on it: it is
  #     polled with a low-priv PAT and self-registers with the owner's admin
  #     PAT. Profiles are evaluated top-down, first matching label wins; vm is
  #     first so a job carrying it and another label lands on the KVM pool,
  #     which is two hosts and so capped at one. ---
  external_runner_config = {
    "ev-the-dev/moat" = {
      mode              = "vault"
      vaultPath         = "github/moat-poll"
      registerVaultPath = "github/moat-runner"
      profiles = [
        { label = "vm", job = "github-runner-moat-vm", maxConcurrent = 1 },
        { label = "go", job = "go-ci-runner", maxConcurrent = 3 },
        { label = "moat", job = "github-runner-moat", maxConcurrent = 2 },
      ]
    }
  }

  runner_scaler_config = merge(
    local.github_runner_config,
    local.forgejo_runner_config,
    local.external_runner_config,
  )

  keys = (
    local.leaf == "github-token-renewer" ? {
      "github/token-renewer/repos" = join("\n", local.github_token_renewer_repos)
      } : local.leaf == "ci-runner-scaler" ? {
      "runners/config" = jsonencode(local.runner_scaler_config)
    } : {}
  )
}

inputs = {
  keys = local.keys
}
