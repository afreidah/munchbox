# -----------------------------------------------------------------------------
# FORGEJO SECRETS MODULE
# -----------------------------------------------------------------------------
#
# Manages Forgejo repository action secrets via the Forgejo API. Secrets are
# sourced from Vault, KV unless a secret names another mount, and synced to
# Forgejo for use in CI/CD pipelines.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# REPOSITORY DATA SOURCE
# -----------------------------------------------------------------------------
# Look up the repository to get its numeric ID for secret management.

data "forgejo_repository" "repo" {
  owner = var.repository_owner
  name  = var.repository_name
}

# -----------------------------------------------------------------------------
# VAULT SECRETS
# -----------------------------------------------------------------------------
# Read secrets from Vault to sync to Forgejo: KV, or a mount such as a PKI CA's
# a secret names.

data "vault_generic_secret" "secrets" {
  for_each = var.secrets

  path = "${coalesce(each.value.vault_mount, var.vault_mount)}/${each.value.vault_path}"
}

# -----------------------------------------------------------------------------
# FORGEJO ACTION SECRETS
# -----------------------------------------------------------------------------
# Create action secrets in the repository for CI/CD pipelines.

resource "forgejo_repository_action_secret" "secrets" {
  for_each = var.secrets

  repository_id = data.forgejo_repository.repo.id
  name          = each.value.secret_name
  data          = data.vault_generic_secret.secrets[each.key].data[each.value.vault_field]
}
