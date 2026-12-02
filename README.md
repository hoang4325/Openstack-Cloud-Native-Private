# OpenStack Cloud-Native Private Infrastructure

> Private Cloud Lab · Infrastructure as Code · Kubernetes · GitOps · Observability · Backup & Recovery

Dự án xây dựng và vận hành một nền tảng **Private Cloud trên OpenStack All-in-One**, triển khai Kubernetes bằng kubeadm, tự động hóa hạ tầng với Terraform và Ansible, định tuyến lưu lượng qua External HAProxy và quản lý ứng dụng theo mô hình GitOps với Argo CD.

Hệ thống sử dụng ứng dụng Student Management (React, Spring Boot, MongoDB) làm workload thực tế để kiểm chứng quy trình triển khai, lưu trữ persistent, giám sát, cảnh báo, sao lưu và khôi phục dữ liệu. Dự án tập trung vào kỹ năng DevOps/System Engineering trên hạ tầng tự quản lý, không sử dụng dịch vụ Kubernetes managed.

## 1. Kiến trúc hệ thống

![Sơ đồ kiến trúc Kubernetes trên OpenStack](docs/architecture/S%C6%A1%20%C4%91%E1%BB%93%20ki%E1%BA%BFn%20tr%C3%BAc%20Kubernetes.png)

*Kiến trúc tổng thể: 1 External HAProxy, 1 Kubernetes Control Plane, 3 Worker Nodes, Cinder CSI và NFS Backup Server bên ngoài OpenStack.*

Hệ thống được tổ chức thành các lớp chức năng:

| Lớp | Công nghệ | Chức năng |
| --- | --- | --- |
| Private Cloud | OpenStack, Kolla-Ansible | Cung cấp compute, network, image, identity và block storage |
| Infrastructure as Code | Terraform | Khai báo và quản lý tài nguyên OpenStack |
| Configuration Management | Ansible | Bootstrap Kubernetes, cấu hình dịch vụ và kiểm tra hệ thống |
| Load Balancing | HAProxy | Định tuyến Kubernetes API ở Layer 4 và HTTP ở Layer 7 |
| Container Platform | Kubernetes, containerd, Calico | Điều phối workload, container runtime và mạng Pod |
| CI/CD & GitOps | Jenkins, GitHub Actions, Argo CD | Build image, kiểm tra cấu hình, quản lý triển khai qua Git |
| Application | React, Nginx, Spring Boot, MongoDB | Workload Student Management |
| Persistent Storage | OpenStack Cinder CSI | Cấp phát và gắn block volume cho workload có trạng thái |
| Observability | Prometheus, Grafana, Alertmanager | Thu thập metrics, dashboard và cảnh báo Telegram |
| Backup & Recovery | Kubernetes CronJob, Tailscale, NFS | Sao lưu MongoDB ra ngoài OpenStack và kiểm thử khôi phục |

## 2. Private Cloud & Infrastructure Automation

### OpenStack

OpenStack được triển khai theo mô hình All-in-One bằng Kolla-Ansible trên Linux. Các dịch vụ chính gồm **Nova** (compute), **Neutron** (network), **Glance** (image), **Keystone** (identity) và **Cinder** (block storage).

| Máy ảo | Vai trò | Fixed IP | vCPU | RAM | Disk |
| --- | --- | --- | ---: | ---: | ---: |
| `k8s-lb-01` | External HAProxy | `10.20.0.20` | 1 | 1 GiB | 20 GiB |
| `k8s-control-01` | Kubernetes Control Plane | `10.20.0.10` | 2 | 4 GiB | 20 GiB |
| `k8s-worker-01` | Platform / Argo CD | `10.20.0.11` | 2 | 2 GiB | 20 GiB |
| `k8s-monitoring-01` | Monitoring / Exporters | `10.20.0.12` | 4 | 4 GiB | 40 GiB |
| `k8s-deploy-01` | Application / MongoDB / Backup | `10.20.0.13` | 2 | 4 GiB | 50 GiB |
| **Tổng cấp phát** | **5 VM** | | **11** | **15 GiB** | **150 GiB** |

Tài nguyên trên chưa bao gồm OpenStack AIO host, các Cinder volume và NFS Server bên ngoài. HAProxy là VM độc lập, không tham gia Kubernetes cluster.

| Mạng | CIDR | Mục đích |
| --- | --- | --- |
| Provider / External | `172.30.0.0/24` | Floating IP và truy cập quản trị từ AIO |
| Tenant | `10.20.0.0/24` | Giao tiếp giữa HAProxy và các Kubernetes VM |
| Pod network | `192.168.0.0/16` | Mạng Pod qua Calico VXLAN |
| Service network | `10.96.0.0/12` | Địa chỉ ảo của Kubernetes Services |

### Terraform — Infrastructure as Code

Terraform quản lý tài nguyên theo module, chia state thành hai environment độc lập:

- `foundation`: image, flavor, keypair và thông tin external network.
- `k8s-cluster`: tenant network, subnet, router, security group, Neutron port, Kubernetes VM và floating IP; sử dụng output của foundation.
- Module `load-balancer`: VM HAProxy, port, fixed IP, floating IP và security group riêng.

Cấu hình hỗ trợ `plan` trước khi thay đổi, backup state và review phạm vi tài nguyên bị tác động. State hiện lưu local; không commit state, plan hoặc credentials lên Git.

### Ansible — Configuration Management

Ansible sử dụng Dynamic Inventory đọc Terraform outputs để tách `k8s_cluster` và `load_balancers`, không cần khai báo thủ công danh sách IP của từng VM.

Các chức năng đã triển khai: cấu hình Ubuntu, containerd và Kubernetes packages; khởi tạo control plane bằng kubeadm; join worker, cài Calico; quản lý/kiểm tra Argo CD và Cinder CSI; deploy HAProxy bằng Jinja2 template và validate cấu hình trước khi reload. Playbook thay đổi hệ thống có cơ chế xác nhận rõ ràng. `site.yml` thực hiện verification mặc định, không tự bootstrap lại cluster.

**Kết quả nghiệm thu:** 9/9 inventory unit tests PASS, 5/5 VM trả `pong`, verification playbook không có task failed; chạy lại playbook HAProxy đạt `changed=0`. Cả hai Terraform environment đạt `No changes` tại lần kiểm tra cuối đã báo cáo.

## 3. Kubernetes & External Load Balancing

### Kubernetes cluster

Cụm sử dụng Kubernetes **v1.36.5** (phiên bản được ghi nhận khi nghiệm thu), containerd và Calico CNI (VXLAN). Control Plane gồm kube-apiserver, etcd, scheduler và controller-manager. Ba worker có kubelet, containerd, kube-proxy và Calico.

| Worker | Workload chính |
| --- | --- |
| Platform | Argo CD server, repo-server, application-controller và platform services |
| Monitoring | Prometheus Operator, Prometheus, Grafana, Alertmanager, MongoDB Exporter |
| Application | React/Nginx, Spring Boot API, MongoDB StatefulSet và các Job do Backup CronJob tạo |

Workload được phân bổ theo node selector. Cụm sử dụng một control plane và ba worker; chưa triển khai multi-control-plane.

### HAProxy

HAProxy chạy trên VM `k8s-lb-01`, với Floating IP `172.30.0.156` và Fixed IP `10.20.0.20`.

- **Layer 4:** chuyển tiếp TCP `6443` từ kubectl tới kube-apiserver, giữ nguyên TLS passthrough và xác minh chứng chỉ.
- **Layer 7:** định tuyến HTTP `80` theo Host header đến các NodePort Services trên cả ba worker; sử dụng round-robin và HTTP health check.
- **Access control:** Grafana và Prometheus giới hạn theo admin CIDR; hostname không hợp lệ bị từ chối với HTTP `403`.

Luồng quản trị và luồng ứng dụng độc lập:

```text
kubectl -> HAProxy (TCP 6443) -> Control Plane / API Server
Browser -> HAProxy (HTTP 80) -> Worker NodePort -> Service -> Pod
```

NodePort sử dụng `externalTrafficPolicy: Cluster`, cho phép worker nhận request chuyển tiếp đến Pod đích trên node khác. HTTP ứng dụng không đi qua Control Plane. Argo CD giữ đường truy cập quản trị riêng, không được định tuyến qua HAProxy hiện tại.

| Dịch vụ | Endpoint trong lab | Đích |
| --- | --- | --- |
| Kubernetes API | `https://172.30.0.156:6443` | Control Plane `6443` |
| Student Web | `http://student.lab.test` | NodePort `30081` |
| Student API | `http://student.lab.test/api/` | Nginx → ClusterIP API `8080` |
| Grafana | `http://grafana.lab.internal` | NodePort `30300` |
| Prometheus | `http://prometheus.lab.internal` | NodePort `30900` |
| MongoDB | Internal Service `mongodb.student.svc.cluster.local` | ClusterIP `27017` |

Các hostname trên được kiểm thử từ AIO với host mapping phù hợp; Floating IP không đồng nghĩa với public Internet access.

### Migration từ Traefik sang External HAProxy

Đã chuyển traffic theo từng giai đoạn: provision VM HAProxy → chạy song song với đường cũ → tạo NodePort Services qua GitOps → kiểm thử trực tiếp → cutover → diễn tập rollback → gỡ Traefik. Không rebuild cluster, không thay thế các Kubernetes VM hoặc database trong migration.

**Kết quả:** 12/12 NodePort connectivity tests, 10/10 HAProxy backend servers `UP`, 100/100 HTTP smoke requests thành công, negative TLS test và ACL test PASS. Đã gỡ Helm release Traefik, xóa Ingress cũ và đúng một security group rule NodePort cũ. Helm history và CRDs được giữ lại; không còn Traefik controller phục vụ traffic.

## 4. Application Deployment & GitOps

Student Management gồm ba tầng:

```text
React / Nginx -> Spring Boot REST API -> MongoDB
```

| Thành phần | Kubernetes resource | Chức năng |
| --- | --- | --- |
| Frontend | `Deployment/student-web`, `Service/web` | Phục vụ React; Nginx reverse proxy `/api/` |
| Backend | `Deployment/student-api`, `Service/api` | Xử lý nghiệp vụ, cung cấp REST API và Actuator metrics |
| Database | `StatefulSet/mongodb`, ClusterIP và headless Service | Lưu trữ dữ liệu với persistent volume Cinder |
| Exporter | `Deployment/mongodb-exporter`, ServiceMonitor | Thu thập metrics MongoDB trên Monitoring Worker |

Manifest sử dụng readiness/liveness/startup probes tùy workload, resource requests/limits và tham chiếu Kubernetes Secret cho thông tin database. Backend và MongoDB không được expose trực tiếp qua HAProxy.

### Argo CD

| Application | Nguồn cấu hình | Quản lý |
| --- | --- | --- |
| `student-management` | `kubernetes/apps/student-management/` | Frontend, backend, ServiceMonitor, API alerts |
| `student-mongodb` | `kubernetes/databases/student-mongodb/` | Database, exporter, backup và alerts |
| `monitoring` | Helm `kube-prometheus-stack` | Monitoring stack và cấu hình persistence |
| `external-access` | `kubernetes/platform/external-access/` | Ba NodePort Services |

Argo CD sử dụng **Manual Sync**: review và merge PR, refresh/diff Application rồi Sync có kiểm soát. Không mô tả đây là hệ thống tự động deploy ngay khi push code.

### Jenkins CI/CD

Application source và GitOps infrastructure được tách thành hai repository:

- [Application repository — springboot-react-mongo-deploy](https://github.com/hoang4325/springboot-react-mongo-deploy)
- [Infrastructure & GitOps repository — Openstack-Cloud-Native-Private](https://github.com/hoang4325/Openstack-Cloud-Native-Private)

```text
Application source -> Jenkins build / test (theo pipeline)
                   -> Build & push Docker image
                   -> Create GitOps PR (update image tag)
                   -> Review & merge PR
                   -> Argo CD Manual Sync
                   -> Kubernetes rollout & health verification
```

Backend pipeline đã có bằng chứng chạy `SUCCESS`, tạo GitOps branch `ci/jenkins-student-api-9` và PR #11. Backend triển khai với image tag `9` đã được xác minh health và metrics. Rollback ứng dụng thực hiện bằng revert image tag trong GitOps rồi Sync lại, có kiểm tra tương thích dữ liệu. Chưa có đủ bằng chứng cho toàn bộ frontend pipeline hoặc automatic application rollback.

### GitHub Actions — Infrastructure CI

Workflow [`.github/workflows/ci.yml`](.github/workflows/ci.yml) kiểm tra pull request và master: Terraform fmt/validate, Ansible inventory unit tests/syntax/lint, Helm template rendering và Kustomize/NodePort validation. Đây là CI kiểm tra cấu hình, không phải pipeline deploy ứng dụng Jenkins.

Tại lần kiểm tra GitHub ngày 02/12/2026, [workflow run của commit `c58d483`](https://github.com/hoang4325/Openstack-Cloud-Native-Private/actions/runs/46625625794) đạt **3/4 job**: Terraform, Helm và Kubernetes thành công; Ansible job thất bại ở bước `Ansible lint`. Kết quả này được phân biệt với các lần chạy Ansible thành công trực tiếp trên lab.

## 5. Persistent Storage & Backup / Recovery

### OpenStack Cinder CSI

Cinder CSI cấp phát block storage qua StorageClass `cinder-lvm`, với `ReadWriteOnce`, `Retain`, `WaitForFirstConsumer` và volume expansion được bật. Storage phục vụ MongoDB trên Application Worker và Prometheus, Grafana, Alertmanager trên Monitoring Worker.

| Workload | PVC yêu cầu |
| --- | ---: |
| MongoDB | 5 GiB |
| Prometheus | 3 GiB |
| Grafana | 1 GiB |
| Alertmanager | 1 GiB |
| Storage smoke test | 1 GiB |

Kết quả nghiệm thu: **5/5 PVC `Bound`**, MongoDB vẫn Running sau HAProxy migration.

### MongoDB Backup & Disaster Recovery

`CronJob/mongodb-daily-backup` chạy theo lịch **02:00 hằng ngày (Asia/Ho_Chi_Minh)** trên `k8s-deploy-01`. Job sử dụng `mongodump --archive --gzip`, ghi file trực tiếp qua NFS trên mạng Tailscale, tạo SHA-256 checksum, kiểm tra mount/dung lượng và thực hiện retention khoảng 30 ngày.

```text
MongoDB -> Backup Job (mongodump) -> Tailscale / NFS -> External NFS Server
```

Kho backup tách khỏi OpenStack AIO và không đi qua Cinder CSI. NFS Server: `100.127.56.99:/srv/nfs/mongodb-backups`.

**Kết quả kiểm thử ngày 29/10/2026:** 10/10 test case backup/DR trong phạm vi lab PASS; backup thủ công và theo lịch thử nghiệm thành công, checksum hợp lệ, phát hiện archive bị sửa, retention và cảnh báo lỗi đã được diễn tập. Restore vào MongoDB Pod cách ly khôi phục **6/6 documents, 0 lỗi**. Đây là kiểm thử dữ liệu lab, không phải cam kết RPO/RTO production.

Lần backup theo lịch thành công gần nhất được báo cáo trong final validation là `2026-10-29T02:30:06Z`. Chưa có bằng chứng mới về archive/checksum sau khi lab hoạt động trở lại; cần tạo và xác minh backup mới trước thay đổi lớn.

## 6. Observability & Alerting

Monitoring được triển khai bằng Helm chart `kube-prometheus-stack` phiên bản `92.14.1`, quản lý bởi Argo CD.

| Thành phần | Chức năng |
| --- | --- |
| Prometheus / Prometheus Operator | Thu thập metrics và quản lý scrape/alert configuration |
| Grafana | Dashboard theo dõi hệ thống và ứng dụng |
| Spring Boot Actuator + ServiceMonitor | Thu thập API availability và HTTP metrics |
| MongoDB Exporter | Xuất metrics trạng thái MongoDB |
| Alertmanager | Nhóm và chuyển cảnh báo tới Telegram |
| PrometheusRule | Cảnh báo API down/5xx, MongoDB, PVC và backup failed/stale |

Luồng: `Application / Exporters -> Prometheus -> Grafana / Alertmanager -> Telegram`.

Đã kiểm chứng Student API `up=1`, MongoDB `mongodb_up=1`, các endpoint Grafana và Prometheus hoạt động qua HAProxy. Tuyến cảnh báo Telegram đã được thử với synthetic alert và backup failure/stale drill trong lab; không khẳng định mọi kịch bản lỗi production đã được kiểm thử.

## 7. Kết quả triển khai và nghiệm thu

Các số liệu dưới đây là kết quả đã ghi nhận trong quá trình vận hành lab và migration, không phải trạng thái realtime hay benchmark hiệu năng.

| Hạng mục | Kết quả |
| --- | --- |
| OpenStack VM | 5/5 `ACTIVE` |
| Kubernetes nodes | 4/4 `Ready` |
| Terraform foundation / cluster | `No changes` tại final validation |
| Ansible inventory unit tests | 9/9 PASS |
| Ansible connectivity | 5/5 `pong` |
| Ansible verification | `failed=0`, `unreachable=0` |
| HAProxy idempotency | `changed=0` |
| HAProxy backend health | 10/10 `UP` |
| NodePort connectivity | 12/12 PASS |
| HTTP smoke test | 100/100 PASS, 0 lỗi |
| Kubernetes API TLS | Positive test PASS, negative test bị từ chối đúng dự kiến |
| HAProxy migration rollback drill | Direct → Legacy → Direct thành công (trước khi gỡ Traefik) |
| Persistent storage | 5/5 PVC `Bound` |
| Application health | Frontend `/healthz` OK, API `UP` |
| Monitoring | Student API `up=1`, `mongodb_up=1` |
| GitOps | 3/4 Applications `Synced/Healthy`; `monitoring` `OutOfSync/Healthy` |
| Jenkins backend | Build/PR pipeline `SUCCESS` đã ghi nhận |
| GitHub Actions | 3/4 job PASS ở run nêu trên; Ansible lint cần xử lý |
| Backup & DR drill | 10/10 PASS (29/10/2026); restore cách ly 6/6 documents |

## 8. Repository Structure & Runbooks

```text
.
├── .github/workflows/ci.yml
├── terraform/
│   ├── environments/lab/
│   │   ├── foundation/
│   │   └── k8s-cluster/
│   └── modules/
│       ├── foundation/
│       ├── k8s-cluster/
│       └── load-balancer/
├── ansible/
│   ├── inventories/lab/
│   ├── playbooks/
│   ├── roles/
│   ├── tests/
│   └── site.yml
├── kubernetes/
│   ├── apps/student-management/
│   ├── databases/student-mongodb/
│   ├── platform/external-access/
│   └── storage/
├── gitops/applications/
└── docs/
    ├── architecture/
    │   └── Sơ đồ kiến trúc Kubernetes.png
    └── runbooks/
```

| Runbook | Nội dung |
| --- | --- |
| [01 — OpenStack & Terraform](docs/runbooks/01_OpenStack_Terraform.md) | Provisioning, network và tài nguyên VM |
| [02 — Kubernetes & Ansible](docs/runbooks/02_Kubernetes_Ansible_Calico.md) | Bootstrap, worker, Calico và verification |
| [03 — Cinder CSI](docs/runbooks/03_Cinder_CSI_Storage.md) | StorageClass, PVC và storage troubleshooting |
| [04 — Argo CD & HAProxy](docs/runbooks/04_ArgoCD_HAProxy_Student_App.md) | Application deployment và access |
| [05 — Monitoring](docs/runbooks/05_Prometheus_Grafana_Alertmanager.md) | Metrics, dashboard và alerting |
| [06 — Jenkins & GitOps](docs/runbooks/06_Jenkins_CI_GitOps_Pipeline.md) | Build, release và rollback |
| [07 — Backup & DR](docs/runbooks/07_MongoDB_NFS_Backup_DR.md) | Backup MongoDB, checksum và restore |
| [08 — OpenStack API Incident](docs/runbooks/08_Incident_OpenStack_API.md) | Incident record và hướng khoanh vùng |
| [09 — HAProxy Operations](docs/runbooks/09_HAProxy_Operations.md) | Deploy, health check, recovery và troubleshooting |

## 9. Known Limitations & Next Steps

Đây là hạ tầng lab đã triển khai và kiểm thử, **chưa phải kiến trúc High Availability hoàn chỉnh**.

- Single Control Plane, single HAProxy và OpenStack AIO trên một host vẫn là các single points of failure. MongoDB và các workload ứng dụng chính hiện chỉ có một replica.
- Application traffic dùng HTTP trong mạng lab; chưa triển khai HTTPS application, HAProxy HA hoặc cô lập tenant network chi tiết. NodePort không được bảo vệ toàn diện chỉ bằng ACL trên HAProxy.
- Monitoring còn Grafana configuration drift; cần review diff trước khi Sync. Ansible lint trên CI cần xử lý; một số runbook cũ còn thông tin lịch sử.
- Cần xác minh backup mới, bổ sung kiểm thử CI/CD frontend và chuẩn hóa các Helm values cần thiết để tái triển khai từ đầu.
- Hướng phát triển: đánh giá phương án chuyển sang 3 Control Plane với endpoint ổn định, backup etcd/PKI và kiểm thử failover; tiếp tục network hardening, application TLS, chuẩn hóa CI và diễn tập recovery.

---

**Repository:** [hoang4325/Openstack-Cloud-Native-Private](https://github.com/hoang4325/Openstack-Cloud-Native-Private)
