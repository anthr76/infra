# Turnstone on qgr1

Flux builds the upstream Helm chart from Git tag `v1.9.4`. It pulls the declared Bitnami dependency while packaging the chart, but the bundled database is disabled. A single CloudNativePG instance uses an 8 GiB Ceph volume; ESO generates the session signing key once. Neither password nor signing key is committed. Server and console each run one replica. Inbound workload traffic is restricted to Turnstone pods; there is no public route.

## First login

Wait for `turnstone-pg` and the HelmRelease, then check both Deployments explicitly: initial Helm install waits for the migration hook, not Deployment readiness.

```sh
kubectl -n turnstone rollout status deploy/turnstone-server
kubectl -n turnstone rollout status deploy/turnstone-console
kubectl -n turnstone port-forward svc/turnstone-console 8090:8090
```

Open http://localhost:8090 and create the first administrator. Configure a model under **Models** before trying chat. To reach the server UI directly, forward `svc/turnstone-server 8080:8080`. No model credentials or subscription are wired in by default.

## Read-only cluster diagnostics

The server's shell tool has `kubectl` (v1.37.3, SHA256-verified by an initContainer at pod start, amd64 nodes only) running as SA `turnstone-diagnostics`. Only the server pod gets the token (projected, 1h); console and migration jobs have none.

Access is cluster-wide **get/list/watch** on pods, events (core and `events.k8s.io`), deployments, replicasets, statefulsets, daemonsets, jobs, cronjobs, Flux Kustomizations and HelmReleases, plus **get** on `pods/log`. Nothing else: no Secrets, ConfigMaps, exec, port-forward, or writes. Logs and full workload specs (env values, args, annotations) can contain sensitive text, and anything the shell prints is visible to the model and stored in conversations. Prefer `-o custom-columns`/`--field-selector` and bounded `--tail`.

Smoke test, from the server shell:

```sh
kubectl version --client
kubectl get pods -n turnstone
kubectl logs -n turnstone deploy/turnstone-console --tail=20
kubectl auth can-i get secrets -n turnstone   # expect: no
kubectl auth can-i delete pods -n turnstone   # expect: no
```

If the pod is stuck in `Init`, check `kubectl -n turnstone logs deploy/turnstone-server -c install-kubectl` (download failure or checksum mismatch). Bumping kubectl requires updating both the URL and the digest in the HelmRelease post-renderer.

## Data and removal

There is no database backup or HA configured. Back up the DB and signing secret before storing important work. Do not remove the namespace or prune the CNPG cluster as a rollback: the storage class has reclaim policy `Delete`. Suspend the HelmRelease and revert the application version while leaving storage in place; check database migration compatibility before downgrading.
