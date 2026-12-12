output "public_ip" {
  description = "Public IP. Point the environment's DNS record (DuckDNS) here."
  value       = azurerm_public_ip.this.ip_address
}

output "fqdn" {
  description = "Azure DNS name, if dns_label was set."
  value       = azurerm_public_ip.this.fqdn
}

output "private_ip" {
  description = "Private IP, the one Swarm advertises."
  value       = local.private_ip
}

output "ssh" {
  description = "Command to log in as the admin user."
  value       = "ssh ${var.admin_username}@${azurerm_public_ip.this.ip_address}"
}

output "resource_group" {
  description = "Resource group holding the whole environment."
  value       = azurerm_resource_group.this.name
}
