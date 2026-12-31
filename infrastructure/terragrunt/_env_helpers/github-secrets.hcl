# -----------------------------------------------------------------------------
# GITHUB SECRETS ENV HELPER
# -----------------------------------------------------------------------------
#
# Syncs secrets from Vault to GitHub repository Actions secrets. Path-keyed on
# the leaf dir name: one leaf per repository, named for it, since the module
# manages a single repository's secrets. The provider authenticates as the
# token renewer's GitHub App, installed on every repository with secrets write;
# munchbox-env.sh exports its ID and key from Vault.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//github-secrets"
}

locals {
  repository = basename(get_terragrunt_dir())

  # --- vagabond's release: dispatch, dashboard, version, deploy ---
  repository_secrets = {
    vagabond = {
      "vagabond-token" = {
        vault_path  = "vagabond/tokens"
        vault_field = "ci"
        secret_name = "VAGABOND_TOKEN"
      }
      "vagabond-ca" = {
        vault_mount = "pki_vagabond"
        vault_path  = "cert/ca"
        vault_field = "certificate"
        secret_name = "VAGABOND_CA_PEM"
      }
      "artifacts-access-key" = {
        vault_path  = "s3-identity/artifacts_s3o_writer"
        vault_field = "access_key"
        secret_name = "AWS_ACCESS_KEY_ID"
      }
      "artifacts-secret-key" = {
        vault_path  = "s3-identity/artifacts_s3o_writer"
        vault_field = "secret_key"
        secret_name = "AWS_SECRET_ACCESS_KEY"
      }
      "release-consul-token" = {
        vault_path  = "consul/release-publisher-token"
        vault_field = "token"
        secret_name = "CONSUL_HTTP_TOKEN"
      }
      "release-dispatch-token" = {
        vault_path  = "forgejo/scaler"
        vault_field = "token"
        secret_name = "RELEASE_DISPATCH_TOKEN"
      }
    }

    # --- s3-orchestrator's deploy: dispatch, artifacts, version, deploy, apt ---
    "s3-orchestrator" = {
      "vagabond-token" = {
        vault_path  = "vagabond/tokens"
        vault_field = "ci"
        secret_name = "VAGABOND_TOKEN"
      }
      "vagabond-ca" = {
        vault_mount = "pki_vagabond"
        vault_path  = "cert/ca"
        vault_field = "certificate"
        secret_name = "VAGABOND_CA_PEM"
      }
      "artifacts-access-key" = {
        vault_path  = "s3-identity/artifacts_s3o_writer"
        vault_field = "access_key"
        secret_name = "AWS_ACCESS_KEY_ID"
      }
      "artifacts-secret-key" = {
        vault_path  = "s3-identity/artifacts_s3o_writer"
        vault_field = "secret_key"
        secret_name = "AWS_SECRET_ACCESS_KEY"
      }
      "release-consul-token" = {
        vault_path  = "consul/release-publisher-token"
        vault_field = "token"
        secret_name = "CONSUL_HTTP_TOKEN"
      }
      "aptly-pass" = {
        vault_path  = "aptly-admin"
        vault_field = "password"
        secret_name = "APTLY_PASS"
      }
    }

    # --- personal-site's release: dispatch, version, deploy ---
    "personal-site" = {
      "vagabond-token" = {
        vault_path  = "vagabond/tokens"
        vault_field = "ci"
        secret_name = "VAGABOND_TOKEN"
      }
      "vagabond-ca" = {
        vault_mount = "pki_vagabond"
        vault_path  = "cert/ca"
        vault_field = "certificate"
        secret_name = "VAGABOND_CA_PEM"
      }
      "release-consul-token" = {
        vault_path  = "consul/release-publisher-token"
        vault_field = "token"
        secret_name = "CONSUL_HTTP_TOKEN"
      }
    }
  }
}

# --- installation_id: the App's installation on the afreidah account ---
inputs = {
  github_app_id              = get_env("TF_VAR_github_app_id", "")
  github_app_installation_id = "141667948"
  github_app_pem             = get_env("TF_VAR_github_app_pem", "")
  vault_mount                = "secret"
  repository_owner           = "afreidah"
  repository_name            = local.repository
  secrets                    = local.repository_secrets[local.repository]
}
