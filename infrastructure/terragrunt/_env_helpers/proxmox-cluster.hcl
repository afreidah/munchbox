# -----------------------------------------------------------------------------
# PROXMOX CLUSTER ENV HELPER
# -----------------------------------------------------------------------------
#
# One on-prem Proxmox VM per leaf, so each can be applied independently. The
# leaf dir name is the VM's name and its key in proxmox_vms (below), so a new
# VM is a new directory under terragrunt/proxmox/vms/ and a new key here. Its
# address comes from root.locals.nodes.
#
# Author: Alex Freidah / Project: Munchbox
# -----------------------------------------------------------------------------

terraform {
  source = "${get_repo_root()}/infrastructure/terragrunt/modules/proxmox-cluster"
}

locals {
  root    = read_terragrunt_config(find_in_parent_folders("root.hcl"))
  vm_name = basename(get_terragrunt_dir())

  # --- the network half of every cloud-init block ---
  cloud_init_network = {
    ip         = "${local.root.locals.nodes[local.vm_name]}/24"
    gateway    = "192.168.68.1"
    nameserver = join(" ", values(local.root.locals.pihole_nodes))
  }

  # --- keyed by terragrunt dir name under terragrunt/proxmox/vms/ ---
  proxmox_vms = {
    "nomad-server-03" = {
      target_node = "fontana"
      vmid        = 172
      memory      = 2048
      cores       = 2
      disk_size   = "40G"
      existing    = true
    }

    "nomad-client-01" = {
      target_node = "fontana"
      vmid        = 180
      memory      = 13312
      balloon     = 10240
      cores       = 4
      disk_size   = "60G"
      existing    = true
    }

    "nomad-client-02" = {
      target_node = "mccoy"
      vmid        = 181
      memory      = 15360
      balloon     = 12288
      cores       = 4
      disk_size   = "40G"
      existing    = true
    }

    "nomad-client-03" = {
      target_node = "cabot"
      vmid        = 182
      memory      = 7168
      balloon     = 5120
      cores       = 4
      disk_size   = "40G"
      existing    = true
    }

    "nomad-client-04" = {
      target_node     = "rubirosa"
      vmid            = 183
      memory          = 28672
      balloon         = 24576
      cores           = 10
      disk_size       = "140G"
      gpu_passthrough = { pci_address = "0000:02:00.0" }
      cloud_init      = local.cloud_init_network
    }

    "nomad-client-05" = {
      target_node = "rubirosa"
      vmid        = 184
      memory      = 28672
      balloon     = 18432
      cores       = 10
      disk_size   = "40G"
      cloud_init  = local.cloud_init_network
    }

    "cinc-server" = {
      target_node = "rubirosa"
      vmid        = 185
      memory      = 4096
      cores       = 2
      disk_size   = "60G"
      cloud_init = merge(local.cloud_init_network, {
        sshkeys = local.root.locals.ssh_public_key
        # --- attaches the cloud-init CD-ROM the OS reads ipconfig0 / ciuser from ---
        storage = "local-lvm"
      })
    }
  }
}

inputs = {
  vms            = { (local.vm_name) = local.proxmox_vms[local.vm_name] }
  disk_storage   = local.root.locals.proxmox_defaults.disk_storage
  network_bridge = local.root.locals.proxmox_defaults.network_bridge
  template_name  = try(local.root.locals.proxmox_defaults.template_name, "debian-base")
}
