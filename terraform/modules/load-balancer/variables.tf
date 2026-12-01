variable "name" {
  type = string
}

variable "image_id" {
  type = string
}

variable "flavor_id" {
  type = string
}

variable "keypair_name" {
  type = string
}

variable "network_id" {
  type = string
}

variable "subnet_id" {
  type = string
}

variable "fixed_ip" {
  type = string
}

variable "external_network_name" {
  type = string
}

variable "external_subnet_id" {
  type = string
}

variable "admin_cidr" {
  description = "Allowed SSH and Kubernetes API clients"
  type        = string

  validation {
    condition     = can(cidrnetmask(var.admin_cidr))
    error_message = "admin_cidr must be a valid IPv4 CIDR."
  }
}

variable "client_cidr" {
  description = "Allowed HTTP application clients"
  type        = string

  validation {
    condition     = can(cidrnetmask(var.client_cidr))
    error_message = "client_cidr must be a valid IPv4 CIDR."
  }
}
