data "azurerm_client_config" "current" {}

resource "azurerm_user_assigned_identity" "aks" {
  name                = "id-${var.project}-cluster"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
}

# Only the subnets the control plane touches, not the whole VNet.
resource "azurerm_role_assignment" "aks_network" {
  for_each = toset(["nodes", "gateway", "api-server"])

  scope                = module.spoke.subnet_ids[each.key]
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.aks.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_kubernetes_cluster" "this" {
  name                = "aks-${var.project}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  dns_prefix          = var.project
  sku_tier            = "Standard" # the Free tier has no uptime SLA

  # --- Access: no public endpoint, no local admin account, Entra ID for everyone ---
  private_cluster_enabled           = true
  private_dns_zone_id               = "System"
  local_account_disabled            = true
  role_based_access_control_enabled = true
  run_command_enabled               = true # the only way in without a VPN; authorised by Azure RBAC
  oidc_issuer_enabled               = true
  workload_identity_enabled         = true

  azure_active_directory_role_based_access_control {
    azure_rbac_enabled = true
    tenant_id          = data.azurerm_client_config.current.tenant_id
  }

  api_server_access_profile {
    virtual_network_integration_enabled = true
    subnet_id                           = module.spoke.subnet_ids["api-server"]
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.aks.id]
  }

  # --- Network: pods get overlay addresses, all egress leaves through the hub firewall ---
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    outbound_type       = "userDefinedRouting"
    load_balancer_sku   = "standard"
    pod_cidr            = "10.244.0.0/16"
    service_cidr        = "172.16.0.0/16"
    dns_service_ip      = "172.16.0.10"
  }

  # --- Upgrades: patches and node images roll out alone, minor versions are a commit ---
  kubernetes_version        = var.kubernetes_version
  automatic_upgrade_channel = "patch"
  node_os_upgrade_channel   = "NodeImage"

  maintenance_window_auto_upgrade {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = "Sunday"
    start_time  = "03:00"
    utc_offset  = "-03:00"
    duration    = 4
  }

  maintenance_window_node_os {
    frequency   = "Weekly"
    interval    = 1
    day_of_week = "Saturday"
    start_time  = "03:00"
    utc_offset  = "-03:00"
    duration    = 4
  }

  # --- Nodes ---
  default_node_pool {
    name                         = "system"
    vm_size                      = var.node_size
    vnet_subnet_id               = module.spoke.subnet_ids["nodes"]
    zones                        = local.zones
    node_count                   = 3
    only_critical_addons_enabled = true # keeps apps away from CoreDNS and friends
    temporary_name_for_rotation  = "systemtmp"

    upgrade_settings {
      max_surge                = "33%"
      drain_timeout_in_minutes = 30
    }
  }

  node_provisioning_profile {
    mode = "Manual"
  }

  key_vault_secrets_provider {
    secret_rotation_enabled = true
  }

  # Installs the managed Prometheus agent. Where the metrics go is decided in
  # https://github.com/marciosaraujo/aks-monitoring
  monitor_metrics {}

  # Nodes pull images and register through the firewall on first boot.
  depends_on = [
    azurerm_firewall_policy_rule_collection_group.aks,
    azurerm_role_assignment.aks_network,
  ]
}

resource "azurerm_kubernetes_cluster_node_pool" "apps" {
  name                        = "apps"
  kubernetes_cluster_id       = azurerm_kubernetes_cluster.this.id
  vm_size                     = var.node_size
  vnet_subnet_id              = module.spoke.subnet_ids["nodes"]
  zones                       = local.zones
  auto_scaling_enabled        = true
  min_count                   = 3
  max_count                   = 6
  temporary_name_for_rotation = "appstmp"

  upgrade_settings {
    max_surge                = "33%"
    drain_timeout_in_minutes = 30
  }
}

# azurerm 5.15 does not expose the managed Gateway API yet. Move these two fields to the
# cluster resource when it does.
resource "azapi_update_resource" "gateway_api" {
  type        = "Microsoft.ContainerService/managedClusters@2026-09-01"
  resource_id = azurerm_kubernetes_cluster.this.id

  body = {
    properties = {
      ingressProfile = {
        gatewayAPI = { installation = "Standard" }
        webAppRouting = {
          gatewayAPIImplementations = { appRoutingIstio = { mode = "Enabled" } }
        }
      }
    }
  }

  depends_on = [azurerm_kubernetes_cluster_node_pool.apps] # AKS accepts one operation at a time
}

resource "azurerm_kubernetes_cluster_extension" "argocd" {
  name           = "argocd"
  cluster_id     = azurerm_kubernetes_cluster.this.id
  extension_type = "Microsoft.ArgoCD"

  configuration_settings = {
    # HA Redis needs four nodes. It is only a cache, and Argo CD rebuilds it from Git.
    "redis-ha.enabled" = "false"
  }

  depends_on = [azapi_update_resource.gateway_api]
}

# Azure RBAC is the only way into the cluster, so whoever deploys it needs a role.
resource "azurerm_role_assignment" "deployer" {
  scope                = azurerm_kubernetes_cluster.this.id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_monitor_diagnostic_setting" "aks" {
  name                           = "to-log-analytics"
  target_resource_id             = azurerm_kubernetes_cluster.this.id
  log_analytics_workspace_id     = data.azurerm_log_analytics_workspace.hub.id
  log_analytics_destination_type = "Dedicated"

  dynamic "enabled_log" {
    for_each = toset(["kube-audit-admin", "guard", "cluster-autoscaler"]) # kube-audit also logs reads, at a much higher cost
    content {
      category = enabled_log.value
    }
  }
}
