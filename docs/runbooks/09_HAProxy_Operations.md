# RUNBOOK 09 — External HAProxy Operations & Troubleshooting

**Trạng thái:** `ACTIVE` — HAProxy (`k8s-lb-01`, `10.20.0.20` / FIP `172.30.0.156`) đảm nhiệm L4 TLS passthrough cho Kubernetes API và L7 HTTP routing tới NodePorts trên 3 Kubernetes Worker.

---

## 1. Kiến trúc & Luồng mạng

```mermaid
flowchart LR
    Client["Admin / Client (172.30.0.1/32)"]
    LB["k8s-lb-01 (HAProxy 2.8)<br/>172.30.0.156 / 10.20.0.20"]
    CP["k8s-control-01<br/>10.20.0.10:6443"]
    W["3 Workers (10.20.0.11..13)<br/>NodePorts: 30081 / 30300 / 30900"]

    Client -->|":6443 TCP Passthrough"| LB -->|"tcp-check :6443"| CP
    Client -->|":80 HTTP Host ACL"| LB -->|"httpchk :30081 / :30300 / :30900"| W
```

| Frontend | Mode | Port | Backend | Health Check |
|---|---|---|---|---|
| `kubernetes_api` | `tcp` | `6443` | `kubernetes_control_plane` (`:6443`) | `option tcp-check` |
| `application_http` | `http` | `80` | `student_web` (`:30081`) | `GET /healthz` (`200`) |
| `application_http` | `http` | `80` | `grafana_web` (`:30300`, ACL `admin_network`) | `GET /api/health` (`200`) |
| `application_http` | `http` | `80` | `prometheus_web` (`:30900`, ACL `admin_network`) | `GET /-/ready` (`200`) |

---

## 2. Triển khai & Kiểm tra bằng Ansible

Role `ansible/roles/haproxy/` tự động sinh `/etc/haproxy/haproxy.cfg` từ Dynamic Inventory (`k8s_control`, `k8s_workers`) và kiểm tra cú pháp (`haproxy -c -f %s`) trước khi `reload`.

```bash
cd ansible
ansible-playbook playbooks/deploy-lb.yml --syntax-check
ansible-playbook playbooks/deploy-lb.yml --list-hosts
ansible-playbook playbooks/deploy-lb.yml -e lb_confirm_change=true
```

---

## 3. Kubernetes API TLS Passthrough

- HAProxy hoạt động ở **Layer 4 (`mode tcp`)**, chuyển tiếp trực tiếp TLS handshake đến `k8s-control-01:6443` mà không giải mã.
- Vì chứng chỉ API Server chỉ chứa SAN `10.96.0.1` và `10.20.0.10` (không có `172.30.0.156`), kubeconfig trên AIO dùng `--tls-server-name=10.20.0.10`:

```bash
kubectl --kubeconfig="$HOME/.kube/config-haproxy" get nodes
kubectl --kubeconfig="$HOME/.kube/config-haproxy" get --raw='/readyz'
```

---

## 4. HTTP Host-based Routing & ACL

- Chỉ chấp nhận `student.lab.test`, `grafana.lab.internal`, `prometheus.lab.internal`.
- `grafana.lab.internal` và `prometheus.lab.internal` chỉ cho phép IP nguồn thuộc `haproxy_admin_cidr` (`172.30.0.1/32`).
- Mọi `Host` không hợp lệ bị từ chối với **HTTP 403**.

---

## 5. Kiểm tra Backend Health Checks

```bash
ssh ubuntu@172.30.0.156 '
  sudo haproxy -c -f /etc/haproxy/haproxy.cfg
  sudo systemctl is-active haproxy
  echo "show stat" | sudo socat - UNIX-CONNECT:/run/haproxy/admin.sock \
    | awk -F, "{printf \"%-30s %-25s %-15s\n\", \$1, \$2, \$18}"
'
```

Kỳ vọng: **10/10 backend server entries `UP`** (`1` Control Plane + `3` Workers × `3` HTTP backends).

---

## 6. Troubleshooting HTTP 403, 502, 503 & Timeout

- **HTTP 403:**
  - Sai `Host` header hoặc thiếu mapping trong `/etc/hosts` (`172.30.0.156`).
  - Truy cập `grafana.lab.internal` / `prometheus.lab.internal` từ IP ngoài `haproxy_admin_cidr`.
- **HTTP 502 / 503:**
  - Kiểm tra trạng thái backend qua `admin.sock` (`DOWN` / `UP`).
  - Kiểm tra NodePort Services & EndpointSlices trên Kubernetes:
    ```bash
    kubectl -n student get svc student-web-external
    kubectl -n student get endpointslice -l kubernetes.io/service-name=student-web-external
    kubectl -n monitoring get svc,endpointslice
    ```
  - Kiểm tra log HAProxy trên `k8s-lb-01`: `sudo journalctl -u haproxy -n 100 --no-pager`.
- **Timeout (`6443` hoặc `80`):**
  - Kiểm tra OpenStack Security Group `k8s-lb-01-sg` (cho phép `22`, `6443`, `80` từ `172.30.0.1/32`).
  - Kiểm tra kết nối từ `k8s-lb-01` vào tenant IP `10.20.0.10:6443` và `10.20.0.11..13` (`30081/30300/30900`).

---

## 7. Backup & Recovery Cấu hình HAProxy

- Ansible tự động tạo bản backup có timestamp khi thay đổi `/etc/haproxy/haproxy.cfg` (`backup: true`).
- Bản snapshot trước cutover được lưu trên `k8s-lb-01` tại `/etc/haproxy/haproxy.cfg.pre-cutover`.
- Để khôi phục cấu hình từ source chuẩn:

```bash
cd ansible
ansible-playbook playbooks/deploy-lb.yml -e lb_confirm_change=true
```

---

## 8. Quy trình xử lý khi HAProxy VM (`k8s-lb-01`) gặp sự cố

1. **Kiểm tra trạng thái VM trên OpenStack:** `openstack server show k8s-lb-01` và console log nếu mất SSH.
2. **Nếu dịch vụ HAProxy dừng:** SSH vào `172.30.0.156`, chạy `sudo haproxy -c -f /etc/haproxy/haproxy.cfg && sudo systemctl restart haproxy`.
3. **Nếu cần truy cập khẩn cấp Kubernetes API khi `k8s-lb-01` down:** Quản trị viên có thể SSH trực tiếp vào Control Plane (`ssh ubuntu@172.30.0.104`) để chạy `kubectl`.
4. **Nếu VM `k8s-lb-01` hỏng hoàn toàn:** Kiểm tra replacement plan trước khi apply (vì VM vẫn có thể còn trong OpenStack/Terraform state):
   ```bash
   terraform -chdir=terraform/environments/lab/k8s-cluster plan \
     -replace='module.load_balancer.openstack_compute_instance_v2.lb' \
     -out=lb-recovery.plan
   ```
   Chỉ `apply` sau khi xác nhận đúng phạm vi thay thế, chấp nhận downtime, kiểm tra Floating IP sau recovery, rồi chạy lại `ansible-playbook playbooks/deploy-lb.yml -e lb_confirm_change=true`.

**Source:** `terraform/modules/load-balancer/`, `ansible/roles/haproxy/`, `ansible/playbooks/deploy-lb.yml`, `kubernetes/platform/external-access/`.
