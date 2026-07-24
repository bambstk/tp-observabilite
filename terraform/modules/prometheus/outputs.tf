output "amw_id" { value = azurerm_monitor_workspace.amw.id }
output "dce_id" { value = azurerm_monitor_workspace.amw.default_data_collection_endpoint_id }
output "dcr_id" { value = azurerm_monitor_workspace.amw.default_data_collection_rule_id }
output "vm_principal_id" { value = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id }
output "vm_public_ip" {
  value = var.network_interface_id  # sera récupéré côté racine si besoin
}