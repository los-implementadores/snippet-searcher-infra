output "prod_env" {
  description = "The Auth0 lines that change in prod's environment: stack/env/prod.env and /etc/snippet-searcher/prod.env on the VM."
  value       = <<-EOT
    AUTH_AUDIENCE=${auth0_resource_server.api.identifier}
    AUTH0_SPA_CLIENT_ID=${auth0_client.ui.client_id}
    AUTH0_CONNECTIONS=${auth0_connection.users.name}
  EOT
}
