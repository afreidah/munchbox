# infrastructure/terragrunt/

All Munchbox infrastructure (Vault config, ACLs, DNS, secrets, VM
provisioning, Pi-hole, OAuth2-Proxy, etc.) managed declaratively via
terragrunt-wrapped terraform.

> **Style guide:** [STYLE_GUIDE.md](./STYLE_GUIDE.md) -- module layout,
> leaf composition rules, comment forms, testing standards. Self-contained;
> nothing else in the repo is authoritative for terraform/terragrunt style.

<div align="center">

<img src="../../assets/pug-terragrunt.png" alt="terragrunt" width="400">

</div>

---

## Layout

```
infrastructure/terragrunt/
+-- root.hcl                    # Shared static values, the checkov hook, remote_state
+-- _catalogs/                  # Lists several env_helpers iterate over (repositories)
+-- _env_helpers/               # One per module; per-leaf config, wired to module inputs
+-- modules/                    # Reusable terraform modules (one concern per module)
+-- cluster/                    # Provider-agnostic leaves (consul-acls, nomad-acls, vault-config, vault-secrets, secrets)
+-- dns/                        # Pihole + Cloudflare records
+-- data/                       # Postgres databases and roles
+-- apps/                       # Per-application leaves
+-- oci/                        # OCI per-node + per-service leaves
+-- proxmox/                    # Proxmox cluster + per-VM leaves
+-- ibm/                        # IBM Cloud leaves
```

Every leaf is **exactly two `include` blocks** -- `root` + the module's
env_helper. Anything you'd write into the leaf (dependencies, locals,
inputs, generate blocks) goes in the env_helper instead.

---

## Anatomy of a module

```
modules/<name>/
+-- versions.tf       # required_providers; honest deps only
+-- providers.tf      # provider {} configs (when the module needs aliases or auth wiring)
+-- variables.tf      # All inputs; sensitive ones marked sensitive=true
+-- main.tf           # Resources; box-section headers per logical group
+-- outputs.tf        # Outputs other leaves/modules may depend on
+-- Makefile          # `include ../_common.mk`
+-- tests/
    +-- default.tftest.hcl   # mock_provider + plan-only assertions
```

`_common.mk` provides the standard target set: `fmt`, `validate`, `lint`
(tflint), `trivy`, `checkov`, `test` (`terraform test`), and `verify`
(all of the above). `make verify` is the gate every module change has to
clear.

---

## Anatomy of a leaf

A leaf is the **invocation site** for a module on a specific target. Two
`include` blocks; no other content:

```hcl
# -----------------------------------------------------------------------------
# PI-HOLE CONFIG LEAF
# -----------------------------------------------------------------------------

include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "pihole-config" {
  path   = "${get_repo_root()}/infrastructure/terragrunt/_env_helpers/pihole-config.hcl"
  expose = true
}
```

If you find yourself wanting to add `dependency {}`, `locals {}`, `inputs
{}`, or `generate {}` to a leaf -- it belongs in the env_helper. Single
exception: a per-leaf path-keyed lookup (see #"Path-keyed config" in the
style guide), which is still in the env_helper, just with a `basename(
get_terragrunt_dir())` switch.

---

## Anatomy of an env_helper

One env_helper per module. Pulls statics from `root.hcl`, secrets from
env vars, and wires them into the module's `inputs`:

```hcl
terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules//<name>"
}

locals {
  root = read_terragrunt_config(find_in_parent_folders("root.hcl"))
}

inputs = {
  some_static = local.root.locals.some_static
  some_secret = get_env("TF_VAR_some_secret", "")
}
```

If multiple leaves share the same module (e.g. `dns/pihole/consul/green`
and `dns/pihole/consul/logan`), the env_helper switches inside based on
`basename(get_terragrunt_dir())` -- the leaf dir name is the routing key.
Per-leaf config goes into a path-keyed map in that env_helper.

A list several env_helpers act on lives in `_catalogs/`. For example,
`_catalogs/repositories.hcl` has one entry per repository, and the token
renewer, runner scaler, GitHub secrets and Forgejo secrets all read it.

---

## root.hcl

Static values that two or more env_helpers read and that rarely change.
Sections:

- **Path parsing** -- `node_name` / `provider_type` derived from the leaf's
  directory; env_helpers key off these.
- **Network CIDRs, WireGuard, SSH** -- shared across every leaf that needs
  to reason about the cluster topology.
- **Provider-specific defaults** -- `aws_defaults`, `oci_defaults`,
  `gcp_defaults`, `proxmox_defaults`.
- **Cloudflare** -- account and tunnel ids, `cloudflare_zones`.
- **s3-orchestrator** -- the artifacts bucket and `edge_backends`.
- **`nodes`, `pihole_nodes`** -- name -> address for every machine.
- **`web_services`** -- the source of truth for service DNS.
- **`remote_state`** -- Consul backend at
  `terraform/munchbox/<leaf path>`. Each leaf has isolated state.

---

## Common ops

From a leaf dir:

```bash
source munchbox-env.sh           # ALWAYS first -- exports TF_VAR_*, vault creds, etc.
cd infrastructure/terragrunt/<leaf>
terragrunt init                  # cached unless backend changed
terragrunt plan
terragrunt apply
terragrunt destroy               # state-only when env_helper guards against missing inputs
```

From a module dir:

```bash
make verify     # fmt + validate + lint + test (the standard gate)
make test       # terraform test only (plan-only assertions)
make trivy      # ad-hoc IaC misconfig scan
make checkov    # ad-hoc compliance scan
make clean      # rm .terraform/ + lockfile
```

State migrations between modules / resource renames:

```bash
terragrunt state mv <old> <new>
terragrunt state replace-provider <old/provider> <new/provider>
terragrunt import '<resource>.<name>' '<id>'
```

---

## Adding a new module

1. `mkdir modules/<name>/{tests}` plus `versions.tf` + `main.tf` +
   `variables.tf` + `outputs.tf` + `Makefile` (one-liner including
   `_common.mk`).
2. Declare only the providers you actually use in `versions.tf`. Do not
   list every third-party provider "to be safe" -- that's an issue tracked
   in #122 history.
3. Write a `tests/default.tftest.hcl` using `mock_provider` for every
   provider the module references, with `command = plan` only (see
   STYLE_GUIDE #8).
4. Run `make verify` from the module dir until clean.
5. Add `_env_helpers/<name>.hcl` that sources the module and wires inputs.
6. Add a leaf under `global/`, `oci/`, etc. -- two `include` blocks, that's
   it.

---

## Adding a new Proxmox VM

1. Add its address to `nodes` in `root.hcl`.
2. Add the VM to `proxmox_vms` in `_env_helpers/proxmox-cluster.hcl`, keyed
   by hostname, with target_node / vmid / memory / cores / disk / cloud_init.
3. Create the leaf `proxmox/vms/<hostname>/` (two `include` blocks) and
   apply it:
   ```bash
   cd proxmox/vms/<hostname> && terragrunt apply
   ```
4. The Proxmox provider handles the actual VM creation; cinc-client
   converges it on first boot.

---

## Adding a per-host leaf (Pi-hole-consul shape)

When one module serves multiple hosts with different inputs, the env_helper
becomes a switch instead of a pass-through:

1. Create the per-host leaf dirs: `<area>/<module>/<host1>/`,
   `<area>/<module>/<host2>/`. Each is the same two-include skeleton.
2. Add a config map to the env_helper, keyed by the leaf dir name:
   ```hcl
   <module>_configs = {
     host1 = { ... }
     host2 = { ... }
   }
   ```
3. In the env_helper, `basename(get_terragrunt_dir())` selects the slice.
4. If file CONTENT differs per leaf, use `templatefile()` referencing a
   shared `_templates/` dir alongside the leaves.

---

## State management

State lives in Consul at:

```
terraform/munchbox/<leaf path>
```

Where `<leaf path>` is the leaf's directory relative to root.hcl, e.g.
`cluster/vault-config`. Each leaf has isolated state; destroying one doesn't
touch another. Locking is enabled.

State holds secrets, so reading it takes a Consul token that grants
`terraform/`; the agents' default token is denied. `munchbox-env.sh` sets one.
CI's validate job reads no state: it sets `MUNCHBOX_STATE_PREFIX` to an empty
path, and dependencies resolve to their `mock_outputs`.

---

## Provider override (Pi-hole)

`infrastructure/providers/terraform-provider-pihole/` is a git submodule
with a local-fork build of `ryanwholey/pihole` that speaks the Pi-hole v6
REST API. Wired in via `~/.terraformrc`:

```
provider_installation {
  dev_overrides {
    "ryanwholey/pihole" = "/home/<user>/tools/munchbox/infrastructure/providers/terraform-provider-pihole"
  }
  direct {}
}
```

Used only by `modules/pihole-dns`. Issue #123 tracks consolidating onto
`dklesev/pihole` so this can be retired.

---

## Related

- [STYLE_GUIDE.md](./STYLE_GUIDE.md) -- terragrunt/terraform coding
  conventions, comment forms, testing standards.
- [modules/README.md](./modules/README.md) -- per-module catalog + the
  bootstrap module documentation.
- [Top-level CLAUDE.md](../../CLAUDE.md) -- repo-wide conventions.
- [Munchbox kanban](https://github.com/users/afreidah/projects/4) -- open
  terragrunt work tracked in Project #4.
