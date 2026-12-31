# -----------------------------------------------------------------------------
# VAULT SECRETS ENV HELPER
# -----------------------------------------------------------------------------
#
# Single home for writing generated secrets to Vault. The passwords and
# access-keys generators key their vault_data by Vault path, so every entry they
# produce is written as is: adding one is an edit to that generator's helper.
# The other generators key theirs by username, token or consumer, and
# renamed_secrets maps each of those to the path it is written at.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//vault-kv-secrets"
}

dependency "cloudflare_tokens" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/cloudflare-tokens"

  mock_outputs = {
    vault_data = {
      wandns       = { api_token = "mock-wandns-token" }
      logcollector = { api_token = "mock-logcollector-token" }
      dnsedge      = { api_token = "mock-dnsedge-token" }
    }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

dependency "aptly_secrets" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/aptly"

  mock_outputs = {
    vault_data = { admin = { password = "mock-aptly-password", htpasswd = "admin:mock-bcrypt-hash" } }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

dependency "gossip_keys" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/gossip-keys"

  mock_outputs = {
    vault_data = { nomad = { key = "bW9jay1nb3NzaXAta2V5LTMyLWJ5dGVzLXBhZGRpbmc=" } }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

dependency "passwords" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/passwords"

  mock_outputs                            = { vault_data = local.password_mocks }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]

  # --- vault_data is in state, so a new entry is a missing nested key, not a
  #     missing output: deep-merge so it resolves to the mock until applied. ---
  mock_outputs_merge_strategy_with_state = "deep_map_only"
}

dependency "cinc_server_keys" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/cinc-server-keys"

  mock_outputs = {
    vault_data = {
      "forgejo-ci" = {
        password    = "mock-cinc-ci-password"
        private_key = "-----BEGIN RSA PRIVATE KEY-----\nmock\n-----END RSA PRIVATE KEY-----\n"
        public_key  = "-----BEGIN PUBLIC KEY-----\nmock\n-----END PUBLIC KEY-----\n"
      }
    }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

dependency "access_keys" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/access-keys"

  mock_outputs                            = { vault_data = local.access_key_mocks }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]

  # --- as for passwords: a new entry resolves to its mock until applied ---
  mock_outputs_merge_strategy_with_state = "deep_map_only"
}

dependency "code_engine" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/ibm/code-engine"

  mock_outputs = {
    vault_data = {
      vagabond = {
        api_key    = "mock-code-engine-api-key"
        project_id = "00000000-0000-0000-0000-000000000000"
        region     = "us-south"
        endpoint   = "https://api.us-south.codeengine.cloud.ibm.com/v2"
      }
    }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

dependency "cloud_run_jobs" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/gcp/cloud-run-jobs"

  mock_outputs = {
    vault_data = {
      vagabond = {
        credentials_json      = "{\"type\":\"service_account\"}"
        project               = "mock-project"
        region                = "us-central1"
        dispatcher_email      = "vagabond-dispatch@mock-project.iam.gserviceaccount.com"
        runtime_account_email = "vagabond-run@mock-project.iam.gserviceaccount.com"
      }
    }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

dependency "functions_oci_vagabond" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/oci/functions/vagabond"

  mock_outputs = {
    vault_data = {
      vagabond = {
        private_key       = "-----BEGIN RSA PRIVATE KEY-----\nmock\n-----END RSA PRIVATE KEY-----\n"
        tenancy           = "ocid1.tenancy.oc1..mock"
        user              = "ocid1.user.oc1..mock"
        fingerprint       = "00:00:00:00:00:00:00:00:00:00:00:00:00:00:00:00"
        region            = "us-phoenix-1"
        compartment_id    = "ocid1.compartment.oc1..mock"
        application_id    = "ocid1.fnapp.oc1.phx.mock"
        function_livetest = "ocid1.fnfunc.oc1.phx.mock"
      }
    }
  }
  mock_outputs_allowed_terraform_commands = ["init", "plan", "validate"]
}

locals {
  root        = read_terragrunt_config(find_in_parent_folders("root.hcl"))
  helpers_dir = "${get_repo_root()}/infrastructure/terragrunt/_env_helpers"

  # --- one mock per requested secret, from the generators' own request maps ---
  password_mocks = {
    for path, fields in read_terragrunt_config("${local.helpers_dir}/passwords.hcl").locals.password_requests :
    path => { for field, _ in fields : field => "mock-${field}" }
  }
  access_key_mocks = {
    for path, _ in read_terragrunt_config("${local.helpers_dir}/access-keys.hcl").locals.access_key_requests :
    path => { access_key = "MOCKACCESSKEY", secret_key = "mock-secret-key" }
  }

  # --- Vault path -> the generator that made it and its key in that
  #     generator's vault_data ---
  renamed_secrets = {
    "aptly-admin"             = { source = "aptly_secrets", key = "admin" }
    "cloudflare-wandns"       = { source = "cloudflare_tokens", key = "wandns" }
    "cloudflare-logcollector" = { source = "cloudflare_tokens", key = "logcollector" }
    "cloudflare-dnsedge"      = { source = "cloudflare_tokens", key = "dnsedge" }
    "nomad/gossip-key"        = { source = "gossip_keys", key = "nomad" }

    # --- the cinc_server cookbook reads password + public_key to create the
    #     user; Forgejo CI reads private_key to authenticate as it. ---
    "cinc-server/ci/forgejo" = { source = "cinc_server_keys", key = "forgejo-ci" }

    # --- each carries the coordinates its credential is useless without, so
    #     vagabond's provider blocks name one path apiece ---
    "vagabond/code-engine"   = { source = "code_engine", key = "vagabond" }
    "vagabond/cloud-run"     = { source = "cloud_run_jobs", key = "vagabond" }
    "vagabond/oci-functions" = { source = "functions_oci_vagabond", key = "vagabond" }
  }

  # --- non-secret fields merged into a generated secret ---
  static_fields = {
    "cloudflare-wandns" = { zone_id = local.root.locals.cloudflare_zones.munchbox }

    # --- data/postgres/vagabond creates the role from this secret ---
    "vagabond/postgres" = { db_username = "vagabond" }
  }
}

# --- dependency outputs can only be referenced from inputs, not locals ---
inputs = {
  secrets = {
    for path, data in merge(
      dependency.passwords.outputs.vault_data,
      dependency.access_keys.outputs.vault_data,
      {
        for path, s in local.renamed_secrets : path => {
          aptly_secrets          = dependency.aptly_secrets.outputs.vault_data
          cloudflare_tokens      = dependency.cloudflare_tokens.outputs.vault_data
          gossip_keys            = dependency.gossip_keys.outputs.vault_data
          cinc_server_keys       = dependency.cinc_server_keys.outputs.vault_data
          code_engine            = dependency.code_engine.outputs.vault_data
          cloud_run_jobs         = dependency.cloud_run_jobs.outputs.vault_data
          functions_oci_vagabond = dependency.functions_oci_vagabond.outputs.vault_data
        }[s.source][s.key]
      },
    ) :
    path => { data = merge(data, try(local.static_fields[path], {})) }
  }
}
