# Logic Apps runs this schedule independently of the stopped VM. No stored client credentials.
locals {
  start_today = var.auto_start_time == null ? null : format("%sT%02d:%s:00Z",
    formatdate("YYYY-MM-DD", timeadd(timestamp(), tonumber(substr(var.auto_start_time, 0, 2)) >= 21 ? "21h" : "-3h")),
  (tonumber(substr(var.auto_start_time, 0, 2)) + 3) % 24, substr(var.auto_start_time, 2, 2))
  next_start = var.auto_start_time == null ? null : (
    timecmp(local.start_today, timeadd(timestamp(), "15m")) > 0
    ? local.start_today : timeadd(local.start_today, "24h")
  )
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
  start_time   = local.next_start
  schedule {
    at_these_hours   = [tonumber(substr(var.auto_start_time, 0, 2))]
    at_these_minutes = [tonumber(substr(var.auto_start_time, 2, 2))]
  }
  lifecycle { ignore_changes = [start_time] }
  depends_on = [azurerm_logic_app_action_custom.start]
}
