# -----------------------------------------------------------------------------
# PASSWORDS ENV HELPER
# -----------------------------------------------------------------------------
#
# Generates the passwords below. Vault-free: the values are exposed as outputs
# and written to Vault by the vault-secrets leaf via terragrunt dependency.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//passwords"
}

locals {
  # --- key = Vault secret name, inner keys = its data keys. These two are the
  #     credentials terraform authenticates to Proxmox and Vaultwarden with, so
  #     they carry the value each system already issued and the lengths describe
  #     it rather than drive it. They live at their own paths because
  #     vault-kv-secrets owns the whole key map at a path, and secret/proxmox
  #     and secret/vaultwarden hold unrelated fields. ---
  password_requests = {
    "proxmox/api-token" = {
      id     = { length = 24 }
      secret = { length = 36 }
    }
    "vaultwarden/master-password" = {
      password = { length = 15 }
    }
    # --- encrypts cinc-console's session cookie; 32+ characters required ---
    "cinc-console" = {
      session_secret = { length = 48, special = false }
    }
    # --- vagabond's Postgres login; no specials because it lands in a DSN ---
    "vagabond/postgres" = {
      db_password = { length = 32, special = false }
    }
    # --- vagabond's API tokens: admin manages everything, ci dispatches and
    #     registers in default. No specials because each is sent as a header. ---
    "vagabond/tokens" = {
      admin = { length = 48, special = false }
      ci    = { length = 48, special = false }
    }
    # --- the runner scaler's vagabond token, kept apart from admin ---
    "vagabond/runner-scaler" = {
      token = { length = 48, special = false }
    }
    # --- blackbox-exporter-external sends it as a header that Cloudflare's WAF
    #     skips bot challenges for; no specials because it lands in a header and
    #     a rule expression ---
    "blackbox-exporter-external" = {
      probe_token = { length = 48, special = false }
    }
    # --- ovoo's HMAC key for remote-exec WebSocket tickets ---
    "ovoo" = {
      ticket_secret = { length = 64, special = false }
    }
  }
}

inputs = {
  passwords = local.password_requests
}
