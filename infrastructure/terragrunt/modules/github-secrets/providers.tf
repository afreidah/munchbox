# -----------------------------------------------------------------------------
# GITHUB-SECRETS MODULE - PROVIDER CONFIG
# -----------------------------------------------------------------------------

provider "github" {
  owner = var.repository_owner
  token = var.github_token
}
