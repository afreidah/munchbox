# -----------------------------------------------------------------------------
# GITHUB SECRETS MODULE - VARIABLES
# -----------------------------------------------------------------------------

variable "github_app_id" {
  description = "ID of the GitHub App the provider authenticates as; sourced from TF_VAR_github_app_id via env_helper."
  type        = string
}

variable "github_app_installation_id" {
  description = "ID of the App's installation on the repository owner's account, which must grant secrets write"
  type        = string
}

variable "github_app_pem" {
  description = "The App's private key, PEM contents; sourced from TF_VAR_github_app_pem via env_helper."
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
