# -----------------------------------------------------------------------------
# GITHUB-SECRETS MODULE - PROVIDER CONFIG
# -----------------------------------------------------------------------------

provider "github" {
  owner = var.repository_owner

  app_auth {
    id              = var.github_app_id
    installation_id = var.github_app_installation_id
    pem_file        = var.github_app_pem
  }
}
