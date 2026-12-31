# -----------------------------------------------------------------------------
# CLOUDFLARE TOKENS ENV HELPER
# -----------------------------------------------------------------------------
#
# Mints scoped Cloudflare API tokens from the cloudflare_token_requests map
# below (zone/account ids come from root.hcl). The module is Vault-free: token
# values are exposed as outputs and written to Vault by separate consumer leaves
# via terragrunt dependency.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//cloudflare-api-token"
}

locals {
  root = read_terragrunt_config(find_in_parent_folders("root.hcl"))

  # --- what a token can be scoped to: the account, one zone, or every zone ---
  account = {
    "com.cloudflare.api.account.${local.root.locals.cloudflare_account_id}" = "*"
  }
  zone = {
    for name, id in local.root.locals.cloudflare_zones :
    name => { "com.cloudflare.api.account.zone.${id}" = "*" }
  }
  all_zones = merge(values(local.zone)...)

  # --- scoped API tokens minted by modules/cloudflare-api-token (Vault-free).
  #
  # One policy per token on purpose: the cloudflare v5 provider can't round-trip
  # a token with several ("inconsistent result after apply"). Mixed scopes are
  # fine in one policy, because each permission group only applies to the
  # resource type it matches. ---
  cloudflare_token_requests = {
    wandns = {
      name = "munchbox-wandns-dns-edit"
      policies = [{
        permission_groups = ["DNS Write"]
        resources         = local.zone.munchbox
      }]
    }

    # --- cloudflare-log-collector, read-only. Account: audit logs (Account
    #     Settings) and RUM GraphQL (Account Analytics). Zones: firewall/http
    #     GraphQL (Analytics). ---
    logcollector = {
      name = "munchbox-logcollector-audit-analytics"
      policies = [{
        permission_groups = ["Analytics Read", "Account Analytics Read", "Account Settings Read"]
        resources         = merge(local.account, local.all_zones)
      }]
    }

    # --- cloudflare-web-analytics leaf. web_analytics_site is created at the
    #     account level even though it references a zone_tag. ---
    webanalytics = {
      name = "munchbox-web-analytics-edit"
      policies = [{
        permission_groups = ["Account Settings Read", "Account Settings Write"]
        resources         = local.account
      }]
    }

    # --- cloudflare-zone-settings leaf: provider creds for zone settings + dnssec.
    #
    # Cache Settings covers the http_request_cache_settings ruleset (Cache
    # Rules). Those outrank the browser_cache_ttl zone setting, so without it a
    # dashboard rule nothing here can read overrides the codified baseline.
    #
    # Dynamic URL Redirects covers the http_request_dynamic_redirect ruleset
    # (Single Redirects): without it the provider's dry-run POST comes back 403
    # and the apply fails. ---
    zonecfg = {
      name = "munchbox-zone-settings-tls-dnssec"
      policies = [{
        permission_groups = ["Zone Settings Read", "Zone Settings Write", "DNS Read", "DNS Write", "Cache Settings Read", "Cache Settings Write", "Dynamic URL Redirects Read", "Dynamic URL Redirects Write"]
        resources         = local.all_zones
      }]
    }

    # --- dns leaf provider creds: DNS records (zones) + tunnel ingress (account) ---
    dnsedge = {
      name = "munchbox-dns-tunnel-edit"
      policies = [{
        permission_groups = ["DNS Read", "DNS Write", "Cloudflare Tunnel Read", "Cloudflare Tunnel Write"]
        resources         = merge(local.account, local.all_zones)
      }]
    }

    # --- cloudflare-waf leaf provider creds: managed WAF rules + bot/AI controls ---
    wafbot = {
      name = "munchbox-waf-bot-edit"
      policies = [{
        permission_groups = ["Zone WAF Write", "Bot Management Write", "Firewall for AI Write"]
        resources         = local.all_zones
      }]
    }

    # --- cloudflare-worker-routes leaves: Workers (account) + routes (zones) ---
    workers = {
      name = "munchbox-workers-edit"
      policies = [{
        permission_groups = ["Workers Scripts Write", "Workers Routes Write"]
        resources         = merge(local.account, local.all_zones)
      }]
    }
  }
}

inputs = {
  tokens = local.cloudflare_token_requests
}
