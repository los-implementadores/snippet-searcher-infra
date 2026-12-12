output "nodes" {
  description = "Per environment: public IP, DNS name, private IP, SSH command and resource group."
  value = {
    for env, node in module.node : env => {
      public_ip      = node.public_ip
      fqdn           = node.fqdn
      private_ip     = node.private_ip
      ssh            = node.ssh
      resource_group = node.resource_group
    }
  }
}
