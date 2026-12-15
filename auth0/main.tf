# Prod in the same tenant as dev, but with its own API, UI application and users. With everything
# shared, a dev token was valid in prod, and a dev login opened prod without asking.
#
# Only prod's pieces are managed here: dev's API, application and connections were made by hand.

data "auth0_tenant" "this" {}

# By default Auth0 enables every existing connection on a new application: prod's UI would accept
# dev's users, and a dev login would open it. With this off, a new application starts with none and
# gets only the connections enabled for it explicitly. It only affects applications created from now on.
resource "auth0_tenant" "this" {
  flags {
    enable_client_connections = false
  }
}

# Its own identifier, so a token for dev's API (https://snippet-searcher/api) is rejected in prod.
resource "auth0_resource_server" "api" {
  name        = "Snippet Searcher API (prod)"
  identifier  = "https://snippet-searcher-prod/api"
  signing_alg = "RS256"

  # The UI is first party: no consent screen at login.
  skip_consent_for_verifiable_first_party_clients = true
}

# Prod's UI. Its client id is AUTH0_SPA_CLIENT_ID.
resource "auth0_client" "ui" {
  name                = "Snippet Searcher (prod)"
  app_type            = "spa"
  oidc_conformant     = true
  callbacks           = [var.app_url]
  allowed_logout_urls = [var.app_url]
  # For the silent login that renews the token without leaving the page.
  web_origins = [var.app_url]
  grant_types = ["authorization_code", "implicit", "refresh_token"]

  jwt_configuration {
    alg = "RS256"
  }

  # Created after the flag is off, so no connection is enabled for it on its own.
  depends_on = [auth0_tenant.this]
}

# A SPA can't keep a secret: it logs in with PKCE and no client authentication.
resource "auth0_client_credentials" "ui" {
  client_id             = auth0_client.ui.id
  authentication_method = "none"
}

# Prod's users, with email and password. Enabled only for prod's UI: a dev user can't log in to
# prod, and Auth0 doesn't reuse a login session in an application that doesn't have its connection.
resource "auth0_connection" "users" {
  name     = "snippet-searcher-prod"
  strategy = "auth0"

  options {
    password_policy        = "good"
    brute_force_protection = true
  }
}

resource "auth0_connection_clients" "users" {
  connection_id   = auth0_connection.users.id
  enabled_clients = [auth0_client.ui.id]
}

# Dev's users must not reach prod's UI.
data "auth0_connection" "dev_users" {
  name       = "Username-Password-Authentication"
  depends_on = [auth0_client.ui]
}

check "dev_users_cannot_log_in_to_prod" {
  assert {
    condition     = !contains(data.auth0_connection.dev_users.enabled_clients, auth0_client.ui.id)
    error_message = "Username-Password-Authentication (dev's users) is enabled for prod's UI: disable it in the application's Connections tab."
  }
}
