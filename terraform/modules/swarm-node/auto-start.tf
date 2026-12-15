# Logic Apps runs this schedule independently of the stopped VM. No stored client credentials.
#
# With a time zone, Logic Apps reads start_time as a local time, even with "Z": 08:00 ART written as
# 11:00Z became 11:00 ART, and the first start slipped a day. Today's midnight is before the first
# start that's due, read as UTC or as Argentina time, so the first run is the next one on schedule.
locals {
  start_from = "${formatdate("YYYY-MM-DD", timestamp())}T00:00:00Z"
}

resource "azurerm_logic_app_workflow" "start" {
  count               = var.auto_start_time == null ? 0 : 1
  name                = "${local.name}-start"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
  identity { type = "SystemAssigned" }
}

resource "azurerm_role_definition" "start" {
  count       = var.auto_start_time == null ? 0 : 1
  name        = "${local.name}-start-only"
  scope       = azurerm_resource_group.this.id
  description = "Start this environment's VM; cannot stop, delete, or change it."
  permissions {
    actions = ["Microsoft.Compute/virtualMachines/read", "Microsoft.Compute/virtualMachines/start/action"]
  }
  assignable_scopes = [azurerm_resource_group.this.id]
}

resource "azurerm_role_assignment" "start" {
  count                            = var.auto_start_time == null ? 0 : 1
  scope                            = azurerm_linux_virtual_machine.this.id
  role_definition_id               = azurerm_role_definition.start[0].role_definition_resource_id
  principal_id                     = azurerm_logic_app_workflow.start[0].identity[0].principal_id
  skip_service_principal_aad_check = true
}

resource "azurerm_logic_app_action_custom" "start" {
  count        = var.auto_start_time == null ? 0 : 1
  name         = "start-vm"
  logic_app_id = azurerm_logic_app_workflow.start[0].id
  body = jsonencode({
    type             = "Http"
    operationOptions = "DisableAsyncPattern"
    inputs = {
      method = "POST"
      uri    = "https://management.azure.com${azurerm_linux_virtual_machine.this.id}/start?api-version=2024-07-01"
      authentication = {
        type     = "ManagedServiceIdentity"
        audience = "https://management.azure.com/"
      }
    }
    runAfter = {}
  })
  depends_on = [azurerm_role_assignment.start]
}

resource "azurerm_logic_app_trigger_recurrence" "start" {
  count        = var.auto_start_time == null ? 0 : 1
  name         = "daily-start-argentina"
  logic_app_id = azurerm_logic_app_workflow.start[0].id
  frequency    = "Day"
  interval     = 1
  time_zone    = "Argentina Standard Time"
  start_time   = local.start_from
  schedule {
    at_these_hours   = [tonumber(substr(var.auto_start_time, 0, 2))]
    at_these_minutes = [tonumber(substr(var.auto_start_time, 2, 2))]
  }
  lifecycle { ignore_changes = [start_time] }
  depends_on = [azurerm_logic_app_action_custom.start]
}
