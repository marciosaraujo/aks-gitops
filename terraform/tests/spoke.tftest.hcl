mock_provider "azurerm" {
  source = "./tests/mocks"
}

run "routes_and_protects_every_subnet" {
  command = apply

  module {
    source = "./modules/spoke"
  }

  variables {
    name                = "test"
    resource_group_name = "rg"
    location            = "eastus2"
    cidr                = "10.9.0.0/24"
    hub_vnet_id         = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-hub/providers/Microsoft.Network/virtualNetworks/vnet-hub"
    firewall_private_ip = "10.0.0.4"
    subnets = {
      open   = { cidr = "10.9.0.0/26" }
      routed = { cidr = "10.9.0.64/26", default_route = true }
      closed = {
        cidr = "10.9.0.128/26"
        allow_inbound = {
          a = { source = "10.0.0.0/26", port = "443" }
          b = { source = "AzureLoadBalancer", port = "443" }
        }
      }
    }
  }

  assert {
    condition     = azurerm_route.default.address_prefix == "0.0.0.0/0" && azurerm_route.default.next_hop_type == "VirtualAppliance" && azurerm_route.default.next_hop_in_ip_address == "10.0.0.4"
    error_message = "The default route must point to the firewall."
  }

  assert {
    condition     = keys(azurerm_subnet_route_table_association.this) == ["routed"]
    error_message = "Only subnets that ask for it get the default route."
  }

  assert {
    condition     = length(azurerm_subnet_network_security_group_association.this) == 3 && alltrue([for s in azurerm_subnet.this : !s.default_outbound_access_enabled])
    error_message = "Every subnet needs an NSG and no default outbound access."
  }

  assert {
    condition     = keys(azurerm_network_security_rule.this) == ["closed/allow-a", "closed/allow-b", "closed/deny-all"]
    error_message = "An allowlist must create its rules and end with a deny, and touch no other subnet."
  }

  assert {
    condition     = azurerm_network_security_rule.this["closed/deny-all"].access == "Deny" && length(distinct([for r in azurerm_network_security_rule.this : r.priority])) == 3
    error_message = "Rule priorities must be unique and the last rule must deny."
  }

  assert {
    condition     = azurerm_virtual_network_peering.from_hub.resource_group_name == "rg-hub" && azurerm_virtual_network_peering.from_hub.virtual_network_name == "vnet-hub"
    error_message = "The hub side of the peering must be created in the hub."
  }
}
