# aks-gitops

A private AKS cluster across three availability zones, written in Terraform, with Argo CD deploying the app from this repository. It plugs into the hub-spoke network of [azure-platform](https://github.com/marciosaraujo/azure-platform) as a new spoke.

I built it as a study lab, to show how I design a cluster and where I draw the line between infrastructure and application.

> **This is a reference lab, not a running environment.** The code is validated against the real provider schemas and covered by automated tests, but I have not deployed it to Azure. The failure behaviour below is what the design is meant to do, not something I measured.

```mermaid
flowchart LR
  agw([azure-app-gateway lab<br/>HTTPS and WAF]) --> fw
  subgraph hub[Hub, from azure-platform]
    fw[Azure Firewall]
  end
  subgraph aks[AKS spoke 10.2.0.0/22]
    gw[Gateway API<br/>internal address] --> pods[Pods<br/>zones 1-2-3]
    argo[Argo CD] -->|deploys| pods
    csi[Secrets driver<br/>on each node] -->|mounts secret| pods
    csi -->|Workload Identity| pe[Private Endpoint]
  end
  fw -->|over peering| gw
  pe --> kv[(Key Vault)]
  argo -.->|default route| fw
  fw -.->|allowlist| net([GitHub, Microsoft registry])
```

## Where to look

| Topic | File |
| :-- | :-- |
| What this lab reads from the hub | [`terraform/hub.tf`](terraform/hub.tf) |
| The spoke, and the rules it adds to the hub firewall | [`terraform/network.tf`](terraform/network.tf) |
| Spoke module: peering, forced routing, network security groups | [`terraform/modules/spoke`](terraform/modules/spoke) |
| Cluster: Entra ID, Cilium, zonal node pools, upgrade windows, Gateway API, Argo CD | [`terraform/aks.tf`](terraform/aks.tf) |
| Key Vault, with a secret that never reaches the Terraform state | [`terraform/keyvault.tf`](terraform/keyvault.tf) |
| Workload Identity and the hand-over from Terraform to Argo CD | [`terraform/workload.tf`](terraform/workload.tf) |
| Helm chart: Gateway, spread across zones, autoscaling, disruption budget, network policy | [`kubernetes/web`](kubernetes/web) |
| Architecture rules as tests, with mocked providers | [`terraform/tests`](terraform/tests) |

## Design decisions

**Two repositories, two states.** The network has its own repository and its own Terraform state, so a change to the cluster cannot break the firewall or the other workloads. This lab looks the hub up by name and adds a peering and one firewall rule group. It changes nothing the hub already has.

**The cluster has no public endpoint and no local admin.** The API server lives in a subnet of the spoke, and access goes through Entra ID and Azure RBAC. Without a VPN, the way in is `az aks command invoke`.

**Terraform stops at the cluster, and Argo CD takes over.** Terraform never talks to the Kubernetes API, so it does not need network access to a private cluster. Argo CD and the Gateway API are the versions managed by Azure, so there is no controller to patch by hand.

**No Azure ID is committed to Git.** The chart needs a client ID, a tenant ID and a vault name that change with each environment. Terraform writes them into the Argo CD `Application`, which is applied once. A test checks that both sides still agree.

**The secret never reaches the Terraform state.** Its value is ephemeral and is sent through a write-only argument. The call uses the Azure control plane, because the vault accepts no public traffic.

**One identity, one secret.** The federated credential trusts a single Kubernetes service account, and its role covers one secret instead of the vault.

**The app pod cannot open connections.** The secret is mounted by the driver on the node, so the network policy can deny all egress.

**Patches are automatic, minor versions are a commit.** Node images and Kubernetes patches roll out in weekend windows. Moving to a new minor version is a change someone reviews.

## How it should behave when something fails

| Failure | Expected response |
| :-- | :-- |
| A whole zone goes down | Pods in the other two zones keep serving, and the lost ones may start there |
| A node is drained for an upgrade | One extra node per three is added first, and the disruption budget allows one pod to be down at a time |
| Someone changes the app by hand | Argo CD puts it back to what is in Git |
| CPU stays above 70% of the request | The autoscaler adds pods, up to nine, and nodes, up to six |
| The hub firewall goes down | **Traffic stops.** All traffic in and out depends on it, which is why the hub spreads it over three zones |
| Region goes down | **Not covered.** This is a single-region design |

## Tests

They need Terraform 1.17, Python 3, Helm and [kubeconform](https://github.com/yannh/kubeconform), and no Azure account:

```bash
kubernetes/test.sh
cd terraform && terraform init -backend=false && terraform test
```

- **Terraform:** a full `apply` against mocked providers and a mocked hub. The real `azurerm` validation still runs, and the tests fail if the cluster becomes public, a node pool loses a zone, outbound traffic skips the firewall or the workload can read more than its own secret.
- **Helm:** the rendered manifests are checked against the Kubernetes 1.36 and Gateway API schemas. Rendering must fail if an Azure value is missing.
- **App:** tested, including that it never returns the secret.

The same checks run in GitHub Actions on every pull request.

They cannot prove what only Azure can answer, such as quotas, regional capacity and real failover time. The mocks also do not check the two `azapi` calls, so I checked their fields against the published Azure REST specification.

## Cost

It would cost about **US$ 0.65 per hour** in East US 2 (retail prices read on 2026-12-03), on top of the [US$ 0.47 per hour](https://github.com/marciosaraujo/azure-platform#cost) of the hub lab. Disks, traffic and logs are extra.

| Resource | US$/hour |
| :-- | --: |
| 6 × Standard_D2as_v5 (nodes) | 0.516 |
| AKS Standard tier | 0.100 |
| Load balancer | 0.025 |
| Private Endpoint | 0.010 |

## Deploy it yourself

Optional, and it creates billed resources. Deploy [azure-platform](https://github.com/marciosaraujo/azure-platform#deploy-it-yourself) first. Its README also covers the sign-in and the state storage, which this lab reuses with a different key. You need the Owner role on the subscription, because the code creates role assignments and writes to the hub.

From `terraform/`:

```bash
cp backend.hcl.example backend.hcl             # fill in
terraform init -backend-config=backend.hcl
terraform plan -out=lab.tfplan
terraform apply lab.tfplan
```

Hand the cluster over to Argo CD, once:

```bash
terraform output -raw argocd_application > application.yaml
az aks command invoke -g "$(terraform output -raw resource_group)" -n "$(terraform output -raw cluster)" --command "kubectl apply -f application.yaml" --file application.yaml
```

The app is reachable once [azure-app-gateway](https://github.com/marciosaraujo/azure-app-gateway) is deployed. Use the host name you chose there. The answer says which pod, node and zone replied, and `secret_loaded` must be `true`:

```bash
curl https://aks.lab.example.com/
```

Destroy this lab before the hub:

```bash
terraform destroy
```

## Known limits

- The cluster's Gateway speaks HTTP inside the private network. TLS ends at the Application Gateway.
- Argo CD has no single sign-on or ingress here. Its UI would be reached with a port-forward.

## Related labs

- [azure-platform](https://github.com/marciosaraujo/azure-platform): the hub this cluster plugs into.
- [azure-app-gateway](https://github.com/marciosaraujo/azure-app-gateway): the HTTPS entry, with a web application firewall, for this app and the VMs of the hub lab.
- [aks-monitoring](https://github.com/marciosaraujo/aks-monitoring): service level objectives, alerts, dashboard and runbook for the app in this cluster.
