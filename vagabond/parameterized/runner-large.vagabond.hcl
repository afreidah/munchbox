# -------------------------------------------------------------------------------
# runner-large -- Ephemeral GitHub Actions runner with 8 GB, on any free provider
#
# Project: Munchbox / Author: Alex Freidah
#
# The runner job with twice the memory, for checks that outgrow 4 GB: Cloud Run
# holds files in memory, so a job that compiles a large tool needs the room.
# The scaler sends jobs labelled vagabond-large here. Like runner, it reaches
# only the internet and reads nothing from Vault. munchbox's post-merge deploy
# registers it when this file changes.
#
#   vagabond job register vagabond/parameterized/runner-large.vagabond.hcl
#   vagabond job dispatch -meta repo_url=https://github.com/afreidah/vagabond \
#     -meta runner_token=<token> -meta labels=self-hosted,vagabond-large runner-large
# -------------------------------------------------------------------------------

job "runner-large" {
  parameterized {
    meta "repo_url" {}
    meta "runner_token" { secret = true }
    meta "labels" {}
    meta "runner_image" { optional = true }
  }

  # --- Default image; on GHCR, since Cloud Run takes only official Docker Hub images ---
  meta {
    runner_image = "ghcr.io/myoung34/docker-github-actions-runner:2.337.0-ubuntu-jammy"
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
      RUNNER_NAME_PREFIX  = "vagabond-large"
      EPHEMERAL           = "true"
      DISABLE_AUTO_UPDATE = "true"
      RUN_AS_ROOT         = "false"
      RUNNER_WORKDIR      = "/tmp/runner-work"
    }

    network {
      internet = true
    }

    # --- Code Engine's 8G at 2 vCPU, within Cloud Run's 8 GiB for 2 vCPU ---
    resources {
      cpu    = 2000
      memory = 7629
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
