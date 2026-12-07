# -------------------------------------------------------------------------------
# vagabond-agent - Homelab node for the Vagabond homelab pool
#
# Project: Munchbox / Author: Alex Freidah
#
# Joins the server's homelab pool and runs its workloads on the host's
# containerd, and in Firecracker microVMs through the vagabond-firecracker it
# starts. Its capacity is this task's reservation, but workloads run under
# /vagabond, outside the task's cgroup, so stopping or redeploying the agent
# leaves them running. Dials vagabond.service.consul:4748 over mutual TLS with
# a cert from pki_vagabond; the cert's common name is the node name, and the
# vagabond-agent role only issues the names it lists. Prometheus scrapes
# plain-HTTP metrics on 4750, and traces go to Tempo.
#
# Workloads run as root on the host network, so it stays off ingress nodes.
# -------------------------------------------------------------------------------

# --- Set by make run from Consul KV deploy/versions/vagabond-agent, which a
#     release writes with the server's: the two speak one protocol version. ---
variable "vagabond_agent_version" {
  type = string
}

job "vagabond-agent" {
  region      = "global"
  datacenters = ["munchbox"]
  type        = "service"
  node_pool   = "default"

  # --- The one node the vagabond-agent PKI role issues a name for ---
  constraint {
    attribute = "${node.unique.name}"
    value     = "nomad-client-04"
  }

  # ---------------------------------------------------------------------------
  # Update Strategy
  # ---------------------------------------------------------------------------

  # --- No canary: a second agent under the same name replaces the first ---
  update {
    max_parallel      = 1
    canary            = 0
    health_check      = "task_states"
    min_healthy_time  = "30s"
    healthy_deadline  = "5m"
    progress_deadline = "10m"
    auto_revert       = true
  }

  # ---------------------------------------------------------------------------
  # Task Group: agent
  # ---------------------------------------------------------------------------

  group "agent" {
    count = 1

    # --- Network Configuration: the agent dials out and listens only for metrics ---
    network {
      mode = "host"
      port "metrics" {
        static = 4750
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

    # --- Service Registration: only for Prometheus to find ---
    service {
      name     = "vagabond-agent"
      port     = "metrics"
      provider = "consul"
      tags     = ["metrics"]
    }

    # -------------------------------------------------------------------------
    # Task: cgroup (prestart)
    # -------------------------------------------------------------------------

    # --- Prepares /vagabond, the cgroup workloads run under: cpu and memory
    #     on for its children, and its total capped at one go-make slot,
    #     so the kernel still holds the workloads' sum. No .slice
    #     suffix, so systemd leaves it alone. Safe to rerun with workloads
    #     already inside. ---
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
          echo "200000 100000" > "$cg/cpu.max"
          echo $((4608 * 1024 * 1024)) > "$cg/memory.max"
        EOT
        ]
      }

      resources {
        cpu    = 50
        memory = 32
      }
    }

    # -------------------------------------------------------------------------
    # Task: agent
    # -------------------------------------------------------------------------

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

      # --- The host cgroup namespace lets the agent read its real cgroup, and
      #     cpu_hard_limit turns the cpu reservation into the cpu.max it reads
      #     as capacity. privileged lets it mount image rootfs. The data
      #     dir has the same path inside and out, because containerd resolves
      #     the log mounts on the host. containerd's client mounts each image's
      #     rootfs in the agent to read its /etc/group, so the snapshot layers
      #     it names must be visible here too. For -firecracker: the host's
      #     PID namespace, so microVMs outlive the container and a restarted
      #     agent finds them by pid; and the host's /dev, where each microVM's
      #     devmapper root drive appears after the container started. -dns is
      #     the node's dnsmasq, which knows LAN and .consul names. ---
      config {
        image              = "registry.munchbox.cc/vagabond:${var.vagabond_agent_version}"
        image_pull_timeout = "10m"
        network_mode       = "host"
        pid_mode           = "host"
        privileged         = true
        cgroupns           = "host"
        cpu_hard_limit     = true
        ports              = ["metrics"]

        args = [
          "agent",
          "-server", "vagabond.service.consul:4748",
          "-pool", "homelab",
          "-tls-ca", "/secrets/ca.pem",
          "-tls-cert", "/secrets/agent.pem",
          "-tls-key", "/secrets/agent-key.pem",
          "-cgroup-parent", "/vagabond",
          "-firecracker",
          "-dns", "${attr.unique.network.ip-address}",
          "-log-json",
          "-telemetry-bind", "0.0.0.0:4750",
          "-trace-endpoint", "http://tempo.service.consul:4317",
        ]

        volumes = [
          "/run/containerd/containerd.sock:/run/containerd/containerd.sock",
          "/var/lib/vagabond:/var/lib/vagabond",
          "/var/lib/containerd:/var/lib/containerd:ro",
          "/dev:/dev",
        ]
      }

      # --- Cert, key and CA: one issue call, since the args match. Read only
      #     at startup, so a renewal restarts the task. ---
      template {
        data        = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-agent" (printf "common_name=%s" (env "node.unique.name")) "ttl=2160h" }}{{ .Data.certificate }}{{ end }}
EOH
        destination = "secrets/agent.pem"
        change_mode = "restart"
        perms       = "0400"
      }

      template {
        data        = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-agent" (printf "common_name=%s" (env "node.unique.name")) "ttl=2160h" }}{{ .Data.private_key }}{{ end }}
EOH
        destination = "secrets/agent-key.pem"
        change_mode = "restart"
        perms       = "0400"
      }

      template {
        data        = <<EOH
{{ with secret "pki_vagabond/issue/vagabond-agent" (printf "common_name=%s" (env "node.unique.name")) "ttl=2160h" }}{{ .Data.issuing_ca }}{{ end }}
EOH
        destination = "secrets/ca.pem"
        change_mode = "restart"
        perms       = "0400"
      }

      # --- One go-make slot (2000m, 4096 MiB) plus the agent itself.
      #     Check cpu= in the agent's startup log: the MHz-to-cores
      #     conversion decides whether a 2000m workload fits. ---
      resources {
        cpu    = 5000
        memory = 4608
      }

      # --- Termination ---
      kill_timeout = "15s"
      kill_signal  = "SIGTERM"
    }
  }
}
