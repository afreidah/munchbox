# -----------------------------------------------------------------------------
# REPOSITORY CATALOG
# -----------------------------------------------------------------------------
#
# Every repository the cluster runs CI for, and the CI secrets they draw on.
# Read by the consul-kv (token renewer list, runner scaler config),
# github-secrets and forgejo-secrets env_helpers, so a repository is one entry
# here plus a leaf for each forge that holds its secrets.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

locals {

  # ---------------------------------------------------------------------------
  # CI SECRETS  (name -> where it is in Vault and what a workflow calls it)
  # ---------------------------------------------------------------------------

  ci_secrets = {
    # --- aptly-admin, not aptly: it holds the API password the aptly nginx
    #     validates against. secret/aptly belongs to the s3 gateway. ---
    "aptly-pass" = {
      vault_path  = "aptly-admin"
      vault_field = "password"
      secret_name = "APTLY_PASS"
    }

    # --- list, read and write on the artifacts bucket only ---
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

    # --- writes deploy/versions/ and nothing else ---
    "release-consul-token" = {
      vault_path  = "consul/release-publisher-token"
      vault_field = "token"
      secret_name = "CONSUL_HTTP_TOKEN"
    }

    # --- the runner scaler's token: it already carries write:repository, which
    #     starting munchbox's deploy-version workflow needs ---
    "release-dispatch-token" = {
      vault_path  = "forgejo/scaler"
      vault_field = "token"
      secret_name = "RELEASE_DISPATCH_TOKEN"
    }

    # --- the ci token writes Vagabond's default namespace only; the CA is what
    #     verifies its API, and Vault serves it to anyone ---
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

    # --- munchbox's post-merge deploy: submit Nomad jobs, write the deployed
    #     commit and Terraform state to Consul, and read Vault. Any workflow on
    #     the repo can read these, so each is the least that works. ---
    "nomad-token" = {
      vault_path  = "forgejo-ci-runner-nomad"
      vault_field = "nomad_token"
      secret_name = "NOMAD_TOKEN"
    }
    "consul-token" = {
      vault_path  = "consul/forgejo-ci-runner-token"
      vault_field = "token"
      secret_name = "CONSUL_HTTP_TOKEN"
    }
    "vault-token" = {
      vault_path  = "ci-runner"
      vault_field = "token"
      secret_name = "VAULT_TOKEN"
    }
    "vault-addr" = {
      vault_path  = "ci-runner"
      vault_field = "addr"
      secret_name = "VAULT_ADDR"
    }
  }

  # ---------------------------------------------------------------------------
  # SHARED SHAPES
  # ---------------------------------------------------------------------------

  vagabond_dispatch = ["vagabond-token", "vagabond-ca"]

  app_release = [
    "aptly-pass",
    "artifacts-access-key",
    "artifacts-secret-key",
    "release-consul-token",
    "release-dispatch-token",
  ]

  # --- free-provider runners at 4 and 8 GB; the rest on github-runner ---
  free_provider_runner = {
    backend       = "vagabond"
    maxConcurrent = 1
    profiles = [
      { label = "vagabond", job = "runner", maxConcurrent = 5 },
      { label = "vagabond-large", job = "runner-large", maxConcurrent = 2 },
    ]
  }

  # --- a Forgejo mirror whose workflows only build its image. One build at a
  #     time per repo: forgejo-build-runner asks for 4 CPU and 4 GB, and several
  #     of these can merge at once. ---
  app_forgejo = {
    secrets = local.app_release
    runner = {
      profiles      = [{ label = "build", job = "forgejo-build-runner", maxConcurrent = 1 }]
      maxConcurrent = 1
    }
  }

  # ---------------------------------------------------------------------------
  # REPOSITORIES
  #
  #   token_renewal   ghtokenrenewer mints GitHub App tokens into it
  #   github.runner   runner scaler config on GitHub. backend picks where its
  #                   runners run: Nomad when unset, or "vagabond"
  #   github.secrets  ci_secrets synced to GitHub Actions
  #   forgejo.runner  runner scaler config on its Forgejo mirror
  #   forgejo.secrets ci_secrets synced to Forgejo Actions
  # ---------------------------------------------------------------------------

  repositories = {
    "munchbox" = {
      token_renewal = true
      github        = { runner = { backend = "vagabond", maxConcurrent = 3 } }
      forgejo = {
        secrets = concat(
          ["aptly-pass", "nomad-token", "consul-token", "vault-token", "vault-addr"],
          local.vagabond_dispatch,
        )

        # --- every runs-on label its workflows use needs a profile, or the
        #     label falls back to the GitHub-shaped default job. `ops` is the
        #     post-merge deploy; `cinc` selects an image, not another job. ---
        runner = {
          profiles = [
            { label = "build", job = "forgejo-build-runner", maxConcurrent = 1 },
            { label = "ops", job = "forgejo-ci-runner", maxConcurrent = 1 },
            { label = "cinc", job = "forgejo-ci-runner", maxConcurrent = 1 },
            { label = "self-hosted", job = "forgejo-ci-runner", maxConcurrent = 2 },
            { label = "ubuntu-latest", job = "forgejo-ci-runner", maxConcurrent = 2 },
          ]
          maxConcurrent = 2
        }
      }
    }

    "s3-orchestrator" = {
      token_renewal = true
      github = {
        runner = local.free_provider_runner
        secrets = concat(local.vagabond_dispatch, [
          "artifacts-access-key", "artifacts-secret-key", "release-consul-token", "aptly-pass",
        ])
      }
    }

    "vagabond" = {
      token_renewal = true
      github = {
        runner = local.free_provider_runner
        secrets = concat(local.vagabond_dispatch, [
          "artifacts-access-key", "artifacts-secret-key", "release-consul-token", "release-dispatch-token",
        ])
      }
    }

    "personal-site" = {
      github = {
        runner  = { backend = "vagabond", maxConcurrent = 1 }
        secrets = concat(local.vagabond_dispatch, ["release-consul-token"])
      }
    }

    "nomad-temporal-jobs" = {
      token_renewal = true
      github        = { runner = { maxConcurrent = 3 } }
      forgejo       = local.app_forgejo
    }

    "g3" = {
      token_renewal = true
      github        = { runner = { maxConcurrent = 1 } }
      forgejo       = local.app_forgejo
    }

    "cloudflare-log-collector" = {
      token_renewal = true
      github        = { runner = { maxConcurrent = 1 } }
      forgejo       = local.app_forgejo
    }

    "oracle-watchdog" = {
      token_renewal = true
      github        = { runner = { maxConcurrent = 1 } }
      forgejo       = local.app_forgejo
    }

    "flight-fetcher" = {
      token_renewal = true
      forgejo       = local.app_forgejo
    }
  }
}
