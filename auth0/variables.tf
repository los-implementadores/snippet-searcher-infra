variable "app_url" {
  description = "Where prod's UI is served: Auth0 sends users back here after logging in and out."
  type        = string
  default     = "https://los-implementadores-prod.duckdns.org"
}
