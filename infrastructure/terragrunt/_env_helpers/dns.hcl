# -----------------------------------------------------------------------------
# DNS ENV HELPER
# -----------------------------------------------------------------------------
#
# Composition for the dns module. Public records are derived from the shared
# catalog (root.locals.web_services): a proxied CNAME -> tunnel for each public
# munchbox.cc service, and one per host for each alexfreidah.com service. There
# is NO wildcard -- deny-by-default; only catalogued public names resolve. The
# wg A-record is static. tunnel_config manages the cloudflared ingress via the
# dnsedge token; rate_limiting_rulesets stays disabled (token lacks Rulesets:Edit).
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules/dns"
}

dependency "cloudflare_tokens" {
  config_path = "${get_repo_root()}/infrastructure/terragrunt/cluster/secrets/cloudflare-tokens"

  mock_outputs = {
    token_values = { dnsedge = "mock-dnsedge-token" }
  }
  mock_outputs_allowed_terraform_commands = ["init", "validate", "plan"]
}

locals {
  root = read_terragrunt_config(find_in_parent_folders("root.hcl"))

  tunnel_cname        = local.root.locals.cloudflare_tunnel_cname
  munchbox_zone_id    = local.root.locals.cloudflare_zones.munchbox
  alexfreidah_zone_id = local.root.locals.cloudflare_zones.alexfreidah

  # --- alexfreidah.com hosts the tunnel routes to traefik, in ingress order ---
  af_tunnel_hosts = [
    "alexfreidah.com",
    "www.alexfreidah.com",
    "resume.alexfreidah.com",
    "analytics.alexfreidah.com",
  ]

  # --- origin defaults the tunnel API echoes back for those hosts ---
  af_origin = {
    connect_timeout          = 30
    tls_timeout              = 10
    tcp_keep_alive           = 30
    keep_alive_connections   = 100
    keep_alive_timeout       = 90
    http2_origin             = false
    disable_chunked_encoding = false
    no_happy_eyeballs        = false
    no_tls_verify            = false
  }

  # --- munchbox.cc: wg A-record (non-proxied), the WireGuard endpoint the
  #     oracle nodes dial home on.
  #
  # oracle-watchdog repoints this whenever the WAN IP changes, using the
  # narrowly-scoped wandns token. external_content hands `content` to it: the
  # literal below only seeds creation and drift on it is ignored. Without that
  # flag terraform reverted the record to a stale address on every apply, which
  # holds until the tunnels rekey and then drops all four oracle nodes. ---
  munchbox_static = {
    "munchbox-wg" = {
      zone_id          = local.munchbox_zone_id
      name             = "wg"
      type             = "A"
      content          = "154.27.123.93"
      proxied          = false
      ttl              = 60
      external_content = true
    }

    # --- munchbox.cc itself. Exists only so Cloudflare answers for the apex
    #     and the redirect rule in cloudflare-zone-settings can send it to
    #     alexfreidah.com; the address is never connected to. ---
    "munchbox-apex" = {
      zone_id          = local.munchbox_zone_id
      name             = "@"
      type             = "A"
      content          = "192.0.2.1"
      proxied          = true
      ttl              = 1
      external_content = true
    }
  }

  # --- Bing Webmaster Tools ownership proofs: record key -> zone and token name.
  #
  # Bing resolves the token hostname and treats an answer of verify.bing.com
  # as proof of control; nothing is served from it. Chosen over the file and
  # meta-tag methods because those would each mean a rebuild, an image push,
  # and a job redeploy to ship a token.
  #
  # Bing issues one token per property, scopes a property to one host, and looks
  # the token up directly beneath that host. `name` is relative to the zone, so
  # a subdomain property carries its host and an apex one does not.
  # munchbox-bing-verify-apex is s3-orchestrator's token at the zone apex, where
  # it verifies nothing.
  #
  # Deleting a verified one un-verifies its property and Bing stops reporting on
  # the site. ---
  bing_verify_tokens = {
    "munchbox-bing-verify"           = { zone_id = local.munchbox_zone_id, name = "c8fc810efbcb45115267ac5a40760db4.s3-orchestrator" }
    "munchbox-bing-verify-apex"      = { zone_id = local.munchbox_zone_id, name = "c8fc810efbcb45115267ac5a40760db4" }
    "munchbox-bing-verify-g3"        = { zone_id = local.munchbox_zone_id, name = "7b8720432b0931ddfd3cd5a9fe59080f.g3" }
    "alexfreidah-bing-verify-resume" = { zone_id = local.alexfreidah_zone_id, name = "4a0d63523be1e5f1c740dbf9f74d451f.resume" }
    "alexfreidah-bing-verify-apex"   = { zone_id = local.alexfreidah_zone_id, name = "05e1b3470b8c86d17ecea52e6d156b70" }
  }

  # --- never proxied: an orange-cloud record answers as Cloudflare and the
  #     lookup never sees verify.bing.com ---
  bing_verify_records = {
    for key, token in local.bing_verify_tokens :
    key => merge(token, {
      type    = "CNAME"
      content = "verify.bing.com"
      proxied = false
      ttl     = 300
    })
  }

  # --- one record per root.locals.edge_backends entry. A Worker route only
  #     matches a hostname that resolves through Cloudflare, and nothing here
  #     has an origin -- the Worker answers every request itself. So these are
  #     placeholder A records (RFC 5737 TEST-NET-1) that exist to be
  #     orange-clouded; the address is never connected to. Losing the proxy
  #     flag would send callers to an unroutable address rather than
  #     silently bypassing the Worker. ---
  edge_proxy_records = {
    for name, _ in local.root.locals.edge_backends :
    "munchbox-edge-proxy-${name}" => {
      zone_id          = local.munchbox_zone_id
      name             = "${name}-proxy"
      type             = "A"
      content          = "192.0.2.1"
      proxied          = true
      ttl              = 1
      external_content = true
    }
  }

  # --- proxied CNAME -> tunnel for each public munchbox.cc service ---
  munchbox_public_cnames = {
    for slug, svc in local.root.locals.web_services :
    "munchbox-${slug}" => {
      zone_id = local.munchbox_zone_id
      name    = slug
      type    = "CNAME"
      content = local.tunnel_cname
    }
    if try(svc.public, false) && try(svc.zone, "munchbox") == "munchbox"
  }

  # --- alexfreidah.com: public-only CNAME per host of each alexfreidah service.
  #     concat([{}], ...) keeps merge() valid if the list is ever empty. ---
  alexfreidah_cnames = merge(concat([{}], [
    for slug, svc in local.root.locals.web_services : {
      for h in try(svc.hosts, []) :
      "alexfreidah-${slug}-${h}" => {
        zone_id = local.alexfreidah_zone_id
        name    = h
        type    = "CNAME"
        content = local.tunnel_cname
      }
    } if try(svc.public, false) && try(svc.zone, "") == "alexfreidah"
  ])...)
}

inputs = {
  dns_records = merge(
    local.munchbox_static,
    local.bing_verify_records,
    local.edge_proxy_records,
    local.munchbox_public_cnames,
    local.alexfreidah_cnames,
  )

  # --- disabled: CF token lacks Account:Rulesets:Edit ---
  rate_limiting_rulesets = {}

  tunnel_config = {
    account_id = local.root.locals.cloudflare_account_id
    tunnel_id  = local.root.locals.cloudflare_tunnel_id
    ingress_rules = concat(
      [
        for host in local.af_tunnel_hosts : {
          hostname       = host
          service        = "http://127.0.0.1:80"
          origin_request = merge(local.af_origin, { http_host_header = host })
        }
      ],
      [
        { hostname = "*.munchbox.cc", service = "http://127.0.0.1:80" },
        { service = "http_status:404" },
      ],
    )
  }

  cloudflare_api_token = dependency.cloudflare_tokens.outputs.token_values["dnsedge"]
}
