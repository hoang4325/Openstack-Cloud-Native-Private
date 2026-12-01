# RUNBOOK 04 — Argo CD, External HAProxy & Student Management Deployment

**Trạng thái:** `COMPLETED` cho GitOps manual sync, External HAProxy Direct Mode (`k8s-lb-01`) và ứng dụng Student Management (frontend, backend, MongoDB). *(Traefik Ingress Controller đã được gỡ bỏ ở Phase 08.)*

## 1. Sơ đồ điều khiển

```mermaid
flowchart LR
  Git[GitHub master] --> Argo[Argo CD manual sync]
  Argo --> App[student-management]
  Argo --> DB[student-mongodb]
  Argo --> Ext[external-access]
  App --> API[student-api:8080]
  App --> Web[student-web:80]
  API --> DBPod[(mongodb-0:27017)]
  HAProxy[External HAProxy 172.30.0.156:80] --> NP[NodePort 30081 student-web-external] --> Web
```

## 2. Manifests và cấu hình hiện tại

| Thành phần | File GitOps | Runtime |
|---|---|---|
| Application frontend/backend | `gitops/applications/student-management.yaml` | ns `student`, manual Sync, prune/selfHeal disabled |
| App manifests | `kubernetes/apps/student-management/` | Deployments `student-api`, `student-web`; Services `api:8080`, `web:80` |
| External NodePorts | `gitops/applications/external-access.yaml` | `kubernetes/platform/external-access/` (`30081`, `30300`, `30900`) |
| Database | `gitops/applications/student-mongodb.yaml` | ns `student`; MongoDB StatefulSet/PVC |
| Monitoring chart | `gitops/applications/monitoring.yaml` | ns `monitoring` |
| Backend | `backend.yaml` | image `hoang4325/student-app-api:9` |
| Frontend | `frontend.yaml` | image `hoang4325/student-app-web:2` |

Backend `MONGO_URL` được lấy từ Kubernetes Secret `student-mongo-auth`, không commit URI/credentials vào Git. Backend health tại `/actuator/health`; Prometheus metrics tại `/actuator/prometheus`.

## 3. Kiểm tra hằng ngày (read-only)

```bash
kubectl -n argocd get applications
kubectl -n student get deploy,pods,svc,endpointslice -o wide
kubectl -n student get statefulset mongodb
kubectl -n student get pvc
kubectl -n student rollout status deployment/student-api --timeout=120s
kubectl -n student rollout status deployment/student-web --timeout=120s
```

Lệnh HTTP qua External HAProxy (`172.30.0.156`):

```bash
curl --noproxy '*' -fsS http://student.lab.test/healthz
curl --noproxy '*' -fsS http://student.lab.test/api/actuator/health
```

Nếu cần kiểm tra API trực tiếp qua port-forward:

```bash
kubectl -n student port-forward svc/api 18081:8080
curl -fsS http://127.0.0.1:18081/actuator/health
curl -fsS http://127.0.0.1:18081/actuator/prometheus | head -20
```

## 4. Quy trình thay đổi GitOps an toàn

1. Tạo branch ở GitHub, sửa *chỉ* các manifest liên quan; giữ cấu hình production khác nguyên vẹn.
2. `kubectl kustomize kubernetes/apps/student-management`, `kubectl kustomize kubernetes/databases/student-mongodb`, và `kubectl kustomize kubernetes/platform/external-access`.
3. Tạo PR, review `git diff`, đặc biệt `image:`, Secret references, PVC, Service selectors và nodeSelector.
4. Merge vào `master`.
5. Argo CD: chọn đúng Application → **Hard Refresh → Diff → Sync** (không Prune/Force/Replace).
6. Xác nhận `Synced/Healthy`; quan sát rollout và HTTP endpoints; lưu log build/tag/commit.

### Rollback khi bản image gây lỗi

Revert commit thay `image:` trong GitHub, merge PR vào `master`, Argo CD Sync thủ công rồi `kubectl rollout status` và kiểm tra `/actuator/health`.

## 5. Troubleshooting

**Argo CD OutOfSync:** so `Diff`, resource nào drift, ai quản lý. `monitoring` có thể `OutOfSync/Healthy` do Grafana Secret drift; không sync mù toàn bộ `monitoring`.

**502/503:** kiểm tra HAProxy backend (`Runbook 09`), NodePort Service endpoints, Pod readiness, logs ứng dụng, connection MongoDB:

```bash
kubectl -n student get endpointslices -l kubernetes.io/service-name=student-web-external
kubectl -n student describe pod -l app=student-api
kubectl -n student logs deployment/student-api --tail=100
kubectl -n student get pods -l app=mongodb
```

**Pod crash:** tra cứu `kubectl describe`, events, logs, resources và dữ liệu Secret tham chiếu; không in credentials.

## 6. Giới hạn đã biết

- Một replica backend/frontend/MongoDB; không có HA/automatic failover.
- Truy cập HTTP qua HAProxy nội bộ lab (`:80`), chưa terminate TLS production.
- `Argo CD Synced` chứng minh desired/live state của Application, không thay thế kiểm thử nghiệp vụ tự động.

**Source:** `gitops/applications/*`, `kubernetes/apps/student-management/*`, `kubernetes/databases/student-mongodb/*`, `kubernetes/platform/external-access/*`.
