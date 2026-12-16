# -------------------------------------------------------------------------------
# go-make - Make targets against one commit of a Go repository
#
# Project: Munchbox / Author: Alex Freidah
#
# Static checks or unit tests, whichever targets the dispatch names, on Cloud
# Run, Cloud Build or Code Engine, and on the homelab pool once their free
# quota runs out. The repository must be public on GitHub, since no cloud can
# reach Forgejo. The vagabond and s3-orchestrator repositories' Forgejo CI
# dispatch it twice per push, static checks and tests in parallel. munchbox's
# post-merge deploy registers it when this file changes.
#
#   vagabond job register vagabond/parameterized/go-make.vagabond.hcl
#   vagabond job dispatch -meta repo=afreidah/vagabond -meta commit=<sha> \
#     -meta targets="vet lint fmt-check govulncheck" go-make
# -------------------------------------------------------------------------------

job "go-make" {
  parameterized {
    meta "repo" {}
    meta "commit" {}
    meta "targets" {}
  }

  routing {
    providers    = ["gcp-cloud-run", "gcp-cloud-build", "ibm-code-engine", "homelab"]
    max_cost_usd = 0
  }

  task "make" {
    driver = "container"

    # --- Shallow-fetches the commit, since clone cannot name an arbitrary SHA.
    #     One line: Code Engine refuses an argument containing a newline. ---
    config {
      image   = "golang:1.27"
      command = "sh"
      args = [
        "-ec",
        "git init -q /src; cd /src; git remote add origin \"https://github.com/$VAGABOND_META_REPO.git\"; git fetch -q --depth 1 origin \"$VAGABOND_META_COMMIT\"; git checkout -q FETCH_HEAD; make $VAGABOND_META_TARGETS",
      ]
    }

    # --- Charges follow this block, so it is sized to what the clouds bill:
    #     whole vCPUs for Cloud Run, and 3814 MiB is Code Engine's 4G at 2 vCPU.
    #     4096 would run there at 8G while the ledger counted 4 GiB. Cloud
    #     Build runs it on its one 2 vCPU machine and bills only the minutes. ---
    resources {
      cpu    = 2000
      memory = 3814
    }

    timeout = "20m"
  }
}
