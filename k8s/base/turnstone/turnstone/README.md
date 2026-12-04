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

## Cluster-admin kubectl (same RBAC as Hermes)

The server's shell tool has `kubectl` (v1.37.3, SHA256-verified by an initContainer at pod start, amd64 nodes only) running as SA `turnstone-server-admin`, bound to the built-in `cluster-admin` ClusterRole through ClusterRoleBinding `turnstone-server-admin`. This is the same grant Hermes has. There is no custom ClusterRole.

Token isolation is unchanged: the SA has `automountServiceAccountToken: false`, and the token is projected (1h) only into the server container. The console, migration Job, install-kubectl initContainer and every other pod have no token and no binding. There is still no ingress or public route; reach the UI only via `kubectl port-forward`.

**Security impact:** anyone who can chat with or use the server's shell tool, and anything that can steer the model (prompt injection via logs, web content or tool output), has unrestricted control of the whole cluster. That includes reading all Secrets (including SOPS/age and Bitwarden material), exec into any pod, modifying RBAC, and deleting workloads or storage. Everything the shell prints is visible to the model and stored in conversations. Compromise of the Turnstone server pod or its signing key is equivalent to cluster compromise. Restrict who holds Turnstone accounts accordingly.

**GitOps norm:** Git is the source of truth. Make changes via PR and Flux reconciliation, not `kubectl apply/edit/patch/delete` from the shell. Read, diagnose, then propose a manifest change. Direct mutation is a break-glass exception: record it, and mirror it in Git afterwards, since Flux will revert drift on managed resources (and suspended resources stay out of sync until resumed).

Smoke test, from the server shell (non-mutating):

```sh
kubectl version --client
kubectl auth whoami                                        # expect: system:serviceaccount:turnstone:turnstone-server-admin
kubectl auth can-i '*' '*' --all-namespaces                # expect: yes
kubectl auth can-i get secrets -n turnstone                # expect: yes
kubectl auth can-i create clusterrolebindings              # expect: yes
```

Run the same `can-i` checks with `--as=system:serviceaccount:turnstone:default` to confirm other SAs in the namespace have no such access (expect: no).

If the pod is stuck in `Init`, check `kubectl -n turnstone logs deploy/turnstone-server -c install-kubectl` (download failure or checksum mismatch). Bumping kubectl requires updating both the URL and the digest in the HelmRelease post-renderer.

## Data and removal

There is no database backup or HA configured. Back up the DB and signing secret before storing important work. Do not remove the namespace or prune the CNPG cluster as a rollback: the storage class has reclaim policy `Delete`. Suspend the HelmRelease and revert the application version while leaving storage in place; check database migration compatibility before downgrading.
