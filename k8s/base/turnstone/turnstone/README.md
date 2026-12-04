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

## Data and removal

There is no database backup or HA configured. Back up the DB and signing secret before storing important work. Do not remove the namespace or prune the CNPG cluster as a rollback: the storage class has reclaim policy `Delete`. Suspend the HelmRelease and revert the application version while leaving storage in place; check database migration compatibility before downgrading.
