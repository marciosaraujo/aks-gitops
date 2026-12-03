variable "name" {
  type = string
}

variable "resource_group_name" {
  type = string
}

variable "location" {
  type = string
}

variable "cidr" {
  type = string
}

variable "hub_vnet_id" {
  type = string
}

variable "firewall_private_ip" {
  type        = string
  description = "Next hop of the default route."
}

variable "subnets" {
  description = "Subnets by short name. allow_inbound null keeps Azure's default rules; a map allows only those TCP sources."
  type = map(object({
    cidr          = string
    default_route = optional(bool, false)
    delegation    = optional(string)
    allow_inbound = optional(map(object({
      source = string
      port   = string
    })))
  }))
}
