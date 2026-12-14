variable "environments" {
  description = "One VM per environment. Remove one to create only the other."
  type = map(object({
    address_space      = string
    vm_size            = optional(string, "Standard_B2s")
    os_disk_size_gb    = optional(number, 64)
    swap_size_gb       = optional(number, 2)
    dns_label          = optional(string)
    auto_shutdown_time = optional(string)
    auto_start_time    = optional(string)
  }))

  default = {
    dev = {
      address_space      = "10.10.0.0/16"
      auto_shutdown_time = "0200"
      auto_start_time    = "0800"
    }
    prod = {
      address_space = "10.20.0.0/16"
    }
  }

  validation {
    condition     = alltrue([for name in keys(var.environments) : contains(["dev", "prod"], name)])
    error_message = "The environments are dev and prod, the same as the image tags."
  }

  validation {
    condition = alltrue([
      for env in values(var.environments) :
      env.auto_shutdown_time == null || can(regex("^([01][0-9]|2[0-3])[0-5][0-9]$", env.auto_shutdown_time))
    ])
    error_message = "auto_shutdown_time is HHMM, for example 0200."
  }

  validation {
    condition = alltrue([
      for env in values(var.environments) :
      env.auto_start_time == null || can(regex("^([01][0-9]|2[0-3])[0-5][0-9]$", env.auto_start_time))
    ])
    error_message = "auto_start_time is HHMM in Argentina, for example 0800."
  }
}

variable "location" {
  description = "Azure region. Azure for Students may allow only some regions."
  type        = string
  default     = "eastus2"
}

variable "admin_username" {
  description = "Admin user of every VM."
  type        = string
  default     = "azureuser"
}

variable "admin_ssh_public_keys" {
  description = "Public SSH keys (the content of each .pub) of everyone who logs in to the VMs."
  type        = list(string)

  validation {
    condition     = length(var.admin_ssh_public_keys) > 0
    error_message = "At least one public key: the VMs accept no passwords."
  }
}

variable "deploy_ssh_public_key" {
  description = "Public key of the CI deploy job. Empty: no deploy user."
  type        = string
  default     = ""
}

variable "ssh_source_prefixes" {
  description = "CIDRs allowed to reach port 22. Open by default: GitHub's runners have no fixed IPs."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "auto_shutdown_timezone" {
  description = "Windows time zone id for auto_shutdown_time."
  type        = string
  default     = "Argentina Standard Time"
}
