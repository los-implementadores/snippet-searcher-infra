# One environment: its own resource group, network, firewall, public IP and a VM that boots as a
# single-node Docker Swarm manager. Deleting the resource group deletes the whole environment.

locals {
  name = "snippet-searcher-${var.environment}"
  tags = merge(var.tags, { environment = var.environment })

  subnet_prefix = cidrsubnet(var.address_space, 8, 1)
  # Fixed private IP, so cloud-init knows the address Swarm advertises before the VM exists.
  private_ip = cidrhost(local.subnet_prefix, 10)
}

resource "azurerm_resource_group" "this" {
  name     = local.name
  location = var.location
  tags     = local.tags
}

resource "azurerm_virtual_network" "this" {
  name                = "${local.name}-vnet"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  address_space       = [var.address_space]
  tags                = local.tags
}

resource "azurerm_subnet" "swarm" {
  name                 = "swarm"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.subnet_prefix]
}

# Only SSH, HTTP and HTTPS come in from the Internet: nginx is the single entry point, and the
# services, databases, Redis and the asset-service are reachable only inside the Swarm. Azure's
# default rules already allow traffic inside the virtual network, so the Swarm ports (2377, 7946
# and 4789) work if workers are added to this subnet later, and stay closed to the Internet.
resource "azurerm_network_security_group" "this" {
  name                = "${local.name}-nsg"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags

  security_rule {
    name                       = "allow-ssh"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefixes    = var.ssh_source_prefixes
    destination_address_prefix = "*"
  }

  # Also needed by Let's Encrypt's HTTP-01 challenge; nginx redirects the rest to HTTPS.
  security_rule {
    name                       = "allow-http"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "allow-https"
    priority                   = 120
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "Internet"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "swarm" {
  subnet_id                 = azurerm_subnet.swarm.id
  network_security_group_id = azurerm_network_security_group.this.id
}

# Static, so the address (and the DNS record pointing at it) survives stopping the VM.
resource "azurerm_public_ip" "this" {
  name                = "${local.name}-ip"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  allocation_method   = "Static"
  sku                 = "Standard"
  domain_name_label   = var.dns_label
  tags                = local.tags
}

resource "azurerm_network_interface" "this" {
  name                = "${local.name}-nic"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags

  ip_configuration {
    name                          = "primary"
    subnet_id                     = azurerm_subnet.swarm.id
    private_ip_address_allocation = "Static"
    private_ip_address            = local.private_ip
    public_ip_address_id          = azurerm_public_ip.this.id
  }
}

resource "azurerm_linux_virtual_machine" "this" {
  name                            = local.name
  resource_group_name             = azurerm_resource_group.this.name
  location                        = azurerm_resource_group.this.location
  size                            = var.vm_size
  admin_username                  = var.admin_username
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.this.id]
  tags                            = local.tags

  dynamic "admin_ssh_key" {
    for_each = toset(var.admin_ssh_public_keys)
    content {
      username   = var.admin_username
      public_key = admin_ssh_key.value
    }
  }

  os_disk {
    name                 = "${local.name}-os"
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = var.os_disk_size_gb
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  custom_data = base64encode(templatefile("${path.module}/cloud-init.yaml.tftpl", {
    environment           = var.environment
    admin_username        = var.admin_username
    deploy_ssh_public_key = trimspace(var.deploy_ssh_public_key)
    private_ip            = local.private_ip
    swap_size_gb          = var.swap_size_gb
  }))

  # Serial console and boot screenshots in the portal, for when SSH stops answering.
  boot_diagnostics {}

  lifecycle {
    # cloud-init runs only on the first boot, and changing custom_data would replace the VM and
    # its disk, with the databases on it. A change to cloud-init applies to new VMs only.
    ignore_changes = [custom_data]
  }
}

# Stopping the VM at night saves credits. Azure deallocates it; the static IP stays.
resource "azurerm_dev_test_global_vm_shutdown_schedule" "this" {
  count = var.auto_shutdown_time == null ? 0 : 1

  virtual_machine_id    = azurerm_linux_virtual_machine.this.id
  location              = azurerm_resource_group.this.location
  enabled               = true
  daily_recurrence_time = var.auto_shutdown_time
  timezone              = var.auto_shutdown_timezone
  tags                  = local.tags

  notification_settings {
    enabled = false
  }
}
