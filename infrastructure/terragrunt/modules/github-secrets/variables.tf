# -----------------------------------------------------------------------------
# GITHUB SECRETS MODULE - VARIABLES
# -----------------------------------------------------------------------------

variable "github_token" {
  description = "GitHub token with admin on the repository; sourced from GITHUB_TOKEN via env_helper."
  type        = string
  sensitive   = true
}

variable "vault_mount" {
  description = "Vault mount a secret is read from when it names none of its own"
  type        = string
  default     = "secret"
}

variable "repository_owner" {
  description = "Owner of the GitHub repository"
  type        = string
}

variable "repository_name" {
  description = "Name of the GitHub repository"
  type        = string
}

variable "secrets" {
  description = "Map of secrets to sync from Vault to GitHub"
  type = map(object({
    vault_mount = optional(string) # Mount to read from instead of vault_mount (e.g., "pki_vagabond")
    vault_path  = string           # Path under the mount (e.g., "vagabond/tokens")
    vault_field = string           # Field name in the Vault secret (e.g., "ci")
    secret_name = string           # Name of the secret in GitHub (e.g., "VAGABOND_TOKEN")
  }))
  default = {}
}
