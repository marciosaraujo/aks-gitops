resource "random_string" "key_vault" {
  length  = 8
  special = false
  upper   = false
}

resource "azurerm_key_vault" "this" {
  name                          = "kv-${var.project}-${random_string.key_vault.result}"
  resource_group_name           = azurerm_resource_group.this.name
  location                      = azurerm_resource_group.this.location
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  public_network_access_enabled = false
  purge_protection_enabled      = true
  soft_delete_retention_days    = 7
}

# The value is generated during apply and never reaches the state or the plan file.
ephemeral "random_password" "demo" {
  length = 32
}

# The vault has no public network access, so the usual data-plane resource could not reach it.
# This call goes through the Azure control plane. Raise the version to rotate the secret.
resource "azapi_resource_action" "demo_secret" {
  type        = "Microsoft.KeyVault/vaults/secrets@2024-11-01"
  resource_id = "${azurerm_key_vault.this.id}/secrets/${local.secret_name}"
  method      = "PUT"

  sensitive_body         = { properties = { value = ephemeral.random_password.demo.result } }
  sensitive_body_version = { "properties.value" = "1" }
}

resource "azurerm_private_dns_zone" "key_vault" {
  name                = "privatelink.vaultcore.azure.net"
  resource_group_name = azurerm_resource_group.this.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "key_vault" {
  name                 = "aks"
  private_dns_zone_id  = azurerm_private_dns_zone.key_vault.id
  virtual_network_id   = module.spoke.vnet_id
  registration_enabled = false
}

resource "azurerm_private_endpoint" "key_vault" {
  name                = "pe-${var.project}-vault"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  subnet_id           = module.spoke.subnet_ids["private-endpoints"]

  private_service_connection {
    name                           = "vault"
    private_connection_resource_id = azurerm_key_vault.this.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "vault"
    private_dns_zone_ids = [azurerm_private_dns_zone.key_vault.id]
  }
}
