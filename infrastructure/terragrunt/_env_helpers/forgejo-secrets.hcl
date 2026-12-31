# -----------------------------------------------------------------------------
# FORGEJO SECRETS ENV HELPER
# -----------------------------------------------------------------------------
#
# Syncs secrets from Vault to Forgejo repository action secrets for CI/CD.
#
# Path-keyed on the leaf dir name: one leaf per Forgejo repository, because the
# module manages a single repository's secrets. Which secrets a repository gets
# is its forgejo.secrets list in _catalogs/repositories.hcl.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules/forgejo-secrets"
}

locals {
  catalog = read_terragrunt_config("${get_repo_root()}/infrastructure/terragrunt/_catalogs/repositories.hcl").locals
  leaf    = basename(get_terragrunt_dir())

  # --- The forgejo leaf is named for the service, not the repository it
  #     targets; mapping it here keeps its state key where it is. ---
  repository = lookup({ "forgejo" = "munchbox" }, local.leaf, local.leaf)
}

inputs = {
  # --- forgejo provider auth ---
  forgejo_host      = get_env("FORGEJO_HOST", "http://forgejo.service.consul:30028")
  forgejo_api_token = get_env("FORGEJO_API_TOKEN", "")

  vault_mount      = "secret"
  repository_owner = "alex"
  repository_name  = local.repository

  secrets = {
    for name in local.catalog.repositories[local.repository].forgejo.secrets :
    name => local.catalog.ci_secrets[name]
  }
}
