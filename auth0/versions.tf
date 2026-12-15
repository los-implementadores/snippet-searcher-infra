terraform {
  required_version = ">= 1.6"

  required_providers {
    auth0 = {
      source  = "auth0/auth0"
      version = "~> 1.0"
    }
  }
}

# Credentials come from the environment (see README): AUTH0_DOMAIN, the prod tenant's domain, and
# AUTH0_API_TOKEN, a Management API token of that tenant. None of them is in this repo.
provider "auth0" {}
