# The dashboards are the JSON files next to this one, as New Relic exports them: edit the JSON (or
# edit in the UI and export it over the file) and apply.

resource "newrelic_one_dashboard_json" "prod" {
  json = file("${path.module}/newrelic-dashboard-prod.json")
}

resource "newrelic_one_dashboard_json" "dev" {
  json = file("${path.module}/newrelic-dashboard-dev.json")
}
