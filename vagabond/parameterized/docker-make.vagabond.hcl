# -------------------------------------------------------------------------------
# docker-make -- Make targets that build and push images, in a microVM
#
# Project: Munchbox / Author: Alex Freidah
#
# Builds and pushes container images with make against one commit of a public
# GitHub repository, in a Firecracker microVM with its own kernel and Docker
# daemon, so a build never touches its node's Docker. The munchbox, vagabond and
# s3-orchestrator image workflows dispatch it, and munchbox's post-merge deploy
# registers it when this file changes.
#
#   vagabond job register vagabond/parameterized/docker-make.vagabond.hcl
#   vagabond job dispatch -meta repo=afreidah/vagabond -meta commit=<sha> \
#     -meta targets="push web-push" docker-make
# -------------------------------------------------------------------------------

job "docker-make" {
  parameterized {
    meta "repo" {}
    meta "commit" {}
    meta "targets" {}
  }

  # --- MicroVMs only: a container would share the node's kernel ---
  routing {
    providers    = ["homelab-vm"]
    max_cost_usd = 0
  }

  # ---------------------------------------------------------------------------
  # Task: make
  # ---------------------------------------------------------------------------

  task "make" {
    driver = "container"

    # --- dockerd without dind's cgroup wrapper, on legacy iptables without raw: the guest kernel has neither nf_tables nor raw ---
    config {
      image   = "docker:29.10.1-dind"
      command = "sh"
      args = ["-ec", <<-EOT
        PATH=/usr/local/sbin/.iptables-legacy:$PATH DOCKER_INSECURE_NO_IPTABLES_RAW=1 dockerd --host=unix:///var/run/docker.sock >/var/log/dockerd.log 2>&1 &
        tries=0
        until docker info >/dev/null 2>&1; do
          tries=$((tries + 1))
          if [ "$tries" -gt 60 ]; then cat /var/log/dockerd.log; exit 1; fi
          sleep 1
        done
        apk add --no-cache -q make curl coreutils
        docker run --privileged --rm tonistiigi/binfmt --install all >/dev/null
        git init -q /src
        cd /src
        git remote add origin "https://github.com/$VAGABOND_META_REPO.git"
        git fetch -q --depth 1 origin "$VAGABOND_META_COMMIT"
        git checkout -q FETCH_HEAD
        make $VAGABOND_META_TARGETS
      EOT
      ]
    }

    # --- vagabond's and s3-orchestrator's Makefiles push here ---
    env {
      DOCKER_REGISTRY = "registry.munchbox.cc"
    }

    # --- GitHub and Docker Hub out, the LAN-only registry in ---
    network {
      internet = true
      private  = true
    }

    # --- One homelab slot: 4096 MiB plus Firecracker's 32 ---
    resources {
      cpu    = 2000
      memory = 4096
    }

    # --- A cold multi-arch build, toolchains and all ---
    timeout = "1h"
  }
}
