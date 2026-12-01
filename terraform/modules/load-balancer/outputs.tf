output "instance" {
  description = "External load balancer information"

  value = {
    name        = var.name
    role        = "load_balancer"
    fixed_ip    = var.fixed_ip
    floating_ip = openstack_networking_floatingip_v2.lb.address
    ssh         = "ssh ubuntu@${openstack_networking_floatingip_v2.lb.address}"
  }
}

output "security_group_id" {
  value = openstack_networking_secgroup_v2.lb.id
}
