terraform {
  required_version = ">= 1.6"

  required_providers {
    newrelic = {
      source  = "newrelic/newrelic"
      version = "~> 3.0"
    }
  }
}

# Credentials come from the environment (see README): NEW_RELIC_API_KEY (a User key, NRAK-...),
# NEW_RELIC_ACCOUNT_ID and, for an EU account, NEW_RELIC_REGION=EU. None of them is in this repo.
provider "newrelic" {}
