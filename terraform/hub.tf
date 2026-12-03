# The hub belongs to another repository, https://github.com/marciosaraujo/azure-platform.
# This lab reads it and adds a spoke. It never changes what the hub already has.

locals {
  hub_resource_group = "rg-${var.hub_project}"
  location           = data.azurerm_virtual_network.hub.location # a spoke follows its hub
}

data "azurerm_virtual_network" "hub" {
  name                = "vnet-${var.hub_project}-hub"
  resource_group_name = local.hub_resource_group
}

data "azurerm_firewall" "hub" {
  name                = "afw-${var.hub_project}"
  resource_group_name = local.hub_resource_group
}

data "azurerm_public_ip" "firewall" {
  name                = "pip-${var.hub_project}-firewall-data"
  resource_group_name = local.hub_resource_group
}

data "azurerm_log_analytics_workspace" "hub" {
  name                = "log-${var.hub_project}"
  resource_group_name = local.hub_resource_group
}
