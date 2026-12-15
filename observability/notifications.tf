# Every issue of the prod policy, when it opens and when it closes, goes by email to the team.

resource "newrelic_notification_destination" "team" {
  name = "Snippet Searcher · equipo"
  type = "EMAIL"

  property {
    key   = "email"
    value = join(",", var.alert_emails)
  }
}

resource "newrelic_notification_channel" "team_email" {
  name           = "Snippet Searcher · mail del equipo"
  type           = "EMAIL"
  product        = "IINT"
  destination_id = newrelic_notification_destination.team.id

  property {
    key   = "subject"
    value = "[${local.environment}] {{issueTitle}}"
  }
}

resource "newrelic_workflow" "prod" {
  name                  = "Snippet Searcher · ${local.environment}"
  muting_rules_handling = "NOTIFY_ALL_ISSUES"

  issues_filter {
    name = "Policy de ${local.environment}"
    type = "FILTER"

    predicate {
      attribute = "labels.policyIds"
      operator  = "EXACTLY_MATCHES"
      values    = [newrelic_alert_policy.prod.id]
    }
  }

  destination {
    channel_id            = newrelic_notification_channel.team_email.id
    notification_triggers = ["ACTIVATED", "CLOSED"]
  }
}
