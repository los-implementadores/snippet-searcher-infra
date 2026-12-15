variable "alert_emails" {
  description = "Who gets an email when an alert opens or closes."
  type        = list(string)

  validation {
    condition     = length(var.alert_emails) > 0
    error_message = "Set at least one address in alert_emails, or nobody hears about the alerts."
  }
}
