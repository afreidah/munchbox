# -------------------------------------------------------------------------------
# vagabond-agent -- Agent nodes for the Vagabond homelab pool
#
# Project: Munchbox / Author: Alex Freidah
#
# Joins the server's homelab pool over mutual TLS and runs its workloads on the
# host's containerd, and on nomad-client-04 also in Firecracker microVMs; the
# Oracle ARM nodes have no /dev/kvm. Workloads run under /vagabond, outside the
# task's cgroup, so redeploying the agent leaves them running. The cert's
# common name is the node name, which the vagabond-agent PKI role must list.
# -------------------------------------------------------------------------------

# --- Set by make run from deploy/versions/vagabond-agent ---
variable "vagabond_agent_version" {
  type = string
}

# --- Each node set's names, /vagabond cap and reservation ---
locals {
  pools = {
    homelab = {
      nodes   = "^nomad-client-04$"
      count   = 1
      cpu_max = "200000 100000"
      cpu     = 5000 # 2003m at 2496 MHz a core
      memory  = 4608
      flags   = ["-firecracker"]
    }
    oracle = {
      nodes   = "^oraclearm[12]$"
      count   = 2
      cpu_max = "100000 100000"
      cpu     = 2050 # 1025m at 2000 MHz a core
      memory  = 2304
      flags   = []
    }
  }
}

job "vagabond-agent" {
  region      = "global"
  datacenters = ["munchbox"]
  type        = "service"
  node_pool   = "all"

  # ---------------------------------------------------------------------------
  # Update Strategy
  # ---------------------------------------------------------------------------

  # --- No canary: a second agent under the same name replaces the first ---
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
  # Task Groups: homelab and oracle
  # ---------------------------------------------------------------------------

  dynamic "group" {
    for_each = local.pools
    labels   = [group.key]

    content {
      count = group.value.count

      # --- The names the vagabond-agent PKI role issues ---
      constraint {
        attribute = "${node.unique.name}"
        operator  = "regexp"
        value     = group.value.nodes
      }

      constraint {
        operator = "distinct_hosts"
        value    = "true"
      }

      # --- The agent dials out and listens only for metrics ---
      network {
        mode = "host"
        port "metrics" {
          static = 4750
        }
      }

      restart {
        attempts = 3
        interval = "5m"
        delay    = "15s"
        mode     = "fail"
      }

      reschedule {
        attempts       = 3
        interval       = "30m"
        delay          = "5s"
        delay_function = "exponential"
        max_delay      = "1m"
        unlimited      = false
      }

      # --- /v1/health is 503 while an executor is unreachable; 3 in a row restart it ---
      service {
        name     = "vagabond-agent"
        port     = "metrics"
        provider = "consul"
        tags     = ["metrics"]

        check {
          type     = "http"
          path     = "/v1/health"
          interval = "30s"
          timeout  = "10s"

          check_restart {
            limit = 3
            grace = "2m"
          }
        }
      }

      # -----------------------------------------------------------------------
      # Task: cgroup (prestart)
      # -----------------------------------------------------------------------

      # --- /vagabond caps the workloads' sum at the node's slot ---
      task "cgroup" {
        driver = "docker"

        lifecycle {
          hook    = "prestart"
          sidecar = false
        }

        config {
          image      = "busybox:1.38.0"
          privileged = true
          cgroupns   = "host"
          command    = "sh"
          args = ["-ec", <<-EOT
            cg=/sys/fs/cgroup/vagabond
            mkdir -p "$cg"
            echo "+cpu +memory" > "$cg/cgroup.subtree_control"
            echo "${group.value.cpu_max}" > "$cg/cpu.max"
            echo $((${group.value.memory} * 1024 * 1024)) > "$cg/memory.max"
          EOT
          ]
        }

        resources {
          cpu    = 50
          memory = 32
        }
      }

      # -----------------------------------------------------------------------
      # Task: agent
      # -----------------------------------------------------------------------

      task "agent" {
        driver = "docker"

        # --- The image defaults to appuser; containerd's socket needs root ---
        user = "root"

        vault {
          role        = "vagabond-agent"
          change_mode = "noop"
        }

        identity {
          env  = true
          file = true
          aud  = ["vault.io"]
        }

        # --- Host namespaces; data dir at the same path inside and out ---
        config {
          image              = "registry.munchbox.cc/vagabond:${var.vagabond_agent_version}"
          image_pull_timeout = "10m"
          network_mode       = "host"
          pid_mode           = "host"
          privileged         = true
          cgroupns           = "host"
          cpu_hard_limit     = true # the reservation becomes the cpu.max read as capacity
          ports              = ["metrics"]

          args = concat([
            "agent",
            "-server", "vagabond.service.consul:4748",
            "-pool", "homelab",
            "-tls-ca", "/secrets/ca.pem",
            "-tls-cert", "/secrets/agent.pem",
            "-tls-key", "/secrets/agent-key.pem",
            "-cgroup-parent", "/vagabond",
            "-dns", "${attr.unique.network.ip-address}",
            "-log-json",
            "-telemetry-bind", "0.0.0.0:4750",
            "-trace-endpoint", "http://tempo.service.consul:4317",
          ], group.value.flags)

          volumes = [
            "/run/containerd/containerd.sock:/run/containerd/containerd.sock",
            "/var/lib/vagabond:/var/lib/vagabond",
            "/var/lib/containerd:/var/lib/containerd:ro", # image layers the client mounts
            "/dev:/dev",                                  # microVM root drives appear after start
          ]
        }

        # --- One issue call; SIGHUP reloads cert and key, a new CA restarts ---
        template {
          data          = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-agent" (printf "common_name=%s" (env "node.unique.name")) "ttl=2160h" }}{{ .Data.certificate }}{{ end }}
EOH
          destination   = "secrets/agent.pem"
          change_mode   = "signal"
          change_signal = "SIGHUP"
          perms         = "0400"
        }

        template {
          data          = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-agent" (printf "common_name=%s" (env "node.unique.name")) "ttl=2160h" }}{{ .Data.private_key }}{{ end }}
EOH
          destination   = "secrets/agent-key.pem"
          change_mode   = "signal"
          change_signal = "SIGHUP"
          perms         = "0400"
        }

        template {
          data        = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-agent" (printf "common_name=%s" (env "node.unique.name")) "ttl=2160h" }}{{ .Data.issuing_ca }}{{ end }}
EOH
          destination = "secrets/ca.pem"
          change_mode = "restart"
          perms       = "0400"
        }

        resources {
          cpu    = group.value.cpu
          memory = group.value.memory
        }

        kill_timeout = "15s"
        kill_signal  = "SIGTERM"
      }
    }
  }
}
