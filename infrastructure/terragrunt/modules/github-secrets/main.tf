# -----------------------------------------------------------------------------
# GITHUB SECRETS MODULE
# -----------------------------------------------------------------------------
#
# Manages one GitHub repository's Actions secrets. Each value is a field read
# from Vault, KV unless a secret names another mount such as a PKI CA's, so
# Vault stays the source and GitHub holds a copy for the repository's workflows.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# VAULT SECRETS
# -----------------------------------------------------------------------------

data "vault_generic_secret" "secrets" {
  for_each = var.secrets

  path = "${coalesce(each.value.vault_mount, var.vault_mount)}/${each.value.vault_path}"
}

# -----------------------------------------------------------------------------
# GITHUB ACTIONS SECRETS
# -----------------------------------------------------------------------------

resource "github_actions_secret" "secrets" {
  for_each = var.secrets

  repository  = var.repository_name
  secret_name = each.value.secret_name
  value       = data.vault_generic_secret.secrets[each.key].data[each.value.vault_field]
}
