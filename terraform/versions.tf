terraform {
  required_version = ">= 1.6"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # The state is local until the team shares it. To share it, create a storage account once and
  # uncomment this (see README, "Estado compartido"):
  #
  # backend "azurerm" {
  #   resource_group_name  = "snippet-searcher-tfstate"
  #   storage_account_name = "<unique name>"
  #   container_name       = "tfstate"
  #   key                  = "snippet-searcher.tfstate"
  # }
}

# Credentials come from `az login`; the subscription from ARM_SUBSCRIPTION_ID.
provider "azurerm" {
  features {}
}
