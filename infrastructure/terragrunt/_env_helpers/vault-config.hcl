# -------------------------------------------------------------------------------
# VAULT-CONFIG ENV HELPER
#
# Project: Munchbox / Author: Alex Freidah
#
# Configures Vault secrets engines, auth backends, policies, PKI roles, SSH
# CA, transit, JWT workload identity, and the AppRole for chef-managed nodes.
# Feature flags at the top of inputs gate each subsystem.
# -------------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules/vault-config"
}

locals {
  root = read_terragrunt_config(find_in_parent_folders("root.hcl"))

  # --- the KV paths munchbox-env.sh reads, which the post-merge terragrunt
  #     apply sources for its provider credentials. Keep in step with that
  #     file: a path it reads and this list omits fails the run with an empty
  #     variable rather than a permission error. ---
  terragrunt_apply_secrets = [
    "aptly-admin",
    "consul/bootstrap-token",
    "dns",
    "forgejo",
    "gcp/adc",
    "github/token-renewer-app",
    "grafana",
    "ibm-cloud",
    "jellyfin",
    "nomad/management-token",
    "oauth2-proxy",
    "oci/account",
    "pihole/green",
    "pihole/logan",
    "postgres-shared/root",
    "proxmox/api-token",
    "ramble",
    "s3-identity/admin",
    "s3-orchestrator",
    "vaultwarden/master-password",
  ]

  # --- the per-app KV paths the modules read directly, which munchbox-env.sh
  #     never touches: postgres-database reads secret/<leaf> for an existing
  #     credential, vaultwarden-secrets reads the items it syncs. A path the
  #     policy omits reads back as "no secret found", not a permission error. ---
  module_read_secrets = sort(concat(local.edge_proxy_secrets, [
    "aptly",
    "consul/release-publisher-token",
    "deluge",
    "flight-fetcher",
    "forgejo/scaler",
    "g3",
    "lidarr",
    "prowlarr",
    "radarr",
    "readarr",
    "sonarr",
    "ssh/break-glass",
    "temporal",
    "trivy-dashboard",
    "vagabond/postgres",
    "vagabond/tokens",
    "vaultwarden",
  ]))

  # --- the keypairs access-keys mints, one per edge backend ---
  edge_proxy_secrets = [for name, _ in local.root.locals.edge_backends : "edge-proxy/${name}"]

  # --- where the s3-orchestrator leaf writes the keypairs it mints. Matches
  #     that module's vault_prefix; the two have to agree or the apply writes
  #     somewhere the policy does not cover. ---
  s3_identity_prefix = "s3-identity"

  # --- shared base for the consul/nomad mTLS cert roles: allow_any_name, no domain restriction, ttl unset so the cert-manager's requested ttl governs ---
  cert_role_base = {
    allowed_domains             = []
    allow_any_name              = true
    allow_subdomains            = false
    allow_bare_domains          = false
    allow_glob_domains          = false
    allow_localhost             = true
    allow_ip_sans               = true
    allow_wildcard_certificates = true
    enforce_hostnames           = true
    client_flag                 = true
    server_flag                 = true
    require_cn                  = true
    key_type                    = "rsa"
    key_bits                    = 2048
    ttl                         = "0"
    max_ttl                     = tostring(8760 * 3600)
    issued_by                   = ["cert-manager"]
  }

  # --- shared base for Vagabond's roles: the exact names listed and nothing
  #     else, each role adding its mount, names and client/server auth ---
  vagabond_role_base = {
    allow_subdomains            = false
    allow_bare_domains          = true
    allow_localhost             = false
    allow_ip_sans               = false
    allow_wildcard_certificates = false
    require_cn                  = true
    key_bits                    = 2048
    max_ttl                     = tostring(2160 * 3600)
    ttl                         = tostring(2160 * 3600)
  }

  # --- Per-job grants: everything a job reads outside its own
  #     secret/data/<job id> prefix. Each entry becomes a <job>-secrets policy
  #     bound to that job's role, so a shared credential reaches only the jobs
  #     that name it. Jobs absent from this map read nothing but their own
  #     prefix, via the templated nomad-workload-self policy. ---
  workload_extra_secrets = {
    "aptly"                    = { secrets = ["aptly-admin", "s3-identity/aptly"] }
    "aptly-s3-gateway"         = { secrets = ["aptly", "s3-identity/aptly"] }
    "backup-worker"            = { secrets = ["consul/backup-worker-token", "postgres-shared/root", "s3-identity/temporal-backups-worker"] }
    "cinc-console"             = { secrets = ["cinc-server/trusted-cert", "cinc-server/webui"] }
    "cloudflare-log-collector" = { secrets = ["cloudflare-logcollector"] }
    "deluge"                   = { secrets = ["mullvad"] }
    "forgejo"                  = { secrets = ["redis-shared"] }
    "g3-proxy"                 = { secrets = ["g3"] }
    "gitgogit"                 = { secrets = ["forgejo"] }
    "github-runner-moat"       = { secrets = ["github/moat-runner"] }
    "github-runner-moat-vm"    = { secrets = ["github/moat-runner"] }
    "go-ci-runner"             = { secrets = ["github/moat-runner"] }
    "haproxy"                  = { secrets = ["redis-shared"] }
    "oracle-watchdog"          = { secrets = ["cloudflare-wandns"] }
    "pihole-exporter"          = { secrets = ["pihole/green"] }
    "prometheus"               = { secrets = ["aptly-admin", "dnsdist", "prometheus-nomad"] }
    "pve-exporter"             = { secrets = ["proxmox"] }
    "redis-sentinel"           = { secrets = ["redis-shared"] }
    "tempo"                    = { secrets = ["s3-identity/tempo"] }
    "temporal-schema"          = { secrets = ["temporal"] }
    "temporal-server"          = { secrets = ["temporal"] }
    "trivy-scan-worker"        = { secrets = ["backup-worker", "trivy-dashboard"] }
    "trivy-server"             = { secrets = ["redis-shared"] }

    # --- traefik proxies these services and injects their credentials as
    #     basic-auth headers, so it reads secrets it does not own. ---
    "traefik" = {
      secrets = ["cloudflared", "dnsdist", "nomad-ui", "zfswatcher"]
    }

    # --- patroni self-issues the Postgres server cert on top of the shared
    #     superuser and replication credentials, and archives WAL to the
    #     orchestrator under its own identity. ---
    "patroni" = {
      secrets     = ["postgres-shared/replication", "postgres-shared/root", "s3-identity/postgres-wal"]
      extra_paths = { "pki_int/issue/postgres" = ["create", "update", "read"] }
    }

    # --- The issue response carries the CA, so neither reads cert/ca ---
    "vagabond" = {
      extra_paths = {
        "pki_vagabond/issue/vagabond-server"     = ["create", "update"]
        "pki_vagabond_peers/issue/vagabond-peer" = ["create", "update"]
      }
    }

    "vagabond-agent" = {
      extra_paths = { "pki_vagabond/issue/vagabond-agent" = ["create", "update"] }
    }

    # --- The edge-proxy keypairs are what s3-orchestrator signs with when it
    #     reaches an alliance backend through that backend's Cloudflare worker;
    #     the backend's own credentials stay at the edge. ---
    "s3-orchestrator" = {
      secrets = concat(local.edge_proxy_secrets, ["redis-shared"])
    }

    # --- cleanup-worker: the one workload that signs itself an SSH client cert,
    #     which it uses to reach nodes and prune their on-disk artifacts. That
    #     grant carries root and ubuntu as principals. Also reads the Postgres
    #     superuser for the database side of the same cleanup. ---
    "cleanup-worker" = {
      secrets = ["backup-worker", "postgres-shared/root", "ssh/backup-worker"]
      extra_paths = {
        "ssh-client-signer/sign/client-service" = ["create", "update"]
        "ssh-client-signer/config/ca"           = ["read"]
        "ssh-host-signer/config/ca"             = ["read"]
      }
    }

    # --- media-import-worker: reads these three through its own Vault client
    #     at runtime rather than a template, so nothing in the job spec shows
    #     the dependency. deluge and jellyfin belong to those jobs; media-import
    #     is its own but sits outside its job-id prefix. ---
    "media-import-worker" = { secrets = ["deluge", "jellyfin", "media-import"] }

    # --- cert-acquirer-worker: the Temporal worker that issues the wildcard.
    #     Reads the Cloudflare token for the DNS-01 challenge; writes the
    #     published cert, the pre-publish staging copy, and the persisted ACME
    #     account. ---
    "cert-acquirer-worker" = {
      secrets = ["cloudflare-wandns"]
      extra_paths = {
        "secret/data/traefik/acme-account"     = ["create", "update", "read"]
        "secret/data/traefik/wildcard"         = ["create", "update", "read"]
        "secret/data/traefik/wildcard-staging" = ["create", "update", "read"]
      }
    }

    # --- github-token-renewer: the GitHub App private key mints per-repo
    #     installation tokens, and the SonarCloud master token mints a per-repo
    #     analysis token. ---
    "github-token-renewer" = { secrets = ["github/token-renewer-app", "sonarcloud/token"] }

    # --- ci-runner-scaler: one credential per place it dispatches from or to.
    #     The token-renewer GitHub App, whose installation must also grant
    #     Administration + Actions (set on github.com, not here); the moat PATs,
    #     for a repo the App can't reach; one Forgejo API token, which both
    #     reads the queue and mints registrations; and Vagabond's API token. ---
    "ci-runner-scaler" = {
      secrets = [
        "forgejo/scaler", "github/moat-poll", "github/moat-runner",
        "github/token-renewer-app", "vagabond/runner-scaler",
      ]
    }

    # --- ci-runner: the scoped Nomad token and the Consul token that reads
    #     deploy/versions/, to run `nomad job validate`/`plan` ---
    "ci-runner" = { secrets = ["ci-runner-nomad", "consul/deploy-versions-reader-token"] }
  }

  # --- hand-written or module policies a job's role carries beyond its own ---
  workload_extra_policies = {
    "s3-orchestrator" = ["s3-orchestrator-transit"]
  }

  # --- Jobs whose running allocs hold tokens naming a policy called <job>, not
  #     <job>-secrets. Vault checks policy contents per request, so that policy
  #     has to exist until every one of these allocs has been replaced; both
  #     carry the same grants. A job leaves this list once it is redeployed. ---
  bare_name_policy_jobs = [
    "cert-acquirer-worker",
    "ci-runner",
    "ci-runner-scaler",
    "cleanup-worker",
    "github-token-renewer",
    "media-import-worker",
  ]

  bare_name_policies = {
    for job in local.bare_name_policy_jobs : job => {
      policy = join("\n\n", concat(
        [
          for secret in local.workload_extra_secrets[job].secrets :
          "path \"secret/data/${secret}\" {\n  capabilities = [\"read\"]\n}"
        ],
        [
          for path, caps in try(local.workload_extra_secrets[job].extra_paths, {}) :
          "path \"${path}\" {\n  capabilities = ${jsonencode(caps)}\n}"
        ],
      ))
    }
  }
}

inputs = {
  # --- Feature flags ---
  kv_enabled               = true
  consul_secrets_enabled   = true
  jwt_auth_enabled         = true
  database_secrets_enabled = false
  pki_roles_enabled        = true
  policies_enabled         = true
  transit_enabled          = true
  ssh_ca_enabled           = true

  # --- Consul secrets engine ---
  consul_bootstrap_token = get_env("CONSUL_HTTP_TOKEN", "")
  consul_address         = "http://${local.root.locals.nodes.stabler}:8500"

  # --- JWT auth for Nomad workload identity ---
  nomad_jwks_url = "https://${local.root.locals.nodes.stabler}:4646/.well-known/jwks.json"

  # --- JWT auth for Vagabond workload identity: its server signs each task's
  #     identity, so the JWKS is the server's own, over its API TLS ---
  vagabond_jwt_enabled = true

  # --- Vagabond's agents and peers each get a CA signing nothing else ---
  pki_intermediates = {
    "pki_vagabond"       = { common_name = "Munchbox Vagabond Intermediate CA" }
    "pki_vagabond_peers" = { common_name = "Munchbox Vagabond Peers Intermediate CA" }
  }

  # --- PKI Roles ---
  pki_roles = {
    "traefik" = {
      allowed_domains    = ["munchbox.cc"]
      allow_glob_domains = true
      max_ttl            = tostring(8760 * 3600)
      ttl                = tostring(720 * 3600)
      issued_by          = ["nomad"]
    }

    "postgres" = {
      allowed_domains = [
        "postgres-primary.service.consul",
        "postgres-replica.service.consul",
        "haproxy-postgres.service.consul",
        "postgres.service.consul",
        "node.consul"
      ]
      max_ttl   = tostring(720 * 3600)
      ttl       = tostring(72 * 3600)
      key_bits  = 2048
      issued_by = ["nomad"]
    }

    # --- vagabond-server: the server's name only, for its API and agent
    #     listener, server auth only ---
    "vagabond-server" = merge(local.vagabond_role_base, {
      backend         = "pki_vagabond"
      allowed_domains = ["vagabond.service.consul"]
      client_flag     = false
      server_flag     = true
    })

    # --- vagabond-agent: only the nodes named here can join a pool ---
    "vagabond-agent" = merge(local.vagabond_role_base, {
      backend         = "pki_vagabond"
      allowed_domains = ["nomad-client-04", "oraclearm1", "oraclearm2"]
      client_flag     = true
      server_flag     = false
    })

    # --- vagabond-peer: each server both answers and dials the others ---
    "vagabond-peer" = merge(local.vagabond_role_base, {
      backend         = "pki_vagabond_peers"
      allowed_domains = ["vagabond-peers.service.consul"]
      client_flag     = true
      server_flag     = true
    })

    # --- consul/nomad mTLS roles (adopted from the live unmanaged Vault roles) ---
    "consul-server" = local.cert_role_base
    "consul-client" = local.cert_role_base
    "nomad-server"  = local.cert_role_base
    "nomad-client"  = local.cert_role_base

    # --- vault-server: explicit allowed_domains, subdomains/bare/glob on, hostnames off ---
    "vault-server" = merge(local.cert_role_base, {
      allowed_domains    = ["munchbox.cc", "munchbox", "vault.service.consul", "stabler", "goren", "debian", "nomad-server-03", "localhost"]
      allow_subdomains   = true
      allow_bare_domains = true
      allow_glob_domains = true
      enforce_hostnames  = false
    })
  }

  # --- Vault Policies ---
  vault_policies = merge(local.bare_name_policies, {
    "consul-token-read" = {
      policy = <<-EOT
        path "secret/data/consul/*" {
          capabilities = ["read"]
        }
      EOT
    }

    "nomad-server" = {
      policy = <<-EOT
        path "secret/data/consul/nomad-server-token" {
          capabilities = ["read"]
        }
        path "pki_int/issue/nomad-server" {
          capabilities = ["create", "update"]
        }
      EOT
    }

    "nomad-client" = {
      policy = <<-EOT
        path "secret/data/consul/nomad-client-token" {
          capabilities = ["read"]
        }
        path "pki_int/issue/nomad-client" {
          capabilities = ["create", "update"]
        }
      EOT
    }

    "backup-worker" = {
      policy = <<-EOT
        path "sys/storage/raft/snapshot" {
          capabilities = ["read"]
        }
      EOT
    }

    "ssh-client-user" = {
      policy = <<-EOT
        path "ssh-client-signer/sign/client-user" {
          capabilities = ["create", "update"]
        }
        path "ssh-host-signer/config/ca" {
          capabilities = ["read"]
        }
      EOT
    }

    # --- cinc-upload: the client key the Forgejo workflow uses to push
    #     cookbooks, roles and nodes to the cinc server, plus that server's own
    #     certificate, which is self-signed and so chains to no CA the runner
    #     already trusts. Scoped to that one identity, so it grants nothing the
    #     admin key would. ---
    "cinc-upload" = {
      policy = <<-EOT
        path "secret/data/cinc-server/ci/forgejo" {
          capabilities = ["read"]
        }
        path "secret/data/cinc-server/trusted-cert" {
          capabilities = ["read"]
        }
      EOT
    }

    # --- terragrunt-apply: every path munchbox-env.sh reads, because the
    #     post-merge apply sources that file to get its provider credentials.
    #     Listed one by one rather than granted on secret/data/*, so the set is
    #     reviewable and adding a path is a deliberate change. It is still broad
    #     -- the consul bootstrap and nomad management tokens are in here -- so
    #     the workflow's denylist, not this policy, is what keeps the runner
    #     away from the leaves that would break it. ---
    "terragrunt-apply" = {
      policy = <<-EOT
        %{~for path in concat(local.terragrunt_apply_secrets, local.module_read_secrets)~}
        path "secret/data/${path}" {
          capabilities = ["read"]
        }
        %{endfor~}
        # --- the s3-orchestrator leaf mints a keypair per identity and writes
        #     it here. The only path this policy creates rather than reads, and
        #     scoped to the one prefix nothing else writes, because a write
        #     grant is not a read grant. Metadata carries the version history
        #     the KV v2 resource reads back and prunes. ---
        path "secret/data/${local.s3_identity_prefix}/*" {
          capabilities = ["create", "read", "update", "delete"]
        }

        path "secret/metadata/${local.s3_identity_prefix}/*" {
          capabilities = ["read", "list", "delete"]
        }
        # --- the vault provider issues itself a short-TTL child token before
        #     reading anything, which bounds the lease on every secret a plan
        #     pulls into state. A child cannot exceed its parent's policies, so
        #     this grants no path the list above withholds. ---
        path "auth/token/create" {
          capabilities = ["update"]
        }
      EOT
    }
  })

  workload_extra_secrets = local.workload_extra_secrets

  # --- nomad-workloads is retired: every job now reads through its own
  #     policy plus the templated nomad-workload-self. An empty list drops the
  #     policy entirely. ---
  workload_secrets = []

  # --- AppRole auth for chef-managed nodes ---
  approle_auth_enabled = true
  chef_managed_node_secrets = [
    # cinc_server-related (admin password, validator pem, trusted cert)
    "cinc-server/admin/*",
    "cinc-server/validator",
    "cinc-server/trusted-cert",
    # non-human org members the bootstrap recipe creates; it reads their
    # password to run user-create. Kept out of admin/* so the runner that
    # consumes these can be granted them without seeing the admin's.
    "cinc-server/ci/*",
    # wireguard mesh keys (per node, both public + private)
    "wireguard-v2/*",
    # consul agent ACL token (consul/* deliberately NOT listed -- bootstrap-token would be exposed)
    "consul/agent-token",
    # consul ACL token used by nomad workloads via the local consul agent's `tokens.default` slot; broader KV/service read than the agent token
    "consul/nomad-client-token",
    # consul ACL token for oracle-watchdog (session-heartbeat scope; per-service token, not the broad agent-token)
    "consul/oracle-watchdog-token",
    # nomad restart-only ACL token for the auto-restart-webhook receiver (read + alloc-lifecycle, no management); stabler-only at runtime, policy is fleet-wide
    "nomad/auto-restart-webhook",
    # nomad serf gossip key; only the 3 servers render it, policy is fleet-wide
    "nomad/gossip-key",
    # consul ACL token vault servers use to write to vault/ KV in consul storage backend (vault-storage policy); only the 3 vault servers actually need this but policy is fleet-wide
    "consul/vault-storage-token",
    # vault-cert-manager AppRole creds (role_id is semi-public; secret_id is sensitive, both required to auth)
    "vault-cert-manager/role-id",
    "vault-cert-manager/secret-id",
    # SSH break-glass pubkey (added to root's authorized_keys by munchbox_base::sshd ssh_ca path)
    "ssh/break-glass",
    # zfswatcher http auth proxy password hash (rubirosa only at runtime, fleet-wide policy)
    "proxmox/zfswatcher-proxy",
  ]

  # --- Non-KV Vault reads chef-managed nodes need (SSH signer CA pubkeys), and
  #     the one KV path they write: cinc_server::publish copies the server's
  #     own webui keypair there for cinc-console. The AppRole is shared, so
  #     every node holds this grant; read is needed to skip unchanged writes. ---
  chef_managed_node_extra_paths = [
    {
      path         = "secret/data/cinc-server/webui"
      capabilities = ["create", "update", "read"]
    },
    {
      path         = "ssh-client-signer/config/ca"
      capabilities = ["read"]
    },
    {
      path         = "ssh-host-signer/config/ca"
      capabilities = ["read"]
    },
  ]

  # --- Database Roles (disabled by default) ---
  database_roles = {
    "temporal" = {
      creation_statements = [
        "CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}';",
        "GRANT ALL PRIVILEGES ON DATABASE temporal TO \"{{name}}\";",
        "GRANT ALL ON SCHEMA public TO \"{{name}}\";"
      ]
    }
    "kanboard" = {
      creation_statements = [
        "CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}';",
        "GRANT CONNECT ON DATABASE kanboard TO \"{{name}}\";",
        "GRANT USAGE, CREATE ON SCHEMA public TO \"{{name}}\";",
        "GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO \"{{name}}\";",
        "GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO \"{{name}}\";",
        "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO \"{{name}}\";",
        "ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON SEQUENCES TO \"{{name}}\";"
      ]
    }
  }

  # --- Workload Vault Roles (per-job JWT auth) ---
  #     Generated from workload_extra_secrets: each such job gets a bound role
  #     carrying nomad-workload-self, its own <job>-secrets policy and any
  #     workload_extra_policies. Every other job uses the default
  #     nomad-workloads role, which carries only the template.
  workload_vault_roles = {
    for job, _ in local.workload_extra_secrets : job => {
      policies = concat(
        ["nomad-workload-self", "${job}-secrets"],
        try(local.workload_extra_policies[job], []),
      )
      bound_claims = { nomad_job_id = job }
    }
  }

  # --- Service Tokens ---
  service_tokens = {
    "ci-runner" = {
      policies   = ["image-signing", "cinc-upload", "terragrunt-apply"]
      vault_path = "ci-runner"
      # --- vault_token stores the duration string as-given (unlike pki/ssh roles which store seconds) ---
      ttl = "8760h"
      # --- without it the mount's 768h cap clamps the year to a month ---
      explicit_max_ttl = "8760h"
      extra_data = {
        addr = "https://vault.munchbox.cc:8200"
      }
      # --- read by the ci-token-expiry Vagabond job ---
      publish_expiry_to = "vagabond-jobs/default/ci-token-expiry/expiry"
    }
  }
}
