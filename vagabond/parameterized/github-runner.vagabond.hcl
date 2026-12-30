# -------------------------------------------------------------------------------
# github-runner -- Ephemeral GitHub Actions runner on the homelab pool
#
# Project: Munchbox / Author: Alex Freidah
#
# Registers with the token the runner scaler mints, takes one workflow job for
# its labels, then deregisters and exits. Runs on the homelab pool so munchbox's
# nomad job validate and plan reach Nomad and Consul, with their tokens read
# from Vault under this job's own prefix. munchbox's post-merge deploy registers
# it when this file changes.
#
#   vagabond job register vagabond/parameterized/github-runner.vagabond.hcl
#   vagabond job dispatch -meta repo_url=https://github.com/afreidah/munchbox \
#     -meta runner_token=<token> -meta labels=self-hosted,tf-deep github-runner
# -------------------------------------------------------------------------------

job "github-runner" {
  parameterized {
    meta "repo_url" {}
    meta "runner_token" { secret = true }
    meta "labels" {}
    meta "runner_image" { optional = true }
  }

  # --- The image when a scaler profile names none ---
  meta {
    runner_image = "registry.munchbox.cc/ci-runner:latest"
  }

  routing {
    providers    = ["homelab"]
    max_cost_usd = 0
  }

  # ---------------------------------------------------------------------------
  # Task: runner
  # ---------------------------------------------------------------------------

  task "runner" {
    driver = "container"

    vault {}

    # --- Tokens from terragrunt nomad-acls and consul-acls, masked in output ---
    secret "nomad" {
      provider = "vault"
      path     = "secret/vagabond-jobs/default/github-runner/nomad"

      config {
        engine = "kv_v2"
      }
    }

    secret "consul" {
      provider = "vault"
      path     = "secret/vagabond-jobs/default/github-runner/consul"

      config {
        engine = "kv_v2"
      }
    }

    config {
      image = "${meta.runner_image}"
    }

    # --- One job, then gone; Nomad's API and Consul's servers on the LAN ---
    env {
      RUNNER_SCOPE        = "repo"
      REPO_URL            = "${meta.repo_url}"
      RUNNER_TOKEN        = "${meta.runner_token}"
      LABELS              = "${meta.labels}"
      RUNNER_NAME_PREFIX  = "vagabond" # the image suffixes the name
      EPHEMERAL           = "true"
      DISABLE_AUTO_UPDATE = "true"
      RUN_AS_ROOT         = "false"
      RUNNER_WORKDIR      = "/tmp/runner-work"

      NOMAD_ADDR            = "https://192.168.68.61:4646"
      NOMAD_TLS_SERVER_NAME = "server.global.nomad"
      NOMAD_CACERT          = "/secrets/munchbox-ca.pem"
      NOMAD_TOKEN           = "${secret.nomad.nomad_token}"

      CONSUL_HTTP_ADDR  = "http://consul.service.consul:8500" # 127.0.0.1 is the container itself
      CONSUL_HTTP_TOKEN = "${secret.consul.token}"
    }

    # --- pki_int signs Nomad's server certificate ---
    template {
      destination = "secrets/munchbox-ca.pem"
      data        = "{{ with secret \"pki_int/cert/ca\" }}{{ .Data.certificate }}{{ end }}"
    }

    # --- GitHub over the internet, Nomad and Consul on the LAN ---
    network {
      internet = true
      private  = true
    }

    # --- Fits an Oracle node's 1000m slot ---
    resources {
      cpu    = 1000
      memory = 2048
    }

    # --- The scaler's backstop for a runner taking no job ---
    timeout = "1h"
  }
}
