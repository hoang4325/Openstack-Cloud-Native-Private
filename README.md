# OpenStack Cloud-Native Private Infrastructure Lab

> **OpenStack · Terraform · Ansible · HAProxy · Kubernetes · Calico · Cinder CSI · Argo CD · Jenkins · Prometheus · Grafana · MongoDB · NFS**

Hệ thống **Private Cloud Lab** được xây dựng trên **OpenStack All-in-One (Kolla-Ansible)**, cung cấp hạ tầng **5 máy ảo** gồm **1 External HAProxy Load Balancer** và cụm **Kubernetes 4 node** (1 Control Plane, 3 Workers). Tài nguyên cloud được quản lý bằng Terraform; Ansible đảm nhiệm cấu hình node, Kubernetes, HAProxy và nền tảng; Argo CD đồng bộ ứng dụng theo GitOps. Hệ thống tích hợp ứng dụng Student Management, lưu trữ Cinder CSI, giám sát tập trung và sao lưu MongoDB sang NFS Server bên ngoài OpenStack.

---

## 1. Kiến trúc As-built tổng thể

Kiến trúc hiện tại kết hợp các lớp: **OpenStack AIO + Terraform IaC → External HAProxy (L4/L7) → Kubernetes 4-Node Platform → GitOps & Applications → Observability → Backup & Recovery**.

```mermaid
flowchart TB
    Client["Admin / Client (AIO Host 172.30.0.1)"]
    subgraph OpenStack["OpenStack All-in-One (Kolla-Ansible)"]
        FIP["External Network (172.30.0.0/24)"]
        subgraph Tenant["Tenant Network (10.20.0.0/24)"]
            LB["k8s-lb-01 (10.20.0.20)<br/>External HAProxy<br/>L4 :6443 | L7 :80"]
            CP["k8s-control-01 (10.20.0.10)<br/>Control Plane · etcd · API :6443"]
            W1["k8s-worker-01 (10.20.0.11)<br/>Argo CD · Platform Services"]
            W2["k8s-monitoring-01 (10.20.0.12)<br/>Prometheus · Grafana · Alertmanager · Exporter"]
            W3["k8s-deploy-01 (10.20.0.13)<br/>Student Web/API · MongoDB · Backup CronJob"]
        end
        Cinder["OpenStack Cinder LVM<br/>(cinder-lvm · Retain)"]
    end
    NFS["External NFS Server (VMware)<br/>100.127.56.99:/srv/nfs/mongodb-backups"]

    Client -->|":6443 TLS Passthrough"| LB
    Client -->|":80 Host-based HTTP"| LB
    LB -->|"TCP :6443"| CP
    LB -->|"NodePort :30081 / :30300 / :30900"| W1
    LB -->|"NodePort :30081 / :30300 / :30900"| W2
    LB -->|"NodePort :30081 / :30300 / :30900"| W3
    W2 --- Cinder
    W3 --- Cinder
    W3 -->|"Tailscale + NFS"| NFS
```

---

## 2. Các lớp kiến trúc & Technology Stack

| Lớp | Thành phần | Vai trò |
|---|---|---|
| Private Cloud | OpenStack Kolla-Ansible AIO | Cung cấp compute, network, image và block storage |
| Infrastructure as Code | Terraform | Quản lý image, flavor, keypair, Neutron network, router, security group, port, VM và floating IP |
| External Load Balancer | **HAProxy** (`k8s-lb-01`) | L4 TLS passthrough cho Kubernetes API (`:6443`) và L7 host-based routing (`:80`) tới NodePorts |
| Configuration Management | Ansible | Cấu hình Ubuntu, containerd, Kubernetes, Calico, HAProxy và các dịch vụ nền tảng |
| Container Orchestration | Kubernetes (`kubeadm` v1.36.5) | Điều phối container trên 4 node |
| Container Networking | Calico CNI (VXLAN) | Cung cấp kết nối mạng giữa các Pod |
| GitOps | Argo CD, Kustomize, Helm | Quản lý cấu hình ứng dụng, external NodePorts và monitoring từ Git |
| Application | React, Spring Boot, MongoDB | Ứng dụng Student Management và cơ sở dữ liệu |
| Persistent Storage | OpenStack Cinder CSI | Cấp phát PersistentVolume (`cinder-lvm`, `Retain`) cho workload Kubernetes |
| Observability | Prometheus, Grafana, Alertmanager | Thu thập metrics, trực quan hóa và gửi cảnh báo Telegram |
| Backup & Recovery | Kubernetes CronJob, Tailscale, NFS | Sao lưu MongoDB định kỳ đến máy chủ độc lập với OpenStack |

---

## 3. Hạ tầng OpenStack, Mạng và Máy ảo (5 VMs)

Terraform chia thành hai environment: `foundation` (image, flavors, keypair, external network) và `k8s-cluster` (tenant network, 4 node Kubernetes và VM `k8s-lb-01`). Ansible đọc Terraform outputs qua Dynamic Inventory (`terraform_inventory.py`) với hai group độc lập: `k8s_cluster` và `load_balancers`.

### Thông tin 5 máy ảo

| VM | Vai trò | Fixed IP | vCPU | RAM | Disk |
|---|---|---|---|---|---|
| `k8s-lb-01` | External HAProxy Load Balancer | `10.20.0.20` | 1 | 1 GiB | 20 GiB |
| `k8s-control-01` | Kubernetes Control Plane (`etcd`, API Server) | `10.20.0.10` | 2 | 4 GiB | 20 GiB |
| `k8s-worker-01` | Kubernetes Worker (Argo CD, platform) | `10.20.0.11` | 2 | 2 GiB | 20 GiB |
| `k8s-monitoring-01` | Kubernetes Worker (Prometheus, Grafana, Alertmanager) | `10.20.0.12` | 4 | 4 GiB | 40 GiB |
| `k8s-deploy-01` | Kubernetes Worker (Student App, MongoDB, Backup Job) | `10.20.0.13` | 2 | 4 GiB | 50 GiB |
| **Tổng VM** | **5 VMs (1 LB + 4 K8s Nodes)** | — | **11** | **15 GiB** | **150 GiB** |

*(Tổng tài nguyên cấp phát cho 5 VM, chưa bao gồm tài nguyên của Linux Host, OpenStack AIO và NFS Server bên ngoài.)*

### Hạ tầng mạng

| Mạng | CIDR | Mục đích |
|---|---|---|
| Tenant network | `10.20.0.0/24` | Giao tiếp giữa HAProxy và các node Kubernetes |
| External/provider network | `172.30.0.0/24` | Floating IP (`172.30.0.156` cho HAProxy) và truy cập từ AIO (`172.30.0.1/32`) |
| Kubernetes Pod CIDR | `192.168.0.0/16` | Mạng Pod do Calico VXLAN quản lý |
| Kubernetes Service CIDR | `10.96.0.0/12` | Địa chỉ ảo của Kubernetes Services |

---

## 4. Luồng truy cập & Service Access Matrix

HAProxy tiếp nhận traffic bên ngoài và định tuyến trực tiếp đến NodePort Services (`externalTrafficPolicy: Cluster`) trên 3 worker Kubernetes (đã loại bỏ Traefik Ingress Controller).

- **Application Flow:** `Client → HAProxy (:80, Host ACL) → NodePort (30081 / 30300 / 30900) → Pod`
- **API Flow:** `kubectl (tls-server-name: 10.20.0.10) → HAProxy (:6443 TCP passthrough) → k8s-control-01:6443`

| Dịch vụ | Điểm truy cập | Backend |
|---|---|---|
| Kubernetes API | `172.30.0.156:6443` | Control Plane `:6443` |
| Student Frontend | `http://student.lab.test` | NodePort `30081` (`student-web-external`) |
| Student API | `http://student.lab.test/api/` | Nginx → `api:8080` (`student-api`) |
| Grafana | `http://grafana.lab.internal` | NodePort `30300` (`grafana-external`, ACL `172.30.0.1/32`) |
| Prometheus | `http://prometheus.lab.internal` | NodePort `30900` (`prometheus-external`, ACL `172.30.0.1/32`) |
| MongoDB | Internal ClusterIP | `27017` (`mongodb.student.svc.cluster.local`) |

*(Ghi chú: Argo CD giữ đường truy cập quản trị riêng qua NodePort của `argocd-server` trên đường Tailscale quản trị, chưa expose qua HAProxy.)*

---

## 5. Ứng dụng Student Management & CI/CD GitOps

Ứng dụng nằm trong namespace **`student`**:

| Thành phần | Công nghệ | Kubernetes Resource | Chức năng |
|---|---|---|---|
| Frontend | React + Nginx | `Deployment/student-web`, `Service/web:80`, `Service/student-web-external:30081` | Giao diện & reverse proxy `/api/` |
| Backend | Spring Boot | `Deployment/student-api`, `Service/api:8080` | Xử lý REST API và nghiệp vụ |
| Database | MongoDB | `StatefulSet/mongodb`, `Service/mongodb:27017` | Lưu trữ dữ liệu trên PVC `5Gi` |
| Metrics Exporter | Percona MongoDB Exporter | `Deployment/mongodb-exporter`, `Service/mongodb-exporter:9216` | Xuất metrics MongoDB |

### Argo CD Applications (Manual Sync)

| Application | Nguồn cấu hình | Đối tượng quản lý |
|---|---|---|
| `student-management` | `kubernetes/apps/student-management/` | React frontend, Spring Boot backend, ServiceMonitor và API alerts |
| `student-mongodb` | `kubernetes/databases/student-mongodb/` | MongoDB StatefulSet, Exporter, Backup CronJob và MongoDB alerts |
| `monitoring` | Helm chart `kube-prometheus-stack` (`92.14.1`) | Prometheus Operator, Prometheus, Grafana, Alertmanager |
| `external-access` | `kubernetes/platform/external-access/` | 3 NodePort Services (`student-web-external`, `grafana-external`, `prometheus-external`) |

GitHub Actions (`.github/workflows/ci.yml`) chạy 4 jobs kiểm tra tự động: `terraform`, `ansible`, `helm`, `kubernetes`.

---

## 6. Persistent Storage, Observability & Backup DR

- **Cinder CSI:** StorageClass **`cinder-lvm`** (`cinder.csi.openstack.org`, `reclaimPolicy: Retain`, `WaitForFirstConsumer`, `allowVolumeExpansion: true`) cấp phát `5/5` PVC `Bound` cho MongoDB (`5Gi`), Prometheus (`3Gi`), Grafana (`1Gi`), Alertmanager (`1Gi`) và smoke test (`1Gi`).
- **Observability:** `kube-prometheus-stack` tập trung trên `k8s-monitoring-01`; truy cập Grafana & Prometheus qua HAProxy (`http://grafana.lab.internal`, `http://prometheus.lab.internal`); Alertmanager gửi cảnh báo tới Telegram qua `AlertmanagerConfig`.
- **MongoDB Backup & DR:** `CronJob/mongodb-daily-backup` (`0 2 * * *` `Asia/Ho_Chi_Minh`) trên `k8s-deploy-01` dump `--archive --gzip` kèm `.sha256` qua Tailscale tới NFS ngoài OpenStack (`100.127.56.99:/srv/nfs/mongodb-backups`), retention 30 ngày.

---

## 7. Kết quả Validation & Migration HAProxy

- **Terraform:** `foundation` và `k8s-cluster` đạt `No changes. Your infrastructure matches the configuration.` (`5/5` VMs `ACTIVE`).
- **Ansible:** `9/9` unit tests PASS; `ansible all -m ping` `5/5` pong; `deploy-lb.yml` idempotency `changed=0`.
- **HAProxy Runtime:** `10/10` backend servers `UP` (1 Control Plane `:6443`, 3 Workers cho mỗi dịch vụ `:30081`, `:30300`, `:30900`); `100/100` HTTP smoke test PASS; invalid host trả `403`.
- **Kubernetes & TLS:** `4/4` nodes `Ready`, `/readyz` `ok`, Negative TLS test (`--tls-server-name=172.30.0.156`) bị từ chối đúng dự kiến.
- **Prometheus Metrics:** `up{namespace="student",service="api"} == 1` và `mongodb_up{namespace="student"} == 1`.
- **Traefik Removal:** Đã gỡ hoàn toàn Traefik Helm release (`uninstalled` giữ lịch sử), xóa Ingress manifests và xóa Security Group rule `30080`.

---

## 8. Trạng thái & Giới hạn hệ thống (Known Limitations)

> **Lưu ý kiến trúc:** Đây **không phải** High Availability Infrastructure. HAProxy thực hiện load balancing tới các Worker Nodes, nhưng bản thân HAProxy, Control Plane và OpenStack AIO vẫn là các Single Point of Failure (SPOF).

| Hạng mục | Trạng thái | Ghi chú kỹ thuật |
|---|---|---|
| External Load Balancing | Hoàn thành | HAProxy L4 (`:6443`) + L7 (`:80`) tới 3 Worker NodePorts |
| Infrastructure Automation | Hoàn thành | Terraform + Ansible Dynamic Inventory + Idempotency |
| GitOps Deployment | Hoàn thành | 4 Argo CD Applications (Manual Sync) |
| API TLS Validation | Hoàn thành | TLS passthrough giữ nguyên xác minh chứng chỉ Control Plane |
| Monitoring & Backup | Đã triển khai | Prometheus/Grafana/Telegram + MongoDB NFS Backup (`lastSuccessfulTime: 2026-10-29T02:30:06Z`) |
| Control Plane HA | Chưa triển khai | Single control plane `k8s-control-01` (SPOF) |
| Load Balancer HA | Chưa triển khai | Single VM `k8s-lb-01` (SPOF) |
| Physical Host HA | Chưa triển khai | Single OpenStack AIO host (SPOF) |
| Application HTTPS | Chưa triển khai | HTTP `:80` nội bộ lab; chưa terminate TLS trên HAProxy |
| Tenant Network Isolation | Chưa hoàn thiện | Rule `cluster_internal` vẫn mở trong `10.20.0.0/24` |

*(Ghi chú bổ sung: Application `monitoring` vẫn giữ trạng thái `OutOfSync/Healthy` do Grafana Secret drift; Traefik CRDs và Helm history được giữ lại có chủ đích để phục vụ audit, không còn Traefik Controller chạy.)*

---

## 9. Tài liệu vận hành (Runbooks)

Xem chi tiết trong [docs/runbooks/](docs/runbooks/):
- `01_OpenStack_Terraform.md` — OpenStack AIO & Terraform
- `02_Kubernetes_Ansible_Calico.md` — Kubernetes 4 node, Ansible & Calico
- `03_Cinder_CSI_Storage.md` — OpenStack Cinder CSI Storage
- `04_ArgoCD_HAProxy_Student_App.md` — Argo CD, External HAProxy & Student Management
- `05_Prometheus_Grafana_Alertmanager.md` — Monitoring & Alerting
- `06_Jenkins_CI_GitOps_Pipeline.md` — Jenkins CI & GitOps Pipeline
- `07_MongoDB_NFS_Backup_DR.md` — MongoDB Backup & Disaster Recovery
- `08_Incident_OpenStack_API.md` — Incident OpenStack API VIP
- `09_HAProxy_Operations.md` — Vận hành & Troubleshooting External HAProxy

---

**Repository:** [hoang4325/Openstack-Cloud-Native-Private](https://github.com/hoang4325/Openstack-Cloud-Native-Private)
