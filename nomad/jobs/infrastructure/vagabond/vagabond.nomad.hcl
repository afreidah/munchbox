# -------------------------------------------------------------------------------
# vagabond - Compute broker server
#
# Project: Munchbox / Author: Alex Freidah
#
# Dispatches stateless CI jobs to Cloud Run, Cloud Build and Code Engine first
# and the homelab agent pool after them, in containers or Firecracker microVMs,
# and function tasks to OCI Functions. State lives in Postgres. The API takes
# only the tokens in secret/vagabond/tokens and secret/vagabond/runner-scaler,
# over TLS with the server's pki_vagabond cert, and stays on the LAN: no
# Traefik route. Agents dial 4748 over mutual TLS with the same cert, and
# pki_vagabond signs nothing else. Prometheus scrapes plain-HTTP metrics on
# 4749, and traces go to Tempo.
#
# Two servers share the database and join each other on 4752 over mutual TLS
# with pki_vagabond_peers certs, so either takes work and runs it on any agent.
# An agent whose server stops reconnects to the other through Consul.
#
# The service proxy on 4751 answers <job>.<namespace>.svc.munchbox.cc for
# request-driven services. Traefik routes it from the LAN only and ends TLS
# with the wildcard, which carries *.default.svc.munchbox.cc for it.
#
# Tasks with a vault block log in to Vault at jwt-vagabond with an identity the
# server signs, and read secret/vagabond-jobs/<namespace>/<job>/*. Vault reads
# the server's signing keys from /.well-known/jwks.json on 4747.
#
# The job name is what grants secret/vagabond/*, through nomad-workload-self,
# and its vagabond role adds issuing the server's and peer certs.
# -------------------------------------------------------------------------------

# --- Set by make run from Consul KV deploy/versions/ ---
variable "vagabond_version" {
  type = string
}

job "vagabond" {
  region      = "global"
  datacenters = ["munchbox"]
  type        = "service"
  node_pool   = "default"

  # ---------------------------------------------------------------------------
  # Update Strategy
  # ---------------------------------------------------------------------------

  # --- One server at a time, so the other keeps taking work ---
  update {
    max_parallel      = 1
    canary            = 0
    health_check      = "checks"
    min_healthy_time  = "30s"
    healthy_deadline  = "5m"
    progress_deadline = "10m"
    auto_revert       = true
  }

  # ---------------------------------------------------------------------------
  # Task Group: vagabond
  # ---------------------------------------------------------------------------

  group "vagabond" {
    count = 2

    # --- A server is named for its node's hostname, so one per node ---
    constraint {
      operator = "distinct_hosts"
      value    = "true"
    }

    # --- Network: proxy 4751, peers 4752; the agents hold 4750 ---
    network {
      mode = "host"
      port "http" {
        static = 4747
      }
      port "agent" {
        static = 4748
      }
      port "metrics" {
        static = 4749
      }
      port "proxy" {
        static = 4751
      }
      port "peer" {
        static = 4752
      }
    }

    # --- Restart Policy ---
    restart {
      attempts = 3
      interval = "5m"
      delay    = "15s"
      mode     = "fail"
    }

    # --- Reschedule Policy ---
    reschedule {
      attempts       = 3
      interval       = "30m"
      delay          = "5s"
      delay_function = "exponential"
      max_delay      = "1m"
      unlimited      = false
    }

    # --- Service Registration ---
    service {
      name     = "vagabond"
      port     = "http"
      provider = "consul"

      # --- Scraped on the metrics port, not the TLS API this service names ---
      tags = ["metrics", "scrape-port=4749"]

      # --- Unverified: Consul does not trust pki_vagabond, and the check
      #     only asks whether the server answers ---
      check {
        type            = "http"
        protocol        = "https"
        path            = "/v1/health"
        interval        = "10s"
        timeout         = "2s"
        tls_skip_verify = true
      }
    }

    # --- TCP check: the proxy has no health path, unknown hosts 404 ---
    service {
      name     = "vagabond-proxy"
      port     = "proxy"
      provider = "consul"

      tags = [
        "traefik.enable=true",
        "traefik.http.routers.vagabond-proxy.rule=HostRegexp(`^.+\\.svc\\.munchbox\\.cc$`)",
        "traefik.http.routers.vagabond-proxy.entrypoints=websecure",
        "traefik.http.routers.vagabond-proxy.tls=true",
        "traefik.http.routers.vagabond-proxy.middlewares=dashboard-allowlan@file",
      ]

      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "2s"
      }
    }

    # --- Each server joins whatever this name resolves to ---
    service {
      name     = "vagabond-peers"
      port     = "peer"
      provider = "consul"

      check {
        type     = "tcp"
        interval = "10s"
        timeout  = "2s"
      }
    }

    # -------------------------------------------------------------------------
    # Task: vagabond
    # -------------------------------------------------------------------------

    task "vagabond" {
      driver = "docker"

      vault {
        role        = "vagabond"
        change_mode = "noop"
      }

      identity {
        env  = true
        file = true
        aud  = ["vault.io"]
      }

      config {
        image              = "registry.munchbox.cc/vagabond:${var.vagabond_version}"
        image_pull_timeout = "10m"
        ports              = ["http", "agent", "metrics", "proxy", "peer"]
        network_mode       = "host"

        args = [
          "server",
          "-config", "/secrets/config.hcl",
          "-log-json",
          "-telemetry-bind", "0.0.0.0:4749",
          "-trace-endpoint", "http://tempo.service.consul:4317",
        ]
      }

      # --- Configuration rendered by Vault; uid is the image's appuser ---
      template {
        data        = <<EOH
server {
  bind       = "0.0.0.0:4747"
  agent_bind = "0.0.0.0:4748"
  peer_bind  = "0.0.0.0:4752"
  join       = ["vagabond-peers.service.consul:4752"]

  # No ca: API callers authenticate with their tokens, not certificates.
  tls {
    cert = "/secrets/server.pem"
    key  = "/secrets/server-key.pem"
  }

  agent_tls {
    cert = "/secrets/server.pem"
    key  = "/secrets/server-key.pem"
    ca   = "/secrets/ca.pem"
  }

  peer_tls {
    cert = "/secrets/peer.pem"
    key  = "/secrets/peer-key.pem"
    ca   = "/secrets/peer-ca.pem"
  }

  # Plain HTTP: Traefik ends TLS in front of it.
  proxy {
    bind   = "0.0.0.0:4751"
    domain = "svc.munchbox.cc"
  }

  # Where a task with a vault block logs in, at jwt-vagabond as
  # vagabond-workloads, with the identity this server signs for it.
  vault {
    address = "https://vault.service.consul:8200"
    ca      = "/secrets/vault-ca.pem"
  }
}

# The operator's token, exported by munchbox-env.sh.
token "admin" {
  credentials { file = "/secrets/token-admin" }
  management = true
}

# Forgejo CI: vagabond and s3-orchestrator dispatch go-make, munchbox registers jobs.
token "ci" {
  credentials { file = "/secrets/token-ci" }

  namespace "default" {
    policy = "write"
  }
}

# The runner scaler, which dispatches github-runner and lists and cancels its runs.
token "runner-scaler" {
  credentials { file = "/secrets/token-runner-scaler" }

  namespace "default" {
    policy = "write"
  }
}

# Tier 1: the clouds' free quota goes first, and the homelab takes what it can't.
# It takes Vault secrets for CI jobs that need them; scans never run here.
# Packed, so a runner fills an Oracle node's slot before nomad-client-04's.
provider "homelab" {
  type  = "containerd"
  tier  = 1
  vault = true

  config {
    placement = "pack"
  }
}

# The same agents' Firecracker microVMs, for jobs that name it in providers.
provider "homelab-vm" {
  type  = "firecracker"
  tier  = 1
  vault = true

  config {
    pool = "homelab"
  }
}

{{ with secret "secret/data/vagabond/postgres" }}
store {
  dsn = "postgres://{{ .Data.data.db_username }}:{{ .Data.data.db_password }}@haproxy-postgres.service.consul:5433/vagabond?sslmode=require&target_session_attrs=read-write"
}
{{ end }}

{{ with secret "secret/data/vagabond/cloud-run" }}
# Takes Vault secrets: the outside-in scans run here. A run's values sit in its
# Job until release deletes it.
provider "gcp-cloud-run" {
  type  = "cloud-run"
  vault = true

  config {
    project                 = "{{ .Data.data.project }}"
    region                  = "{{ .Data.data.region }}"
    runtime_service_account = "{{ .Data.data.runtime_account_email }}"
  }

  credentials {
    file = "/secrets/gcp-dispatcher.json"
  }

  # 80% of the free tier for Jobs: 240,000 vCPU-seconds and 450,000 GiB-seconds.
  pool "cpu" {
    meter  = "cpu_seconds"
    limit  = 192000
    period = "monthly"
  }

  pool "memory" {
    meter  = "gb_seconds"
    limit  = 360000
    period = "monthly"
  }
}

# The same key and runtime account, on Cloud Build's own free tier.
provider "gcp-cloud-build" {
  type = "cloud-build"

  config {
    project                 = "{{ .Data.data.project }}"
    region                  = "{{ .Data.data.region }}"
    runtime_service_account = "{{ .Data.data.runtime_account_email }}"
  }

  credentials {
    file = "/secrets/gcp-dispatcher.json"
  }

  # 80% of the 2,500 free build-minutes a month.
  pool "minutes" {
    meter  = "seconds"
    limit  = 120000
    period = "monthly"
  }
}
{{ end }}

{{ with secret "secret/data/vagabond/code-engine" }}
# Takes Vault secrets: the outside-in scans run here too. A run's values sit in
# its job run until release deletes it.
provider "ibm-code-engine" {
  type  = "code-engine"
  vault = true

  config {
    region     = "{{ .Data.data.region }}"
    project_id = "{{ .Data.data.project_id }}"
  }

  credentials {
    file = "/secrets/ibm-api-key"
  }

  # 80% of the free tier: 100,000 vCPU-seconds and 200,000 GB-seconds, which is
  # 186,264 in gb_seconds, since Vagabond counts GiB and IBM bills decimal GB.
  pool "cpu" {
    meter  = "cpu_seconds"
    limit  = 80000
    period = "monthly"
  }

  pool "memory" {
    meter  = "gb_seconds"
    limit  = 149011
    period = "monthly"
  }
}
{{ end }}

{{ with secret "secret/data/vagabond/oci-functions" }}
provider "oci-functions" {
  type = "oci-functions"

  config {
    region      = "{{ .Data.data.region }}"
    tenancy     = "{{ .Data.data.tenancy }}"
    user        = "{{ .Data.data.user }}"
    fingerprint = "{{ .Data.data.fingerprint }}"
  }

  credentials {
    file = "/secrets/oci-api-key.pem"
  }

  # 80% of the free tier: 2,000,000 invocations and 400,000 GB-seconds, which
  # is 372,529 in gb_seconds if Oracle's GB is decimal, as IBM's is.
  pool "invocations" {
    meter  = "executions"
    limit  = 1600000
    period = "monthly"
  }

  pool "memory" {
    meter  = "gb_seconds"
    limit  = 298023
    period = "monthly"
  }
}
{{ end }}
EOH
        destination = "secrets/config.hcl"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- The dispatcher key; the image has no vault CLI for an exec credential ---
      template {
        data        = <<EOH
{{ with secret "secret/data/vagabond/cloud-run" }}{{ .Data.data.credentials_json }}{{ end }}
EOH
        destination = "secrets/gcp-dispatcher.json"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- The Code Engine API key, as a file for the same reason ---
      template {
        data        = <<EOH
{{ with secret "secret/data/vagabond/code-engine" }}{{ .Data.data.api_key }}{{ end }}
EOH
        destination = "secrets/ibm-api-key"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- The API tokens' secrets, one file per token block ---
      template {
        data        = <<EOH
{{ with secret "secret/data/vagabond/tokens" }}{{ .Data.data.admin }}{{ end }}
EOH
        destination = "secrets/token-admin"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      template {
        data        = <<EOH
{{ with secret "secret/data/vagabond/tokens" }}{{ .Data.data.ci }}{{ end }}
EOH
        destination = "secrets/token-ci"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      template {
        data        = <<EOH
{{ with secret "secret/data/vagabond/runner-scaler" }}{{ .Data.data.token }}{{ end }}
EOH
        destination = "secrets/token-runner-scaler"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- The OCI Functions API signing key, as a file for the same reason ---
      template {
        data        = <<EOH
{{ with secret "secret/data/vagabond/oci-functions" }}{{ .Data.data.private_key }}{{ end }}
EOH
        destination = "secrets/oci-api-key.pem"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- One issue call; SIGHUP reloads cert and key, a new CA restarts ---
      template {
        data          = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-server" "common_name=vagabond.service.consul" "ttl=2160h" }}{{ .Data.certificate }}{{ end }}
EOH
        destination   = "secrets/server.pem"
        change_mode   = "signal"
        change_signal = "SIGHUP"
        uid           = 10001
        gid           = 10001
        perms         = "0400"
      }

      template {
        data          = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-server" "common_name=vagabond.service.consul" "ttl=2160h" }}{{ .Data.private_key }}{{ end }}
EOH
        destination   = "secrets/server-key.pem"
        change_mode   = "signal"
        change_signal = "SIGHUP"
        uid           = 10001
        gid           = 10001
        perms         = "0400"
      }

      template {
        data        = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-server" "common_name=vagabond.service.consul" "ttl=2160h" }}{{ .Data.issuing_ca }}{{ end }}
EOH
        destination = "secrets/ca.pem"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- The peer cert, issued and reloaded the same way ---
      template {
        data          = <<EOH
{{ with secret "pki_vagabond_peers/issue/vagabond-peer" "common_name=vagabond-peers.service.consul" "ttl=2160h" }}{{ .Data.certificate }}{{ end }}
EOH
        destination   = "secrets/peer.pem"
        change_mode   = "signal"
        change_signal = "SIGHUP"
        uid           = 10001
        gid           = 10001
        perms         = "0400"
      }

      template {
        data          = <<EOH
{{ with secret "pki_vagabond_peers/issue/vagabond-peer" "common_name=vagabond-peers.service.consul" "ttl=2160h" }}{{ .Data.private_key }}{{ end }}
EOH
        destination   = "secrets/peer-key.pem"
        change_mode   = "signal"
        change_signal = "SIGHUP"
        uid           = 10001
        gid           = 10001
        perms         = "0400"
      }

      template {
        data        = <<EOH
{{ with secret "pki_vagabond_peers/issue/vagabond-peer" "common_name=vagabond-peers.service.consul" "ttl=2160h" }}{{ .Data.issuing_ca }}{{ end }}
EOH
        destination = "secrets/peer-ca.pem"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- The CA Vault's own certificate chains to, for logging tasks in ---
      template {
        data        = <<EOH
{{ with secret "pki_int/cert/ca" }}{{ .Data.certificate }}{{ end }}
EOH
        destination = "secrets/vault-ca.pem"
        change_mode = "restart"
        uid         = 10001
        gid         = 10001
        perms       = "0400"
      }

      # --- Resources ---
      resources {
        cpu        = 100
        memory     = 64
        memory_max = 192
      }

      # --- Termination: the server drains HTTP requests for up to 10s ---
      kill_timeout = "15s"
      kill_signal  = "SIGTERM"
    }
  }
}
