variable "environment" {
  description = "Environment name (dev or prod). Goes into every resource name and tag."
  type        = string
}

variable "location" {
  description = "Azure region."
  type        = string
}

variable "address_space" {
  description = "Address space of the environment's virtual network, e.g. 10.10.0.0/16."
  type        = string
}

variable "vm_size" {
  description = "Azure VM size."
  type        = string
}

variable "os_disk_size_gb" {
  description = "OS disk size. Docker images and volumes (Postgres, Redis, Azurite) live here."
  type        = number
}

variable "swap_size_gb" {
  description = "Swap file size, a safety margin for the JVMs and databases on a small VM."
  type        = number
}

variable "admin_username" {
  description = "Admin user, created by Azure. It can use sudo and Docker."
  type        = string
}

variable "admin_ssh_public_keys" {
  description = "Public SSH keys allowed to log in as the admin user, one per team member."
  type        = list(string)
}

variable "deploy_ssh_public_key" {
  description = "Public key of the CI deploy job. Empty: no deploy user is created."
  type        = string
}

variable "ssh_source_prefixes" {
  description = "CIDRs allowed to reach port 22."
  type        = list(string)
}

variable "dns_label" {
  description = "Optional label for <label>.<region>.cloudapp.azure.com. Null: no Azure DNS name."
  type        = string
  default     = null
}

variable "auto_shutdown_time" {
  description = "Optional daily shutdown time, HHMM in auto_shutdown_timezone. Null: never."
  type        = string
  default     = null
}

variable "auto_shutdown_timezone" {
  description = "Windows time zone id for auto_shutdown_time."
  type        = string
}

variable "auto_start_time" {
  description = "Optional daily start time, HHMM in America/Argentina/Buenos_Aires. Null: disabled."
  type        = string
  default     = null
}

variable "tags" {
  description = "Tags added to every resource."
  type        = map(string)
  default     = {}
}
