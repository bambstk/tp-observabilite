# Azure Monitor Workspace (génère DCE + DCR automatiquement)
resource "azurerm_monitor_workspace" "amw" {
  name                = "amw-monitoring-${var.owner}-dvlp"
  resource_group_name = var.resource_group_name
  location            = var.location
}

# VM Prometheus
resource "azurerm_linux_virtual_machine" "prometheus_vm" {
  name                = "vm-prometheus-${var.owner}-dvlp"
  resource_group_name = var.resource_group_name
  location            = var.location
  size                = "Standard_D2s_v3"
  admin_username      = "azureuser"

  identity {
    type = "SystemAssigned"
  }

  admin_ssh_key {
    username   = "azureuser"
    public_key = file("~/.ssh/id_rsa.pub")
  }

  network_interface_ids = [var.network_interface_id]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "0001-com-ubuntu-server-jammy"
    sku       = "22_04-lts"
    version   = "latest"
  }

  custom_data = base64encode(<<-EOF
    #!/bin/bash
    apt-get update
    apt-get install -y wget
    useradd --no-create-home --shell /bin/false prometheus
    wget https://github.com/prometheus/prometheus/releases/download/v3.12.0/prometheus-3.12.0.linux-amd64.tar.gz
    tar xvf prometheus-3.12.0.linux-amd64.tar.gz
    cp prometheus-3.12.0.linux-amd64/prometheus /usr/local/bin/
    mkdir -p /etc/prometheus
  EOF
  )

  depends_on = [azurerm_monitor_workspace.amw]
}

# Rôles RBAC
# resource "azurerm_role_assignment" "prometheus_publisher" {
#   scope                = azurerm_monitor_workspace.amw.default_data_collection_rule_id
#   role_definition_name = "Monitoring Metrics Publisher"
#   principal_id         = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id
# }

# resource "azurerm_role_assignment" "prometheus_dce_reader" {
#   scope                = azurerm_monitor_workspace.amw.default_data_collection_endpoint_id
#   role_definition_name = "Monitoring Reader"
#   principal_id         = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id
# }

# resource "azurerm_role_assignment" "prometheus_dcr_reader" {
#   scope                = azurerm_monitor_workspace.amw.default_data_collection_rule_id
#   role_definition_name = "Monitoring Reader"
#   principal_id         = azurerm_linux_virtual_machine.prometheus_vm.identity[0].principal_id
# }