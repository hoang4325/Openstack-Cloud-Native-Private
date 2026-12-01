resource "openstack_networking_secgroup_v2" "lb" {
  name                 = "${var.name}-sg"
  description          = "External HAProxy security group"
  delete_default_rules = true
}

locals {
  ingress_rules = {
    ssh = {
      port = 22
      cidr = var.admin_cidr
    }

    kubernetes_api = {
      port = 6443
      cidr = var.admin_cidr
    }

    http = {
      port = 80
      cidr = var.client_cidr
    }
  }
}

resource "openstack_networking_secgroup_rule_v2" "ingress" {
  for_each = local.ingress_rules

  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = each.value.port
  port_range_max    = each.value.port
  remote_ip_prefix  = each.value.cidr
  security_group_id = openstack_networking_secgroup_v2.lb.id
}

resource "openstack_networking_secgroup_rule_v2" "egress" {
  direction         = "egress"
  ethertype         = "IPv4"
  security_group_id = openstack_networking_secgroup_v2.lb.id
}
