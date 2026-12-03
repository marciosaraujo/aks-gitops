# The contract between Terraform and the Helm chart in kubernetes/web.
locals {
  namespace       = "web"
  service_account = "web"
  secret_name     = "demo"
}

# Workload Identity: this Kubernetes service account, and no other, can act as the identity.
resource "azurerm_user_assigned_identity" "workload" {
  name                = "id-${var.project}-workload"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
}

resource "azurerm_federated_identity_credential" "workload" {
  name                      = "aks-web"
  user_assigned_identity_id = azurerm_user_assigned_identity.workload.id
  issuer                    = azurerm_kubernetes_cluster.this.oidc_issuer_url
  subject                   = "system:serviceaccount:${local.namespace}:${local.service_account}"
  audience                  = ["api://AzureADTokenExchange"]
}

# Scoped to one secret, not to the vault.
resource "azurerm_role_assignment" "workload_secret" {
  scope                = azapi_resource_action.demo_secret.resource_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.workload.principal_id
  principal_type       = "ServicePrincipal"
}

# Environment values reach Argo CD through this manifest, so no Azure ID is committed to Git.
output "argocd_application" {
  description = "Apply once. From then on, Argo CD deploys kubernetes/web from Git."
  value = yamlencode({
    apiVersion = "argoproj.io/v1alpha1"
    kind       = "Application"
    metadata   = { name = "web", namespace = "argocd" }
    spec = {
      project     = "default"
      destination = { server = "https://kubernetes.default.svc", namespace = local.namespace }
      source = {
        repoURL        = var.gitops_repo
        targetRevision = "main"
        path           = "kubernetes/web"
        helm = {
          valuesObject = {
            serviceAccount = { name = local.service_account, clientId = azurerm_user_assigned_identity.workload.client_id }
            keyVault = {
              name     = azurerm_key_vault.this.name
              tenantId = data.azurerm_client_config.current.tenant_id
              secret   = local.secret_name
            }
            gateway = { ip = local.gateway_ip, subnet = "snet-gateway" }
          }
        }
      }
      syncPolicy = {
        automated   = { prune = true, selfHeal = true }
        syncOptions = ["CreateNamespace=true"]
        managedNamespaceMetadata = {
          labels = { "pod-security.kubernetes.io/enforce" = "baseline", "pod-security.kubernetes.io/warn" = "restricted" }
        }
      }
    }
  })
}
