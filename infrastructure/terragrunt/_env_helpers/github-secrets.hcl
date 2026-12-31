# -----------------------------------------------------------------------------
# GITHUB SECRETS ENV HELPER
# -----------------------------------------------------------------------------
#
# Syncs secrets from Vault to GitHub repository Actions secrets. Path-keyed on
# the leaf dir name: one leaf per repository, named for it, since the module
# manages a single repository's secrets. Which secrets a repository gets is its
# github.secrets list in _catalogs/repositories.hcl. The provider authenticates
# as the token renewer's GitHub App, installed on every repository with secrets
# write; munchbox-env.sh exports its ID and key from Vault.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//github-secrets"
}

locals {
  catalog    = read_terragrunt_config("${get_repo_root()}/infrastructure/terragrunt/_catalogs/repositories.hcl").locals
  repository = basename(get_terragrunt_dir())
}

# --- installation_id: the App's installation on the afreidah account ---
inputs = {
  github_app_id              = get_env("TF_VAR_github_app_id", "")
  github_app_installation_id = "141667948"
  github_app_pem             = get_env("TF_VAR_github_app_pem", "")
  vault_mount                = "secret"
  repository_owner           = "afreidah"
  repository_name            = local.repository

  secrets = {
    for name in local.catalog.repositories[local.repository].github.secrets :
    name => local.catalog.ci_secrets[name]
  }
}
