output "url" {
  description = "Public entry point of the app, on the hub firewall."
  value       = "http://${data.azurerm_public_ip.firewall.ip_address}:8080"
}

output "resource_group" {
  value = azurerm_resource_group.this.name
}

output "cluster" {
  value = azurerm_kubernetes_cluster.this.name
}
