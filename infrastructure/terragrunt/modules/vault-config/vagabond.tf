# -------------------------------------------------------------------------------
# VAGABOND WORKLOAD IDENTITY
#
# Project: Munchbox / Author: Alex Freidah
#
# JWT auth for the identities Vagabond's server signs for its tasks at submit.
# Vault reads the signing keys from the server's JWKS route over its API TLS,
# verified against pki_vagabond's CA, and a task logs in as the default role,
# whose templated policy reads only its own job's prefix in its own namespace.
# -------------------------------------------------------------------------------

# -------------------------------------------------------------------------
# DATA SOURCES
# -------------------------------------------------------------------------

# --- The CA the server's API certificate chains to ---
data "vault_generic_secret" "pki_vagabond_ca" {
  count = var.vagabond_jwt_enabled ? 1 : 0
  path  = "pki_vagabond/cert/ca"
}

# -------------------------------------------------------------------------
# JWT AUTH BACKEND
# -------------------------------------------------------------------------

resource "vault_jwt_auth_backend" "vagabond" {
  count              = var.vagabond_jwt_enabled ? 1 : 0
  path               = "jwt-vagabond"
  type               = "jwt"
  description        = "JWT auth for Vagabond workload identity"
  jwks_url           = var.vagabond_jwks_url
  jwks_ca_pem        = data.vault_generic_secret.pki_vagabond_ca[0].data["certificate"]
  jwt_supported_algs = ["RS256"]
  default_role       = "vagabond-workloads"
}

# --- Every task logs in as this role. The token lives a few minutes: the
#     server renders the task's templates with it and revokes it at once. ---
resource "vault_jwt_auth_backend_role" "vagabond_workloads" {
  count           = var.vagabond_jwt_enabled ? 1 : 0
  backend         = vault_jwt_auth_backend.vagabond[0].path
  role_name       = "vagabond-workloads"
  role_type       = "jwt"
  bound_audiences = ["vault.io"]
  user_claim      = "sub"

  claim_mappings = {
    "vagabond_namespace" = "vagabond_namespace"
    "vagabond_job"       = "vagabond_job"
  }

  token_type     = "service"
  token_ttl      = 300
  token_policies = ["vagabond-workload-self"]
}

# -------------------------------------------------------------------------
# POLICY
# -------------------------------------------------------------------------

# --- A task reads under secret/vagabond-jobs/<namespace>/<job>/, templated on
#     the claims its login mapped, so the namespace is the boundary ---
resource "vault_policy" "vagabond_workload_self" {
  count = var.policies_enabled && var.vagabond_jwt_enabled ? 1 : 0
  name  = "vagabond-workload-self"

  policy = <<-EOT
    path "secret/data/vagabond-jobs/{{identity.entity.aliases.${vault_jwt_auth_backend.vagabond[0].accessor}.metadata.vagabond_namespace}}/{{identity.entity.aliases.${vault_jwt_auth_backend.vagabond[0].accessor}.metadata.vagabond_job}}/*" {
      capabilities = ["read"]
    }
  EOT
}
