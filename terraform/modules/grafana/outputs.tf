output "grafana_endpoint" { value = azurerm_dashboard_grafana.grafana.endpoint }
output "grafana_identity_principal_id" { value = azurerm_dashboard_grafana.grafana.identity[0].principal_id }