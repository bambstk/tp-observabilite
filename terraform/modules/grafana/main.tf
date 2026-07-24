resource "azurerm_dashboard_grafana" "grafana" {
  name                   = "grafana8${var.owner}8dvlp"
  resource_group_name    = var.resource_group_name
  location               = var.location
  grafana_major_version  = "12"

  identity {
    type = "SystemAssigned"
  }

  tags = var.tags
}

resource "azurerm_role_assignment" "grafana_monitoring_reader" {
  scope                = var.scope_for_monitoring_reader
  role_definition_name = "Monitoring Reader"
  principal_id         = azurerm_dashboard_grafana.grafana.identity[0].principal_id
}