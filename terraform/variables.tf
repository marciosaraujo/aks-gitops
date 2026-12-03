variable "project" {
  type        = string
  description = "Short name used in every resource name."
  default     = "aksgitops"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,11}$", var.project))
    error_message = "Use 3 to 12 lowercase letters or digits, starting with a letter."
  }
}

variable "hub_project" {
  type        = string
  description = "The \"project\" value used when azure-platform was deployed."
  default     = "azplat"
}

variable "allowed_cidrs" {
  type        = list(string)
  description = "Public ranges allowed to reach the app, for example [\"203.0.113.10/32\"]."

  validation {
    condition     = length(var.allowed_cidrs) > 0 && alltrue([for c in var.allowed_cidrs : can(cidrhost(c, 0)) && !endswith(c, "/0")])
    error_message = "Provide at least one valid CIDR. /0 is rejected: the lab serves plain HTTP and must not be open to everyone."
  }
}

variable "kubernetes_version" {
  type        = string
  description = "Minor version. Patches are applied automatically."
  default     = "1.36"

  validation {
    condition     = can(regex("^1\\.[0-9]{2}$", var.kubernetes_version))
    error_message = "Use a minor version such as 1.36. A full patch version would fight the automatic upgrades."
  }
}

variable "node_size" {
  type        = string
  description = "VM size for both node pools."
  default     = "Standard_D2as_v5"
}

variable "gitops_repo" {
  type        = string
  description = "Repository Argo CD reads. Change it if you fork the lab."
  default     = "https://github.com/marciosaraujo/aks-gitops.git"
}
