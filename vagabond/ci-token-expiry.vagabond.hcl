# -------------------------------------------------------------------------------
# ci-token-expiry -- Warn before the ci-runner Vault token lapses
#
# Project: Munchbox / Author: Alex Freidah
#
# The ci-runner service token (secret/ci-runner, synced to the munchbox Forgejo
# repo as VAULT_TOKEN) is minted for a year and never renewed, so nothing warns
# before it expires. This job runs daily on the homelab pool, reads the token's
# expiry that cluster/vault-config publishes under this job's own Vault prefix,
# and posts a warning to Alertmanager once fewer than seven days remain. It
# never sees the token itself: the server renders the expiry in, and the task
# only reaches Alertmanager on the LAN. munchbox's post-merge deploy registers
# it when this file changes.
#
#   vagabond job register vagabond/ci-token-expiry.vagabond.hcl
# -------------------------------------------------------------------------------

job "ci-token-expiry" {
  periodic {
    crons = ["0 13 * * *"]
  }

  routing {
    providers    = ["homelab"]
    max_cost_usd = 0
  }

  task "check" {
    driver = "container"

    vault {}

    # --- expiry published by cluster/vault-config under this job's own prefix,
    #     the one path the default vagabond-workloads role may read ---
    template {
      env  = true
      data = "{{ with secret \"secret/data/vagabond-jobs/default/ci-token-expiry/expiry\" }}EXPIRES_AT={{ .Data.data.expires_at }}{{ end }}"
    }

    config {
      image   = "curlimages/curl:8.11.1"
      command = "sh"
      args = [
        "-ec",
        <<-EOT
          now=$(date -u +%s)
          clean=$(printf '%s' "$EXPIRES_AT" | sed -E 's/\.[0-9]+//; s/Z$//')
          exp=$(date -u -D '%Y-%m-%dT%H:%M:%S' -d "$clean" +%s)
          days=$(( (exp - now) / 86400 ))
          echo "ci-runner token expires $EXPIRES_AT ($days days left)"
          [ "$days" -ge 7 ] && exit 0
          starts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
          ends=$(date -u -d @$(( now + 90000 )) +%Y-%m-%dT%H:%M:%SZ)
          curl -sf -X POST http://alertmanager.service.consul:9093/api/v2/alerts \
            -H 'Content-Type: application/json' \
            -d "[{\"labels\":{\"alertname\":\"CiRunnerTokenExpiring\",\"severity\":\"warning\",\"job\":\"ci-token-expiry\"},\"annotations\":{\"summary\":\"ci-runner Vault token expires in $days days\",\"description\":\"The ci-runner service token (secret/ci-runner, synced to Forgejo as VAULT_TOKEN) expires at $EXPIRES_AT. Re-mint by applying cluster/vault-config then cluster/secrets/forgejo.\"},\"startsAt\":\"$starts\",\"endsAt\":\"$ends\"}]"
        EOT
      ]
    }

    # --- Alertmanager is on the LAN; no internet needed ---
    network {
      private = true
    }

    resources {
      cpu    = 100
      memory = 64
    }

    timeout = "2m"
  }
}
