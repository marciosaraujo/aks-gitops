# Checks design decisions without an Azure account: terraform test
# Everything is mocked, including the hub and the apply, so nothing is created. The azurerm
# provider still validates every argument, and the apply walks the whole dependency graph.

mock_provider "azurerm" {
  source = "./tests/mocks"
}

mock_provider "azapi" {}

variables {
  allowed_cidrs = ["203.0.113.10/32"]
}

run "survives_a_zone_loss" {
  command = apply

  assert {
    condition     = length(azurerm_kubernetes_cluster.this.default_node_pool[0].zones) == 3 && azurerm_kubernetes_cluster.this.default_node_pool[0].node_count >= 3
    error_message = "The system node pool needs at least one node in each of three zones."
  }

  assert {
    condition     = length(azurerm_kubernetes_cluster_node_pool.apps.zones) == 3 && azurerm_kubernetes_cluster_node_pool.apps.min_count >= 3
    error_message = "The apps node pool needs at least one node in each of three zones."
  }
}

run "stays_behind_the_hub" {
  command = apply

  assert {
    condition     = azurerm_kubernetes_cluster.this.private_cluster_enabled && azurerm_kubernetes_cluster.this.network_profile[0].outbound_type == "userDefinedRouting"
    error_message = "The cluster must be private and leave through the hub firewall."
  }

  assert {
    condition     = contains(module.spoke.routed_subnets, "nodes")
    error_message = "Nodes must leave through the hub firewall."
  }

  assert {
    condition     = azurerm_firewall_policy_rule_collection_group.aks.firewall_policy_id == data.azurerm_firewall.hub.firewall_policy_id
    error_message = "The rules must go into the policy the hub firewall uses."
  }

  assert {
    condition     = !azurerm_key_vault.this.public_network_access_enabled
    error_message = "Key Vault must be reachable only through its private endpoint."
  }
}

run "identities_instead_of_keys" {
  command = apply

  assert {
    condition     = azurerm_kubernetes_cluster.this.local_account_disabled && azurerm_kubernetes_cluster.this.azure_active_directory_role_based_access_control[0].azure_rbac_enabled
    error_message = "Cluster access must go through Entra ID and Azure RBAC."
  }

  assert {
    condition     = endswith(azurerm_role_assignment.workload_secret.scope, "/secrets/demo")
    error_message = "The workload may read one secret, not the whole vault."
  }
}

# Terraform and the Helm chart live apart, so check that they still agree.
run "terraform_and_the_chart_agree" {
  command = apply

  assert {
    condition = alltrue([
      for section, values in yamldecode(output.argocd_application).spec.source.helm.valuesObject :
      keys(values) == keys(yamldecode(file("../kubernetes/web/values.yaml"))[section])
    ])
    error_message = "The values sent by Terraform must match the chart's values.yaml."
  }

  assert {
    condition     = azurerm_federated_identity_credential.workload.subject == "system:serviceaccount:${yamldecode(output.argocd_application).spec.destination.namespace}:${yamldecode(output.argocd_application).spec.source.helm.valuesObject.serviceAccount.name}"
    error_message = "The federated credential must trust the service account the chart creates."
  }

  assert {
    condition     = azurerm_firewall_policy_rule_collection_group.aks.nat_rule_collection[0].rule[0].translated_address == yamldecode(output.argocd_application).spec.source.helm.valuesObject.gateway.ip
    error_message = "The firewall must forward to the address the Gateway asks for."
  }

  assert {
    condition     = fileexists("../${yamldecode(output.argocd_application).spec.source.path}/Chart.yaml")
    error_message = "Argo CD must point to a chart that exists."
  }
}

run "rejects_open_access" {
  command = plan

  variables {
    allowed_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.allowed_cidrs]
}

run "rejects_pinned_patch_version" {
  command = plan

  variables {
    kubernetes_version = "1.36.2"
  }

  expect_failures = [var.kubernetes_version]
}
