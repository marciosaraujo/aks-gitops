# A spoke: one VNet peered to the hub, with its subnets, NSGs and default route.

terraform {
  required_providers {
    azurerm = {
      source = "hashicorp/azurerm"
    }
  }
}

locals {
  routed    = { for name, s in var.subnets : name => s if s.default_route }
  hub_parts = provider::azurerm::parse_resource_id(var.hub_vnet_id)

  # Subnets with an allowlist get its rules plus a final deny. The others keep Azure's
  # defaults, which already block the internet and accept the VNet and health probes.
  rules = merge([
    for subnet, s in var.subnets : s.allow_inbound == null ? {} : merge(
      { for i, name in sort(keys(s.allow_inbound)) : "${subnet}/allow-${name}" => {
        subnet   = subnet
        name     = "allow-${name}"
        priority = 100 + i * 10
        access   = "Allow"
        protocol = "Tcp"
        source   = s.allow_inbound[name].source
        port     = s.allow_inbound[name].port
      } },
      { "${subnet}/deny-all" = {
        subnet   = subnet
        name     = "deny-all"
        priority = 4096
        access   = "Deny"
        protocol = "*"
        source   = "*"
        port     = "*"
      } }
    )
  ]...)
}

resource "azurerm_virtual_network" "this" {
  name                = "vnet-${var.name}"
  resource_group_name = var.resource_group_name
  location            = var.location
  address_space       = [var.cidr]
}

resource "azurerm_virtual_network_peering" "from_hub" {
  name                      = "hub-to-${var.name}"
  resource_group_name       = local.hub_parts.resource_group_name
  virtual_network_name      = local.hub_parts.resource_name
  remote_virtual_network_id = azurerm_virtual_network.this.id
}

resource "azurerm_virtual_network_peering" "to_hub" {
  name                      = "${var.name}-to-hub"
  resource_group_name       = var.resource_group_name
  virtual_network_name      = azurerm_virtual_network.this.name
  remote_virtual_network_id = var.hub_vnet_id
  allow_forwarded_traffic   = true
}

resource "azurerm_subnet" "this" {
  for_each = var.subnets

  name                              = "snet-${each.key}"
  resource_group_name               = var.resource_group_name
  virtual_network_name              = azurerm_virtual_network.this.name
  address_prefixes                  = [each.value.cidr]
  default_outbound_access_enabled   = false
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled" # otherwise NSG rules skip private endpoints

  dynamic "delegation" {
    for_each = each.value.delegation[*]
    content {
      name = "delegation"
      service_delegation {
        name    = delegation.value
        actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
      }
    }
  }
}

resource "azurerm_route_table" "this" {
  name                          = "rt-${var.name}"
  resource_group_name           = var.resource_group_name
  location                      = var.location
  bgp_route_propagation_enabled = false
}

resource "azurerm_route" "default" {
  name                   = "default-via-firewall"
  resource_group_name    = var.resource_group_name
  route_table_name       = azurerm_route_table.this.name
  address_prefix         = "0.0.0.0/0"
  next_hop_type          = "VirtualAppliance"
  next_hop_in_ip_address = var.firewall_private_ip
}

resource "azurerm_subnet_route_table_association" "this" {
  for_each = local.routed

  subnet_id      = azurerm_subnet.this[each.key].id
  route_table_id = azurerm_route_table.this.id
}

resource "azurerm_network_security_group" "this" {
  for_each = var.subnets

  name                = "nsg-${var.name}-${each.key}"
  resource_group_name = var.resource_group_name
  location            = var.location
}

resource "azurerm_network_security_rule" "this" {
  for_each = local.rules

  name                        = each.value.name
  resource_group_name         = var.resource_group_name
  network_security_group_name = azurerm_network_security_group.this[each.value.subnet].name
  direction                   = "Inbound"
  priority                    = each.value.priority
  access                      = each.value.access
  protocol                    = each.value.protocol
  source_address_prefix       = each.value.source
  source_port_range           = "*"
  destination_address_prefix  = "*"
  destination_port_range      = each.value.port
}

resource "azurerm_subnet_network_security_group_association" "this" {
  for_each = var.subnets

  subnet_id                 = azurerm_subnet.this[each.key].id
  network_security_group_id = azurerm_network_security_group.this[each.key].id
}
