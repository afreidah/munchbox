# -----------------------------------------------------------------------------
# FORGEJO SECRETS MODULE - VARIABLES
# -----------------------------------------------------------------------------
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# FORGEJO PROVIDER AUTH
# -----------------------------------------------------------------------------

variable "forgejo_host" {
  description = "Forgejo URL the provider talks to; sourced from FORGEJO_HOST via env_helper."
  type        = string
}

variable "forgejo_api_token" {
  description = "Forgejo API token; sourced from FORGEJO_API_TOKEN via env_helper."
  type        = string
  sensitive   = true
}

variable "vault_mount" {
  description = "Vault mount a secret is read from when it names none of its own"
  type        = string
  default     = "secret"
}

variable "repository_owner" {
  description = "Owner of the Forgejo repository (user or organization)"
  type        = string
}

variable "repository_name" {
  description = "Name of the Forgejo repository"
  type        = string
}

variable "secrets" {
  description = "Map of secrets to sync from Vault to Forgejo"
  type = map(object({
    vault_mount = optional(string) # Mount to read from instead of vault_mount (e.g., "pki_vagabond")
    vault_path  = string           # Path under the mount (e.g., "aptly")
    vault_field = string           # Field name in Vault secret (e.g., "password")
    secret_name = string           # Name of the secret in Forgejo (e.g., "APTLY_PASS")
  }))
  default = {}
}
