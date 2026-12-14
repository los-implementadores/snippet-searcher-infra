module "node" {
  source   = "./modules/swarm-node"
  for_each = var.environments

  environment            = each.key
  location               = var.location
  address_space          = each.value.address_space
  vm_size                = each.value.vm_size
  os_disk_size_gb        = each.value.os_disk_size_gb
  swap_size_gb           = each.value.swap_size_gb
  dns_label              = each.value.dns_label
  auto_shutdown_time     = each.value.auto_shutdown_time
  auto_start_time        = each.value.auto_start_time
  auto_shutdown_timezone = var.auto_shutdown_timezone
  admin_username         = var.admin_username
  admin_ssh_public_keys  = var.admin_ssh_public_keys
  deploy_ssh_public_key  = var.deploy_ssh_public_key
  ssh_source_prefixes    = var.ssh_source_prefixes

  tags = {
    project    = "snippet-searcher"
    managed_by = "terraform"
  }
}
