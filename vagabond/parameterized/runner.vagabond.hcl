# -------------------------------------------------------------------------------
# runner -- Ephemeral GitHub Actions runner on any free provider
#
# Project: Munchbox / Author: Alex Freidah
#
# Registers with the token the runner scaler mints, takes one workflow job for
# its labels, then deregisters and exits. The scaler sends jobs labelled
# vagabond here, and Vagabond places each runner on whichever free cloud
# allowance or homelab node has room. It reaches only the internet and reads
# nothing from Vault, so it suits checks that need neither the LAN nor secrets.
# munchbox's post-merge deploy registers it when this file changes.
#
#   vagabond job register vagabond/parameterized/runner.vagabond.hcl
#   vagabond job dispatch -meta repo_url=https://github.com/afreidah/vagabond \
#     -meta runner_token=<token> -meta labels=self-hosted,vagabond runner
# -------------------------------------------------------------------------------

job "runner" {
  parameterized {
    meta "repo_url" {}
    meta "runner_token" { secret = true }
    meta "labels" {}
    meta "runner_image" { optional = true }
  }

  # --- Default image; on GHCR, since Cloud Run takes only official Docker Hub images ---
  meta {
    runner_image = "ghcr.io/myoung34/docker-github-actions-runner:2.339.1-ubuntu-jammy"
  }

  # --- Free allowances first, then homelab, by the providers' tiers ---
  routing {
    providers    = ["gcp-cloud-run", "gcp-cloud-build", "ibm-code-engine", "homelab", "homelab-vm"]
    max_cost_usd = 0
  }

  # ---------------------------------------------------------------------------
  # Task: runner
  # ---------------------------------------------------------------------------

  task "runner" {
    driver = "container"

    config {
      image = "${meta.runner_image}"
    }

    # --- The image's own directory, where its entrypoint finds the runner; Cloud Build starts in /workspace ---
    working_directory = "/actions-runner"

    # --- One job, then gone; the image suffixes the name ---
    env {
      RUNNER_SCOPE        = "repo"
      REPO_URL            = "${meta.repo_url}"
      RUNNER_TOKEN        = "${meta.runner_token}"
      LABELS              = "${meta.labels}"
      RUNNER_NAME_PREFIX  = "vagabond"
      EPHEMERAL           = "true"
      DISABLE_AUTO_UPDATE = "true"
      RUN_AS_ROOT         = "false"
      RUNNER_WORKDIR      = "/tmp/runner-work"
    }

    network {
      internet = true
    }

    # --- Sized like go-make: whole vCPUs for Cloud Run, Code Engine's 4G at 2 vCPU ---
    resources {
      cpu    = 2000
      memory = 3814
    }

    # --- The scaler's backstop for a runner taking no job ---
    timeout = "30m"

    # --- A provider that gives no answer passes the runner to the next ---
    retry {
      attempts = 3
      reroute  = true
    }
  }
}
