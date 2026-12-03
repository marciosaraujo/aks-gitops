locals {
  zones = ["1", "2", "3"]

  cidr       = "10.2.0.0/22" # the hub uses 10.0.0.0/22 and the VM spoke 10.1.0.0/22
  nodes_cidr = cidrsubnet(local.cidr, 2, 0)

  # Fixed, because both the firewall and the Kubernetes Gateway need to know it in advance.
  gateway_cidr = cidrsubnet(local.cidr, 6, 16)
  gateway_ip   = cidrhost(local.gateway_cidr, 4) # first address Azure does not reserve
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${var.project}"
  location = local.location
}

module "spoke" {
  source = "./modules/spoke"

  name                = var.project
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  cidr                = local.cidr
  hub_vnet_id         = data.azurerm_virtual_network.hub.id
  firewall_private_ip = data.azurerm_firewall.hub.ip_configuration[0].private_ip_address

  subnets = {
    nodes = {
      cidr          = local.nodes_cidr
      default_route = true
    }
    gateway = {
      cidr = local.gateway_cidr # holds only the internal load balancer address
    }
    api-server = {
      cidr       = cidrsubnet(local.cidr, 6, 17)
      delegation = "Microsoft.ContainerService/managedClusters"
    }
    private-endpoints = {
      cidr          = cidrsubnet(local.cidr, 6, 18)
      allow_inbound = { nodes = { source = local.nodes_cidr, port = "443" } }
    }
  }
}

# The hub's firewall policy accepts one rule group per workload, so each team owns its rules.
resource "azurerm_firewall_policy_rule_collection_group" "aks" {
  name               = var.project
  firewall_policy_id = data.azurerm_firewall.hub.firewall_policy_id
  priority           = 200 # the hub's own group uses 100

  nat_rule_collection {
    name     = "aks-inbound"
    priority = 100
    action   = "Dnat"

    rule {
      name                = "http-to-gateway"
      protocols           = ["TCP"]
      source_addresses    = var.allowed_cidrs
      destination_address = data.azurerm_public_ip.firewall.ip_address
      destination_ports   = ["8080"] # port 80 already goes to the VM lab
      translated_address  = local.gateway_ip
      translated_port     = "80"
    }
  }

  application_rule_collection {
    name     = "aks-outbound"
    priority = 200
    action   = "Allow"

    # Microsoft keeps this tag up to date with everything a cluster needs to run and upgrade.
    rule {
      name                  = "aks-platform"
      source_addresses      = [local.nodes_cidr]
      destination_fqdn_tags = ["AzureKubernetesService"]

      protocols {
        type = "Https"
        port = 443
      }
      protocols {
        type = "Http"
        port = 80
      }
    }

    rule {
      name             = "argo-cd"
      source_addresses = [local.nodes_cidr]
      destination_fqdns = [
        "github.com",
        "${local.location}.dp.kubernetesconfiguration.azure.com",
      ]

      protocols {
        type = "Https"
        port = 443
      }
    }
  }
}
