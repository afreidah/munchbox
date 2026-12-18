# -----------------------------------------------------------------------------
# GITHUB SECRETS LEAF -- personal-site
# -----------------------------------------------------------------------------

include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "github_secrets" {
  path   = "${get_repo_root()}/infrastructure/terragrunt/_env_helpers/github-secrets.hcl"
  expose = true
}
