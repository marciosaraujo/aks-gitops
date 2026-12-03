output "vnet_id" {
  value = azurerm_virtual_network.this.id
}

output "subnet_ids" {
  value = { for name, s in azurerm_subnet.this : name => s.id }

  # Whoever uses a subnet must wait until it is routed, peered and protected.
  depends_on = [
    azurerm_network_security_rule.this,
    azurerm_route.default,
    azurerm_subnet_network_security_group_association.this,
    azurerm_subnet_route_table_association.this,
    azurerm_virtual_network_peering.from_hub,
    azurerm_virtual_network_peering.to_hub,
  ]
}

output "routed_subnets" {
  description = "Subnets whose internet traffic is forced through the firewall."
  value       = keys(local.routed)
}
