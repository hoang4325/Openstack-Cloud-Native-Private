resource "openstack_networking_port_v2" "lb" {
  name           = "${var.name}-port"
  network_id     = var.network_id
  admin_state_up = true

  security_group_ids = [
    openstack_networking_secgroup_v2.lb.id
  ]

  fixed_ip {
    subnet_id  = var.subnet_id
    ip_address = var.fixed_ip
  }
}

resource "openstack_compute_instance_v2" "lb" {
  name      = var.name
  image_id  = var.image_id
  flavor_id = var.flavor_id
  key_pair  = var.keypair_name

  network {
    port = openstack_networking_port_v2.lb.id
  }
}

resource "openstack_networking_floatingip_v2" "lb" {
  pool      = var.external_network_name
  subnet_id = var.external_subnet_id
  port_id   = openstack_networking_port_v2.lb.id
}
