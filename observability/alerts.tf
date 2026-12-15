# Alerts for prod only. dev turns off every night (see ../terraform), so "service down" would go
# off every day.

locals {
  environment = "prod"

  # Each service's New Relic app name, as the stack sets it (NEW_RELIC_APP_NAME).
  apps = [
    for service in ["snippets", "printscript", "permissions", "asset-service"] :
    "${service}-${local.environment}"
  ]
  app_list = join(", ", [for app in local.apps : "'${app}'"])
}

resource "newrelic_alert_policy" "prod" {
  name = "Snippet Searcher · ${local.environment}"
  # One issue per condition and service: two services down are two emails, not one.
  incident_preference = "PER_CONDITION_AND_TARGET"
}

# Swarm runs a health check every 15 s and the agent records each one as a transaction, so a
# service that is up sends about 4 a minute even with no users. One that is down sends nothing at
# all, not a 0: what opens the incident is the lost signal, not the threshold.
resource "newrelic_nrql_alert_condition" "service_down" {
  policy_id   = newrelic_alert_policy.prod.id
  type        = "static"
  name        = "Servicio caído"
  description = "The service stopped reporting for 5 minutes: it crashed, keeps restarting or its VM is off."

  nrql {
    query = "SELECT count(*) FROM Transaction WHERE appName IN (${local.app_list}) FACET appName"
  }

  critical {
    operator              = "below"
    threshold             = 1
    threshold_duration    = 300
    threshold_occurrences = "all"
  }

  aggregation_window = 60
  aggregation_method = "event_flow"
  aggregation_delay  = 120
  fill_option        = "none"

  expiration_duration            = 300
  open_violation_on_expiration   = true
  close_violations_on_expiration = false
}

# 5xx only: TransactionError also counts the 401 and 403 of users without a session. A readiness
# check that answers 503 (its database is down) counts here too, 20 times in 5 minutes.
resource "newrelic_nrql_alert_condition" "server_errors" {
  policy_id   = newrelic_alert_policy.prod.id
  type        = "static"
  name        = "Errores 5xx"
  description = "More than 3 responses with a 5xx status in 5 minutes."

  nrql {
    query = "SELECT count(*) FROM Transaction WHERE appName IN (${local.app_list}) AND `http.statusCode` >= 500 FACET appName"
  }

  critical {
    operator              = "above"
    threshold             = 3
    threshold_duration    = 300
    threshold_occurrences = "at_least_once"
  }

  aggregation_window = 300
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

# Covers what has no HTTP status: an event that went to the dead letter stream, a service that
# can't reach another one, an error in a background job.
resource "newrelic_nrql_alert_condition" "error_logs" {
  policy_id   = newrelic_alert_policy.prod.id
  type        = "static"
  name        = "Logs de error"
  description = "A service logged at ERROR."

  nrql {
    query = "SELECT count(*) FROM Log WHERE `entity.name` IN (${local.app_list}) AND level = 'ERROR' FACET `entity.name`"
  }

  critical {
    operator              = "above"
    threshold             = 0
    threshold_duration    = 300
    threshold_occurrences = "at_least_once"
  }

  aggregation_window = 300
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}

# Over 5-minute windows: with little traffic, a 1-minute window holds one or two requests and a
# single slow one would be its p95. The agent names the actuator endpoints (the health checks)
# after Spring's OperationHandler, not after their path.
resource "newrelic_nrql_alert_condition" "slow_requests" {
  policy_id   = newrelic_alert_policy.prod.id
  type        = "static"
  name        = "Requests lentos"
  description = "The p95 of the requests was over 2 seconds for 5 minutes. Health checks are left out."

  nrql {
    query = "SELECT percentile(duration, 95) FROM Transaction WHERE appName IN (${local.app_list}) AND name NOT LIKE '%OperationHandler%' FACET appName"
  }

  critical {
    operator              = "above"
    threshold             = 2
    threshold_duration    = 300
    threshold_occurrences = "at_least_once"
  }

  aggregation_window = 300
  aggregation_method = "event_flow"
  aggregation_delay  = 120
}
