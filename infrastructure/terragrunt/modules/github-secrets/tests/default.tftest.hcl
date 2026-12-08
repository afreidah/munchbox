# -----------------------------------------------------------------------------
# github-secrets module tests (plan-only)
#
# Project: Munchbox / Author: Alex Freidah
#
# Asserts the for_each composition: the secrets map fans out into one
# github_actions_secret per key, secret_name and the Vault field flow through,
# a secret's own mount replaces the default, and an empty map makes nothing.
# -----------------------------------------------------------------------------

mock_provider "github" {}

mock_provider "vault" {
  mock_data "vault_generic_secret" {
    defaults = {
      data = { token = "mock-token-value", certificate = "mock-ca-pem" }
    }
  }
}

variables {
  github_app_id              = "123456"
  github_app_installation_id = "654321"
  github_app_pem             = "mock-pem"
  repository_owner           = "afreidah"
  repository_name            = "vagabond"
  secrets = {
    "token-a" = { vault_path = "service-a", vault_field = "token", secret_name = "SERVICE_A_TOKEN" }
    "token-b" = { vault_path = "service-b", vault_field = "token", secret_name = "SERVICE_B_TOKEN" }
  }
}

# -------------------------------------------------------------------------
# secrets map fans out 1:1 via for_each
# -------------------------------------------------------------------------

run "for_each_fans_out" {
  command = plan

  # --- one secret resource per input map entry ---
  assert {
    condition     = length(github_actions_secret.secrets) == 2
    error_message = "for_each must create one resource per secrets-map entry"
  }

  # --- input map key 'token-a' becomes a resource address key ---
  assert {
    condition     = contains(keys(github_actions_secret.secrets), "token-a")
    error_message = "secret 'token-a' must exist in the for_each map"
  }
}

# -------------------------------------------------------------------------
# secret_name, the repository and the Vault field reach the GitHub secret
# -------------------------------------------------------------------------

run "secret_fields_propagate" {
  command = plan

  # --- token-a maps to SERVICE_A_TOKEN ---
  assert {
    condition     = github_actions_secret.secrets["token-a"].secret_name == "SERVICE_A_TOKEN"
    error_message = "secret name must come from secrets[key].secret_name"
  }

  # --- every secret lands on the configured repository ---
  assert {
    condition     = github_actions_secret.secrets["token-b"].repository == "vagabond"
    error_message = "repository must come from var.repository_name"
  }

  # --- the value is the named field of the Vault secret ---
  assert {
    condition     = github_actions_secret.secrets["token-a"].value == "mock-token-value"
    error_message = "value must be data[vault_field] of the Vault secret"
  }
}

# -------------------------------------------------------------------------
# A secret naming its own mount is read there; the rest from vault_mount
# -------------------------------------------------------------------------

run "secret_mount_overrides_default" {
  command = plan

  variables {
    secrets = {
      "kv"  = { vault_path = "service-a", vault_field = "token", secret_name = "SERVICE_A_TOKEN" }
      "pki" = { vault_mount = "pki_vagabond", vault_path = "cert/ca", vault_field = "certificate", secret_name = "CA_PEM" }
    }
  }

  # --- no mount of its own reads from the module's default ---
  assert {
    condition     = data.vault_generic_secret.secrets["kv"].path == "secret/service-a"
    error_message = "a secret without vault_mount must be read from var.vault_mount"
  }

  # --- its own mount replaces the default ---
  assert {
    condition     = data.vault_generic_secret.secrets["pki"].path == "pki_vagabond/cert/ca"
    error_message = "a secret's vault_mount must replace var.vault_mount"
  }
}

# -------------------------------------------------------------------------
# Empty secrets map: zero resources, no errors
# -------------------------------------------------------------------------

run "empty_secrets_map" {
  command = plan

  variables {
    secrets = {}
  }

  # --- empty input produces zero resources ---
  assert {
    condition     = length(github_actions_secret.secrets) == 0
    error_message = "empty secrets map should produce zero resources"
  }
}
