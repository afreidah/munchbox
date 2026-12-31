# -----------------------------------------------------------------------------
# CONSUL-KV ENV HELPER
# -----------------------------------------------------------------------------
#
# Composition for the generic consul-kv module. Path-keyed on the leaf dir name:
# each consuming leaf gets its own branch that assembles the keys map. The module
# stays generic; everything implementation-specific (which keys, what values)
# lives here.
#
#   github-token-renewer -> the newline-separated owner/repo list the
#   ghtokenrenewer worker reads at github/token-renewer/repos (REPO_LIST_KEY).
#
#   ci-runner-scaler -> the JSON per-repo provisioning config the runnerscaler
#   worker reads at runners/config. Each repo picks a mode: "app" (poll the
#   GitHub App, mint a registration token per dispatch), "vault" (poll with a
#   PAT from the secret store, dispatch a self-registering job that mints
#   nothing), or "forgejo" (poll a Forgejo instance with a stored API token and
#   mint per dispatch), with an optional ordered label->job profile list.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//consul-kv"
}

locals {
  leaf = basename(get_terragrunt_dir())

  # --- ghtokenrenewer: repos it mints GitHub App tokens into ---
  github_token_renewer_repos = [
    "afreidah/munchbox",
    "afreidah/s3-orchestrator",
    "afreidah/nomad-temporal-jobs",
    "afreidah/g3",
    "afreidah/cloudflare-log-collector",
    "afreidah/oracle-watchdog",
    "afreidah/flight-fetcher",
    "afreidah/vagabond",
  ]

  # --- ci-runner-scaler: per-repo provisioning config. app-mode repos are polled
  #     and minted through the shared GitHub App; ev-the-dev/moat is not ours, so
  #     the App can't be installed on it -- it is vault-mode, polled and
  #     self-registered from the PAT already stored at secret/github/moat-runner
  #     (the same one the static moat runners use). Its profiles map the
  #     distinguishing runs-on label to the parameterized runner job, evaluated
  #     top-down (first matching label wins): `vm` -> KVM pool, `go` -> the lean
  #     shared go-ci-runner (moat's Go CI once ci.yml carries a `go` label), and
  #     `moat` -> the heavy Cinc pool (chef.yml et al). `vm` is first so a job
  #     carrying both `vm` and another label still lands on the KVM pool.
  #     `backend` picks where runners run, on a repo or a profile: Nomad when
  #     unset, or "vagabond" for Vagabond's github-runner on the homelab pool.
  #     Object literal (not tomap) so the app/vault entries keep their own
  #     shapes through jsonencode. ---
  runner_scaler_config = merge({
    "afreidah/munchbox"                 = { mode = "app", backend = "vagabond", maxConcurrent = 3 }
    "afreidah/nomad-temporal-jobs"      = { mode = "app", maxConcurrent = 3 }
    "afreidah/g3"                       = { mode = "app", maxConcurrent = 1 }
    "afreidah/cloudflare-log-collector" = { mode = "app", maxConcurrent = 1 }
    "afreidah/oracle-watchdog"          = { mode = "app", maxConcurrent = 1 }
    "afreidah/personal-site"            = { mode = "app", backend = "vagabond", maxConcurrent = 1 }
    # --- free-provider runners at 4 and 8 GB; the rest on github-runner ---
    "afreidah/vagabond" = {
      mode          = "app"
      backend       = "vagabond"
      maxConcurrent = 1
      profiles = [
        { label = "vagabond", job = "runner", maxConcurrent = 5 },
        { label = "vagabond-large", job = "runner-large", maxConcurrent = 2 },
      ]
    }
    "afreidah/s3-orchestrator" = {
      mode          = "app"
      backend       = "vagabond"
      maxConcurrent = 1
      profiles = [
        { label = "vagabond", job = "runner", maxConcurrent = 5 },
        { label = "vagabond-large", job = "runner-large", maxConcurrent = 2 },
      ]
    }
    # poll/register split: we're only write on moat, so poll with a low-priv PAT
    # and register with the owner's admin PAT.
    "ev-the-dev/moat" = {
      mode              = "vault"
      vaultPath         = "github/moat-poll"
      registerVaultPath = "github/moat-runner"
      # maxConcurrent caps each pool; vm is pinned to the two KVM hosts, so keep it low.
      profiles = [
        { label = "vm", job = "github-runner-moat-vm", maxConcurrent = 1 },
        { label = "go", job = "go-ci-runner", maxConcurrent = 3 },
        { label = "moat", job = "github-runner-moat", maxConcurrent = 2 },
      ]
    }
    # The Forgejo mirror of munchbox, kept in sync from GitHub by gitgogit. The
    # profiles name every runs-on label its workflows use: `ops` for the
    # post-merge deploy in .forgejo/workflows, and the two the mirrored
    # .github/workflows carry, kept so a workflow using them still lands on the
    # right job. All three name the same job, because one forgejo-ci-runner
    # registers the whole label set; a label with no profile falls back to the
    # GitHub-shaped default job, which is why every label needs an entry. The
    # instance is addressed internally: the public host sits behind
    # oauth2-proxy, which the scaler cannot authenticate through.
    "alex/munchbox" = {
      mode       = "forgejo"
      forgejoUrl = "http://forgejo.service.consul:30028"
      vaultPath  = "forgejo/scaler"
      profiles = [
        { label = "build", job = "forgejo-build-runner", maxConcurrent = 1 },
        { label = "ops", job = "forgejo-ci-runner", maxConcurrent = 1 },
        # cinc-runner carries cinc-workstation, which nothing else needs; the
        # job is the same, only the image the label selects differs.
        { label = "cinc", job = "forgejo-ci-runner", maxConcurrent = 1 },
        { label = "self-hosted", job = "forgejo-ci-runner", maxConcurrent = 2 },
        { label = "ubuntu-latest", job = "forgejo-ci-runner", maxConcurrent = 2 },
      ]
      maxConcurrent = 2
    }
  }, local.forgejo_image_config)

  # --- The rest of the Forgejo mirrors. Each carries a .forgejo/workflows image
  #     build and nothing else, so one `build` profile covers it, unlike
  #     alex/munchbox above which also deploys Nomad jobs. One build at a time
  #     per repo: forgejo-build-runner asks for 4 CPU and 4 GB, and several of
  #     these can merge at once. ---
  forgejo_image_repos = [
    "s3-orchestrator",
    "oracle-watchdog",
    "nomad-temporal-jobs",
    "cloudflare-log-collector",
    "g3",
    "flight-fetcher",
  ]

  forgejo_image_config = {
    for repo in local.forgejo_image_repos : "alex/${repo}" => {
      mode          = "forgejo"
      forgejoUrl    = "http://forgejo.service.consul:30028"
      vaultPath     = "forgejo/scaler"
      profiles      = [{ label = "build", job = "forgejo-build-runner", maxConcurrent = 1 }]
      maxConcurrent = 1
    }
  }

  keys = (
    local.leaf == "github-token-renewer" ? {
      "github/token-renewer/repos" = join("\n", local.github_token_renewer_repos)
      } : local.leaf == "ci-runner-scaler" ? {
      "runners/config" = jsonencode(local.runner_scaler_config)
    } : {}
  )
}

inputs = {
  keys = local.keys
}
