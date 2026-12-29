FCOS_INSTALL_DISK := "/dev/sdXXXX"
DEFAULT_INSTALL_BUTANE := "armature/prod/scr1/fcos/k8s-node/worker-config.bu.sops.yaml"
PODMAN := "podman"
TMPDIR := `mktemp -d`

_default:
    @just --list

# Reconcile all GitRepositories and Kustomizations on selected context
flux-reconcile:
    #!/usr/bin/env bash
    set -euxo pipefail
    for GR in $(kubectl get gitrepositories.source.toolkit.fluxcd.io -A -o json | jq -r '.items[] | [.metadata.name, .metadata.namespace] | @csv'); do
      resource=$(echo $GR | awk -F',' '{print $1}'| tr -d '"')
      ns=$(echo $GR | awk -F',' '{print $2}'| tr -d '"' )
      kubectl annotate -n "$ns" --field-manager=flux-client-side-apply --overwrite \
      gitrepositories.source.toolkit.fluxcd.io "$resource" reconcile.fluxcd.io/requestedAt="$(date +%s)"
    done

    for KS in $(kubectl get ks -A -o json | jq -r '.items[] | [.metadata.name, .metadata.namespace] | @csv'); do
      resource=$(echo $KS | awk -F',' '{print $1}'| tr -d '"')
      ns=$(echo $KS | awk -F',' '{print $2}'| tr -d '"' )
      kubectl annotate -n "$ns" --field-manager=flux-client-side-apply --overwrite \
      kustomization/"$resource" reconcile.fluxcd.io/requestedAt="$(date +%s)"
    done

_uboot:
    {{ PODMAN }} run --privileged --rm \
    --security-opt label=disable \
    -q -it \
    -e FCOSDISK={{FCOS_INSTALL_DISK}} \
    -v /dev:/dev -v /run/udev:/run/udev -v $PWD/.just/uboot.sh:/uboot.sh \
    registry.fedoraproject.org/fedora:37 \
    /uboot.sh

# Install FCOS for RPI4 to a disk with EFI.
burn-fcos-pi4:
    # Transpile sops'd butane to ignition
    sops -d {{ DEFAULT_INSTALL_BUTANE }} > {{TMPDIR}}/config.bu
    podman run --rm \
    --security-opt label=disable \
    -w /work \
    -v {{TMPDIR}}:/work quay.io/coreos/butane:release \
    --pretty --strict /work/config.bu -o /work/config.ign
    # Install FCOS to a disk.
    # Needs sudo but this is destructive so override $PODMAN
    {{ PODMAN }} run --pull=always --privileged --rm \
    -q \
    -v /dev:/dev -v /run/udev:/run/udev -v {{TMPDIR}}/config.ign:{{TMPDIR}}/config.ign \
    quay.io/coreos/coreos-installer:release \
    install \
    --architecture=aarch64 \
    -i {{TMPDIR}}/config.ign \
    {{ FCOS_INSTALL_DISK }}
    just PODMAN="{{PODMAN}}" FCOS_INSTALL_DISK={{FCOS_INSTALL_DISK}} TMPDIR={{TMPDIR}} _uboot

# Sync Flux GitRepositories
_flux-gr-sync:
    kubectl get gitrepositories --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 annotate gitrepository/$1 reconcile.fluxcd.io/requestedAt=$(date +%s) --field-manager=flux-client-side-apply --overwrite'

# Sync Flux Kustomizations
_flux-ks-sync:
    kubectl get kustomization --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 annotate kustomization/$1 reconcile.fluxcd.io/requestedAt="$(date +%s)" --field-manager=flux-client-side-apply --overwrite'

# Sync Flux HelmReleases
_flux-hr-sync:
    kubectl get helmreleases --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 annotate helmrelease/$1 reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite'

# Sync Flux GitRepos,Kustomizations, and HRs
flux-sync:
    just _flux-gr-sync
    just _flux-ks-sync
    just _flux-hr-sync

# Suspend Flux HelmReleases
_flux-hr-suspend:
    kubectl get helmreleases --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 patch helmrelease/$1 --type merge --patch "{\"spec\":{\"suspend\":true}}"'

# Resume Flux HelmReleases, and reconcile them like a flux resume hr would
_flux-hr-resume:
    kubectl get helmreleases --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 patch helmrelease/$1 --type merge --patch "{\"spec\":{\"suspend\":false}}"'
    just _flux-hr-sync

# Suspend Flux Kustomizations
_flux-ks-suspend:
    kubectl get kustomization --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 patch kustomization/$1 --type merge --patch "{\"spec\":{\"suspend\":true}}"'

# Resume Flux Kustomizations, and reconcile them like a flux resume ks would
_flux-ks-resume:
    kubectl get kustomization --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 patch kustomization/$1 --type merge --patch "{\"spec\":{\"suspend\":false}}"'
    just _flux-ks-sync

# Suspend Flux GitRepo
_flux-gr-suspend:
    kubectl get gitrepo --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 patch gitrepo/$1 --type merge --patch "{\"spec\":{\"suspend\":true}}"'

# Resume Flux GitRepo, and reconcile them like a flux resume source git would
_flux-gr-resume:
    kubectl get gitrepo --all-namespaces --no-headers | awk '{print $1, $2}' \
      | xargs --max-procs=4 -l bash -c \
        'kubectl -n $0 patch gitrepo/$1 --type merge --patch "{\"spec\":{\"suspend\":false}}"'
    just _flux-gr-sync

# Do a flux-*-suspend of all resources tracked in Just
flux-suspend:
    just _flux-gr-suspend
    just _flux-ks-suspend
    just _flux-hr-suspend

# Do a flux-*-resume of all resources tracked in Just
flux-resume:
    just _flux-gr-resume
    just _flux-ks-resume
    just _flux-hr-resume

# Refresh expired client certs for civo-mgmt-0 (Civo k3s) and qgr1 (Kamaji TCP) in ~/.kube/config
kubeconfig-refresh civo_cluster="kutara" civo_region="nyc1" tcp_ns="tenant-cluster-qgr1" tcp="qgr1":
    #!/usr/bin/env bash
    set -euo pipefail
    kc="${KUBECONFIG:-$HOME/.kube/config}"
    work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; chmod 700 "$work"
    cp "$kc" "$kc.bak-$(date +%Y%m%d%H%M%S)"
    ext() { kubectl --kubeconfig "$1" config view --raw -o jsonpath="{.$2}" | base64 -d > "$3"; }

    echo "==> civo-mgmt-0: fetching kubeconfig for {{ civo_cluster }} ({{ civo_region }})"
    civo kubernetes config "{{ civo_cluster }}" --region "{{ civo_region }}" > "$work/civo.conf"
    ext "$work/civo.conf" 'users[0].user.client-certificate-data' "$work/civo.crt"
    ext "$work/civo.conf" 'users[0].user.client-key-data' "$work/civo.key"
    ext "$work/civo.conf" 'clusters[0].cluster.certificate-authority-data' "$work/civo-ca.crt"
    kubectl --kubeconfig "$kc" config set-credentials civo-mgmt-0 --client-certificate="$work/civo.crt" --client-key="$work/civo.key" --embed-certs
    kubectl --kubeconfig "$kc" config set-cluster civo-mgmt-0 --certificate-authority="$work/civo-ca.crt" --embed-certs

    echo "==> qgr1: reading {{ tcp }}-admin-kubeconfig from Kamaji"
    kubectl --kubeconfig "$kc" --context civo-mgmt-0 -n "{{ tcp_ns }}" get secret "{{ tcp }}-admin-kubeconfig" \
      -o jsonpath='{.data.admin\.conf}' | base64 -d > "$work/qgr1.conf"
    ext "$work/qgr1.conf" 'users[0].user.client-certificate-data' "$work/qgr1.crt"
    ext "$work/qgr1.conf" 'users[0].user.client-key-data' "$work/qgr1.key"
    kubectl --kubeconfig "$kc" config set-credentials kubernetes-admin --client-certificate="$work/qgr1.crt" --client-key="$work/qgr1.key" --embed-certs

    for f in civo qgr1; do printf '%s cert ' "$f"; openssl x509 -noout -enddate -in "$work/$f.crt"; done
    kubectl --kubeconfig "$kc" --context civo-mgmt-0 get nodes >/dev/null && echo "civo-mgmt-0 OK"
    kubectl --kubeconfig "$kc" --context kubernetes-admin@qgr1 get nodes >/dev/null && echo "qgr1 OK"

# Usage: just nodes-switch [HOST...] [reboot=true] [action=switch|boot|build] [flake=REF]
#   just nodes-switch                          all workers
#   just nodes-switch reboot=true              all workers + staggered reboot where the kernel changed
#   just nodes-switch fw1-qgr1                 just the router
#   just nodes-switch worker-2 action=build    build only, nothing activated
# Runs on every host in parallel; Ctrl+C stops all of them (remote nh gets SIGHUP via the pty).
# sudo needs no password: snowflake enables pam sshAgentAuth and ~/.ssh/config forwards the agent.
# Switching all workers at once is safe: pods keep running while kubelet restarts.
# reboot=true schedules reboots at +10, +30, +50... min on hosts whose kernel changed;
# kubelet stops the pods first (up to 3 min). Nothing checks that Ceph has recovered before the
# next node goes down, so watch it. Hosts: worker-N and fw1-qgr1.
# Switch qgr1 NixOS hosts to the latest snowflake (see usage above)
nodes-switch *args:
    #!/usr/bin/env bash
    set -euo pipefail
    target() { case "$1" in fw1-qgr1) echo "fw1.qgr1.rabbito.tech" ;; *) echo "$1.qgr1.rabbito.tech" ;; esac; }
    reboot=false; action=switch; flake=github:anthr76/snowflake; hosts=()
    for a in {{ args }}; do
      case "$a" in
        reboot=*) reboot="${a#*=}" ;;
        action=*) action="${a#*=}" ;;
        flake=*) flake="${a#*=}" ;;
        worker-[0-9]*|fw1-qgr1) hosts+=("$a") ;;
        *) echo "unknown argument: $a (hosts: worker-N, fw1-qgr1; options: reboot= action= flake=)" >&2; exit 2 ;;
      esac
    done
    case "$reboot" in true|false) ;; *) echo "reboot must be true or false" >&2; exit 2 ;; esac
    case "$action" in switch|boot|build) ;; *) echo "action must be switch, boot or build" >&2; exit 2 ;; esac
    [ ${#hosts[@]} -gt 0 ] || hosts=(worker-1 worker-2 worker-3 worker-4 worker-5)
    logs=$(mktemp -d)
    pids=()
    cleanup() {
      trap - INT TERM
      echo; echo "==> Interrupted: stopping ${#pids[@]} host job(s)"
      # Children (ssh/tr/sed) first: killing a subshell first re-parents them so
      # pkill -P no longer finds them. Async jobs ignore SIGINT, hence TERM.
      pkill -TERM -P "$(echo "${pids[@]}" | tr ' ' ',')" 2>/dev/null || true
      kill -TERM "${pids[@]}" 2>/dev/null || true
      wait 2>/dev/null || true
      for h in "${hosts[@]}"; do [ -e "$logs/$h.ok" ] || echo "  $h: interrupted"; done
      rm -rf "$logs"; exit 130
    }
    trap cleanup INT TERM
    echo "==> nh os ${action} on ${#hosts[@]} host(s) in parallel: ${hosts[*]}"
    i=0
    for h in "${hosts[@]}"; do
      # Remote login shell is fish. --no-nom + raw nix logs: plain lines that prefix cleanly.
      cmd="nh os ${action} ${flake} -H $h --refresh --no-nom -- --log-format raw"
      if [ "${reboot}" = "true" ] && [ "${action}" = "switch" ]; then
        delay=$((10 + i * 20))
        cmd="$cmd; and if test -e /var/run/reboot-required; sudo shutdown -r +$delay; echo 'reboot scheduled in $delay min'; else; echo 'no reboot needed'; end"
      fi
      (
        # -tt: remote pty so the remote command dies (SIGHUP) if we disconnect;
        # stdin from /dev/null keeps the local terminal cooked, so Ctrl+C stays local.
        if ssh -q -tt -A -o BatchMode=yes "$(target "$h")" "$cmd" </dev/null 2>&1 \
            | tr -d '\r' | sed -u "s/^/[$h] /"; then
          touch "$logs/$h.ok"
        fi
      ) &
      pids+=($!)
      i=$((i + 1))
    done
    wait
    trap - INT TERM
    echo "==> Summary (nh os ${action})"
    rc=0
    for h in "${hosts[@]}"; do
      if [ -e "$logs/$h.ok" ]; then echo "  $h: ok"; else echo "  $h: FAILED"; rc=1; fi
    done
    rm -rf "$logs"
    exit $rc

# Usage: just nodes-poweroff [worker-N...]     (default: all workers)
# Planned power-off for UPS maintenance: runs the same Ceph-safe sequence a power
# outage does (snowflake ups/client.nix: ups-shutdown@normal on every node at once,
# no drain, pods stopped and Ceph unmounted before the OSDs go away), then waits
# until every host stops answering ping. fw1 is never touched. Power the nodes back
# on via their BMCs; ups-bmc-watch only does that after an on-battery event.
# Power off qgr1 workers with the UPS-outage shutdown sequence (asks first)
[confirm("Power off the qgr1 workers (cluster goes down)? [y/N]")]
nodes-poweroff *hosts:
    #!/usr/bin/env bash
    set -euo pipefail
    hosts=({{ hosts }})
    [ ${#hosts[@]} -gt 0 ] || hosts=(worker-1 worker-2 worker-3 worker-4 worker-5)
    for h in "${hosts[@]}"; do
      case "$h" in worker-[0-9]*) ;; *) echo "only worker-N hosts can be powered off: $h" >&2; exit 2 ;; esac
    done
    # All nodes must start together: each stops its pods and unmounts Ceph while
    # the OSDs/mons on the other nodes are still up.
    echo "==> Starting ups-shutdown@normal on: ${hosts[*]}"
    for h in "${hosts[@]}"; do
      ssh -q -A -o BatchMode=yes -o ConnectTimeout=10 "$h.qgr1.rabbito.tech" \
        'sudo systemctl start --no-block ups-shutdown@normal.service' \
        && echo "  $h: started" || echo "  $h: FAILED to start (check it manually)" &
    done
    wait
    # The sequence powers off ~90s in, with a forced poweroff by ~3 min.
    if [ "$(uname)" = Darwin ]; then pingw=(-t 2); else pingw=(-W 2); fi
    echo "==> Waiting for hosts to go down (up to 6 min)"
    deadline=$(( $(date +%s) + 360 ))
    while :; do
      up=()
      for h in "${hosts[@]}"; do
        ping -c 1 "${pingw[@]}" "$h.qgr1.rabbito.tech" >/dev/null 2>&1 && up+=("$h")
      done
      [ ${#up[@]} -eq 0 ] && { echo "==> All down: ${hosts[*]}"; exit 0; }
      [ "$(date +%s)" -ge "$deadline" ] && { echo "==> Still up after 6 min: ${up[*]} (power off via BMC)" >&2; exit 1; }
      sleep 10
    done

# Usage: just nodes-poweron [worker-N...]      (default: all workers)
# Runs on fw1, which holds the BMC credentials (sops) and reaches the BMC VLAN.
# Power on qgr1 workers via their BMCs (IPMI over LAN, from fw1)
nodes-poweron *hosts:
    #!/usr/bin/env bash
    set -euo pipefail
    hosts="{{ hosts }}"
    ssh -q -A -o BatchMode=yes fw1.qgr1.rabbito.tech "bash -s -- $hosts" <<'EOF'
    set -euo pipefail
    # Same mapping as snowflake nixos/personalities/server/ups/server.nix.
    declare -A bmc=([worker-1]="10.20.99.23 admin" [worker-2]="10.20.99.22 admin"
      [worker-3]="10.20.99.21 admin" [worker-4]="10.20.99.24 admin" [worker-5]="10.20.99.41 Administrator")
    [ $# -gt 0 ] || set -- worker-1 worker-2 worker-3 worker-4 worker-5
    ipmi=$(command -v ipmitool || ls -d /nix/store/*-ipmitool-*/bin/ipmitool | head -1)
    for h in "$@"; do
      [ -n "${bmc[$h]:-}" ] || { echo "  $h: unknown host" >&2; continue; }
      read -r ip user <<< "${bmc[$h]}"
      pwfile=/run/secrets/bmc-asrock-password; [ "$user" = Administrator ] && pwfile=/run/secrets/bmc-ilo-password
      pw=$(sudo cat "$pwfile")
      if sudo "$ipmi" -I lanplus -C 3 -H "$ip" -U "$user" -P "$pw" -N 3 -R 2 chassis power status | grep -qi 'is on'; then
        echo "  $h: already on"
      else
        sudo "$ipmi" -I lanplus -C 3 -H "$ip" -U "$user" -P "$pw" -N 3 -R 2 chassis power on >/dev/null && echo "  $h: powering on"
      fi
    done
    EOF

# Purge gallery.kutara.io's edge-cached page + photo list after uploading (cached 1d by Cloudflare Cache Rules)
gallery-purge zone="kutara.io":
    #!/usr/bin/env bash
    set -euo pipefail
    token="${CLOUDFLARE_API_TOKEN:-$(tr -d '[:space:]' < "$HOME/.config/cloudflare/token")}"
    api=https://api.cloudflare.com/client/v4
    auth=(-H "Authorization: Bearer $token")
    zone_id=$(curl -fsS "${auth[@]}" "$api/zones?name={{ zone }}" | jq -r '.result[0].id')
    curl -fsS -X POST "${auth[@]}" -H 'Content-Type: application/json' "$api/zones/$zone_id/purge_cache" \
      -d '{"files":["https://gallery.kutara.io/","https://gallery.kutara.io/api/photos/visible","https://gallery.kutara.io/api/albums","https://gallery.kutara.io/api/system/settings/all"]}' \
      | jq -c '{success, errors}'
