#!/usr/bin/env bash
# Restore Longhorn volumes after etcd recovery onto a blank/replaced disk.
# Requires kubectl and jq in PATH and a reachable restored Kubernetes API.
# Usage: ./restore-longhorn.sh [--yes] [volume-name ...]
# Without --yes, prints the restore plan and changes nothing.
set -euo pipefail

NODE_NAME="${NODE_NAME:-freyja}"
LONGHORN_NAMESPACE="${LONGHORN_NAMESPACE:-longhorn-system}"
BACKUP_NAMESPACE="${BACKUP_NAMESPACE:-backup}"
RESTORE_TIMEOUT="${RESTORE_TIMEOUT:-600}"
KUBECTL="${KUBECTL:-kubectl}"
JQ="${JQ:-jq}"

APPLY=0
WANTED=()

usage() {
  printf 'Usage: %s [--yes] [volume-name ...]\n' "$0" >&2
  printf 'Without volume names, restores every Longhorn Volume CR from its latest completed backup.\n' >&2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --yes) APPLY=1 ;;
    --dry-run) APPLY=0 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) printf 'Unknown option: %s\n' "$1" >&2; usage; exit 2 ;;
    *) WANTED+=("$1") ;;
  esac
  shift
done

log() { printf '%s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

command -v "$KUBECTL" >/dev/null 2>&1 || die "kubectl not found"
command -v "$JQ" >/dev/null 2>&1 || die "jq not found"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/restore-longhorn.XXXXXX")"
FLUX_PAUSED=0
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

for _ in $(seq 1 60); do
  if "$KUBECTL" get nodes >/dev/null 2>&1; then
    break
  fi
  sleep 5
done
"$KUBECTL" get nodes >/dev/null 2>&1 || die "Kubernetes API is not reachable"

# Pause GitOps before pod controllers reconcile Helm releases and touch PVCs.
for dep in kustomize-controller helm-controller; do
  if "$KUBECTL" -n flux-system get deployment "$dep" >/dev/null 2>&1; then
    if [ "$APPLY" -eq 1 ]; then
      log "Pausing flux-system/$dep for volume restore"
      "$KUBECTL" -n flux-system scale deployment "$dep" --replicas=0 >/dev/null
      FLUX_PAUSED=1
    else
      log "[dry-run] would pause flux-system/$dep"
    fi
  fi
done

log "Waiting for node/$NODE_NAME to be Ready"
for _ in $(seq 1 60); do
  if "$KUBECTL" get "node/$NODE_NAME" >/dev/null 2>&1; then
    break
  fi
  sleep 5
done
"$KUBECTL" wait --for=condition=Ready "node/$NODE_NAME" --timeout=300s >/dev/null

for _ in $(seq 1 60); do
  if "$KUBECTL" -n "$LONGHORN_NAMESPACE" get "nodes.longhorn.io/$NODE_NAME" >/dev/null 2>&1; then
    break
  fi
  sleep 5
done
"$KUBECTL" -n "$LONGHORN_NAMESPACE" get "nodes.longhorn.io/$NODE_NAME" >/dev/null 2>&1 \
  || die "Longhorn Node $NODE_NAME not found"

log "Restoring Longhorn disk config on node $NODE_NAME"
"$KUBECTL" -n "$LONGHORN_NAMESPACE" get "nodes.longhorn.io/$NODE_NAME" -o json > "$TMP/node.json"
while IFS=$'\t' read -r disk path driver; do
  [ -n "$disk" ] || continue
  uuid="$("$JQ" -r --arg d "$disk" '.status.diskStatus[$d].diskUUID // empty' "$TMP/node.json")"
  if [ -z "$uuid" ]; then
    log "  disk $disk has no recorded UUID; leaving initialization to Longhorn"
    continue
  fi
  cfg="$("$JQ" -cn --arg n "$disk" --arg u "$uuid" --arg dr "$driver" \
    '{diskName:$n,diskUUID:$u,diskDriver:$dr,state:"ready"}')"
  log "  disk $disk ($path) -> UUID $uuid"
  if [ "$APPLY" -ne 1 ]; then
    continue
  fi

  b64="$(printf '%s' "$cfg" | base64 | tr -d '\n')"
  cat > "$TMP/diskinit.yaml" <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: dr-diskinit
  namespace: $LONGHORN_NAMESPACE
spec:
  nodeName: $NODE_NAME
  hostNetwork: true
  restartPolicy: Never
  tolerations:
    - operator: Exists
  containers:
    - name: init
      image: busybox:1.36
      command:
        - sh
        - -c
        - "mkdir -p /host/replicas && echo $b64 | base64 -d > /host/longhorn-disk.cfg && chmod 0644 /host/longhorn-disk.cfg && chmod 0755 /host/replicas"
      volumeMounts:
        - name: host
          mountPath: /host
  volumes:
    - name: host
      hostPath:
        path: "$path"
        type: Directory
EOF
  "$KUBECTL" -n "$LONGHORN_NAMESPACE" delete pod dr-diskinit --ignore-not-found --wait=true --timeout=60s >/dev/null 2>&1 || true
  "$KUBECTL" apply -f "$TMP/diskinit.yaml" >/dev/null
  phase=""
  for _ in $(seq 1 60); do
    phase="$("$KUBECTL" -n "$LONGHORN_NAMESPACE" get pod dr-diskinit -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    [ "$phase" = "Succeeded" ] && break
    if [ "$phase" = "Failed" ]; then
      "$KUBECTL" -n "$LONGHORN_NAMESPACE" logs pod/dr-diskinit >&2 || true
      die "disk init pod failed for $disk"
    fi
    sleep 3
  done
  [ "$phase" = "Succeeded" ] || die "disk init pod timed out for $disk"
  "$KUBECTL" -n "$LONGHORN_NAMESPACE" delete pod dr-diskinit --wait=true --timeout=60s >/dev/null 2>&1 || true

  ready=""
  for _ in $(seq 1 60); do
    ready="$("$KUBECTL" -n "$LONGHORN_NAMESPACE" get "nodes.longhorn.io/$NODE_NAME" -o json 2>/dev/null \
      | "$JQ" -r --arg d "$disk" '.status.diskStatus[$d].conditions[]? | select(.type=="Ready") | .status' || true)"
    [ "$ready" = "True" ] && break
    sleep 3
  done
  [ "$ready" = "True" ] || die "Longhorn disk $disk did not become Ready"
done < <("$JQ" -r '.spec.disks // {} | to_entries[] | [.key, .value.path, (.value.diskDriver // "")] | @tsv' "$TMP/node.json")

log "Waiting for Longhorn manager, instance manager, engine image, and backup gateway"
"$KUBECTL" -n "$LONGHORN_NAMESPACE" rollout status daemonset/longhorn-manager --timeout=300s >/dev/null
for _ in $(seq 1 120); do
  im_ready="$("$KUBECTL" -n "$LONGHORN_NAMESPACE" get pods -l longhorn.io/component=instance-manager -o json 2>/dev/null \
    | "$JQ" -r '[.items[] | select(any(.status.conditions[]?; .type=="Ready" and .status=="True"))] | length' 2>/dev/null || echo 0)"
  ei_ready="$("$KUBECTL" -n "$LONGHORN_NAMESPACE" get engineimages.longhorn.io -o json 2>/dev/null \
    | "$JQ" -r '[.items[] | select(any(.status.conditions[]?; .type=="ready" and .status=="True"))] | length' 2>/dev/null || echo 0)"
  if [ "${im_ready:-0}" -gt 0 ] && [ "${ei_ready:-0}" -gt 0 ]; then
    break
  fi
  sleep 5
done
[ "${im_ready:-0}" -gt 0 ] || die "no ready Longhorn instance manager"
[ "${ei_ready:-0}" -gt 0 ] || die "no ready Longhorn engine image"
sleep 10
if "$KUBECTL" -n "$BACKUP_NAMESPACE" get deployment rclone-s3 >/dev/null 2>&1; then
  "$KUBECTL" -n "$BACKUP_NAMESPACE" rollout status deployment/rclone-s3 --timeout=300s >/dev/null
fi

"$KUBECTL" -n "$LONGHORN_NAMESPACE" get volumes.longhorn.io -o json > "$TMP/volumes.json"
"$KUBECTL" -n "$LONGHORN_NAMESPACE" get backups.longhorn.io -o json > "$TMP/backups.json"
"$KUBECTL" get pv -o json > "$TMP/pvs.json"
"$KUBECTL" get pvc -A -o json > "$TMP/pvcs.json"

restore_volume() {
  local old_vol="$1" backup backup_name url size access_mode frontend data_engine new_vol
  backup="$("$JQ" -c --arg v "$old_vol" \
    '[.items[] | select(.status.state=="Completed" and .metadata.labels["backup-volume"]==$v)]
     | sort_by(.status.snapshotCreatedAt) | last // empty' "$TMP/backups.json")"
  if [ -z "$backup" ]; then
    log "SKIP $old_vol: no completed backup found"
    return 1
  fi
  backup_name="$("$JQ" -r '.metadata.name' <<<"$backup")"
  url="$("$JQ" -r '.status.url' <<<"$backup")"
  size="$("$JQ" -r '.status.volumeSize' <<<"$backup")"
  if [[ "$old_vol" == pvc-* ]]; then
    new_vol="dr-${old_vol#pvc-}"
  else
    new_vol="dr-${old_vol:0:37}"
  fi
  access_mode="$("$JQ" -r --arg v "$old_vol" '.items[] | select(.metadata.name==$v) | .spec.accessMode // "rwo"' "$TMP/volumes.json")"
  frontend="$("$JQ" -r --arg v "$old_vol" '.items[] | select(.metadata.name==$v) | .spec.frontend // "blockdev"' "$TMP/volumes.json")"
  data_engine="$("$JQ" -r --arg v "$old_vol" '.items[] | select(.metadata.name==$v) | .spec.dataEngine // "v1"' "$TMP/volumes.json")"

  local pv_json pvc_json pv_name pvc_name pvc_ns
  pv_json="$("$JQ" -c --arg v "$old_vol" \
    '.items[] | select(.spec.csi.volumeHandle==$v) // empty' "$TMP/pvs.json")"
  if [ -z "$pv_json" ]; then
    log "SKIP $old_vol: no matching PersistentVolume found"
    return 1
  fi
  pv_name="$("$JQ" -r '.metadata.name' <<<"$pv_json")"
  pvc_name="$("$JQ" -r '.spec.claimRef.name // empty' <<<"$pv_json")"
  pvc_ns="$("$JQ" -r '.spec.claimRef.namespace // empty' <<<"$pv_json")"
  if [ -z "$pvc_name" ] || [ -z "$pvc_ns" ]; then
    log "SKIP $old_vol: PersistentVolume $pv_name has no claimRef"
    return 1
  fi
  pvc_json="$("$JQ" -c --arg ns "$pvc_ns" --arg n "$pvc_name" \
    '.items[] | select(.metadata.namespace==$ns and .metadata.name==$n) // empty' "$TMP/pvcs.json")"
  if [ -z "$pvc_json" ]; then
    log "SKIP $old_vol: PVC $pvc_ns/$pvc_name not found"
    return 1
  fi

  log "Restoring $old_vol -> $new_vol from $backup_name ($size bytes)"
  if [ "$APPLY" -ne 1 ]; then
    return 0
  fi

  local attempt deadline state restore_required failed failed_msg
  local restored=0
  for attempt in $(seq 1 3); do
    [ "$attempt" -gt 1 ] && sleep 15
    "$KUBECTL" -n "$LONGHORN_NAMESPACE" delete volume "$new_vol" --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1 || true
    "$JQ" -n --arg n "$new_vol" --arg ns "$LONGHORN_NAMESPACE" --arg size "$size" \
      --arg url "$url" --arg access "$access_mode" --arg frontend "$frontend" --arg engine "$data_engine" \
      '{apiVersion:"longhorn.io/v1beta2",kind:"Volume",metadata:{name:$n,namespace:$ns},
        spec:{size:$size,fromBackup:$url,numberOfReplicas:1,frontend:$frontend,
              dataEngine:$engine,accessMode:$access,backupTargetName:"default"}}' \
      | "$KUBECTL" apply -f - >/dev/null

    deadline=$((SECONDS + RESTORE_TIMEOUT))
    failed_msg=""
    while [ "$SECONDS" -lt "$deadline" ]; do
      "$KUBECTL" -n "$LONGHORN_NAMESPACE" get volume "$new_vol" -o json > "$TMP/volume.json" 2>/dev/null || true
      state="$("$JQ" -r '.status.state // empty' "$TMP/volume.json" 2>/dev/null || true)"
      restore_required="$("$JQ" -r '.status.restoreRequired | tostring' "$TMP/volume.json" 2>/dev/null || true)"
      failed="$("$JQ" -r '[.status.conditions[]? | select(.type=="Restore" and .status=="False" and .reason=="RestoreFailure")] | length' "$TMP/volume.json" 2>/dev/null || echo 0)"
      if [ "$state" = "detached" ] && [ "$restore_required" = "false" ]; then
        restored=1
        break
      fi
      if [ "$failed" != "0" ]; then
        failed_msg="$("$JQ" -r '.status.conditions[]? | select(.type=="Restore") | .message' "$TMP/volume.json" 2>/dev/null | head -1)"
        break
      fi
      sleep 5
    done
    if [ "$restored" -eq 1 ]; then
      break
    fi
    if [ -n "$failed_msg" ]; then
      log "  attempt $attempt failed creating $new_vol: $failed_msg"
      continue
    fi
    log "  attempt $attempt timed out creating $new_vol (state=${state:-unknown}, restoreRequired=${restore_required:-unknown})"
  done
  [ "$restored" -eq 1 ] || { log "  failed to restore $old_vol"; return 1; }

  # Remove pods using the old PVC, then delete the old PVC/PV/Volume.
  while IFS=$'\t' read -r pod_ns pod_name; do
    [ -n "$pod_ns" ] || continue
    log "  removing pod $pod_ns/$pod_name using old PVC"
    "$KUBECTL" -n "$pod_ns" delete pod "$pod_name" --wait=false >/dev/null 2>&1 || true
  done < <("$JQ" -r --arg ns "$pvc_ns" --arg n "$pvc_name" \
    '.items[] | select(.metadata.namespace==$ns) | select(any(.spec.volumes[]?; .persistentVolumeClaim.claimName==$n)) | [.metadata.namespace,.metadata.name] | @tsv' \
    <("$KUBECTL" get pods -A -o json 2>/dev/null || echo '{"items":[]}'))

  for _ in $(seq 1 20); do
    "$KUBECTL" -n "$pvc_ns" patch pvc "$pvc_name" --type=merge -p '{"metadata":{"finalizers":[]}}' >/dev/null 2>&1 || true
    "$KUBECTL" -n "$pvc_ns" delete pvc "$pvc_name" --wait=false >/dev/null 2>&1 || true
    "$KUBECTL" get pv "$pv_name" -o json 2>/dev/null | "$JQ" -e '.metadata.deletionTimestamp != null' >/dev/null 2>&1 || \
      "$KUBECTL" delete pv "$pv_name" --wait=false >/dev/null 2>&1 || true
    if ! "$KUBECTL" -n "$pvc_ns" get pvc "$pvc_name" >/dev/null 2>&1 \
      && ! "$KUBECTL" get pv "$pv_name" >/dev/null 2>&1; then
      break
    fi
    sleep 1
  done
  "$KUBECTL" -n "$LONGHORN_NAMESPACE" delete volume "$old_vol" --wait=false >/dev/null 2>&1 || true

  local gone=0 va
  for _ in $(seq 1 120); do
    if ! "$KUBECTL" -n "$LONGHORN_NAMESPACE" get volume "$old_vol" >/dev/null 2>&1; then
      for va in $("$KUBECTL" get volumeattachments -o json 2>/dev/null | "$JQ" -r --arg pv "$pv_name" '.items[] | select(.spec.source.persistentVolumeName==$pv) | .metadata.name' || true); do
        "$KUBECTL" delete volumeattachment "$va" --ignore-not-found --wait=false >/dev/null 2>&1 || true
      done
      "$KUBECTL" -n "$LONGHORN_NAMESPACE" delete volumeattachments.longhorn.io "$old_vol" --ignore-not-found --wait=false >/dev/null 2>&1 || true
      "$KUBECTL" -n "$pvc_ns" patch pvc "$pvc_name" --type=merge -p '{"metadata":{"finalizers":[]}}' >/dev/null 2>&1 || true
      "$KUBECTL" -n "$pvc_ns" delete pvc "$pvc_name" --ignore-not-found --wait=false >/dev/null 2>&1 || true
      "$KUBECTL" patch pv "$pv_name" --type=merge -p '{"metadata":{"finalizers":[]}}' >/dev/null 2>&1 || true
      "$KUBECTL" delete pv "$pv_name" --ignore-not-found --wait=false >/dev/null 2>&1 || true
    fi
    if ! "$KUBECTL" -n "$LONGHORN_NAMESPACE" get volume "$old_vol" >/dev/null 2>&1 \
      && ! "$KUBECTL" get pv "$pv_name" >/dev/null 2>&1 \
      && ! "$KUBECTL" -n "$pvc_ns" get pvc "$pvc_name" >/dev/null 2>&1; then
      gone=1
      break
    fi
    sleep 2
  done
  if [ "$gone" -ne 1 ]; then
    log "  failed: old volume $old_vol or its PV/PVC still deleting"
    return 1
  fi

  "$JQ" --arg handle "$new_vol" '
    {apiVersion:"v1",kind:"PersistentVolume",
     metadata:{name:.metadata.name,
       labels:(.metadata.labels//{}),
       annotations:((.metadata.annotations//{}) | del(.["pv.kubernetes.io/bind-completed"],.["pv.kubernetes.io/bound-by-controller"],.["volume.kubernetes.io/storage-provisioner"],.["volume.beta.kubernetes.io/storage-provisioner"]))},
     spec:{capacity:.spec.capacity,volumeMode:(.spec.volumeMode//"Filesystem"),
       accessModes:.spec.accessModes,persistentVolumeReclaimPolicy:(.spec.persistentVolumeReclaimPolicy//"Delete"),
       storageClassName:.spec.storageClassName,
       csi:(.spec.csi | .volumeHandle=$handle)}}' <<<"$pv_json" > "$TMP/new-pv.json"
  "$KUBECTL" apply -f "$TMP/new-pv.json" >/dev/null || { log "  failed to create PV $pv_name"; return 1; }

  "$JQ" --arg pv "$pv_name" '
    {apiVersion:"v1",kind:"PersistentVolumeClaim",
     metadata:{name:.metadata.name,namespace:.metadata.namespace,
       labels:(.metadata.labels//{}),
       annotations:((.metadata.annotations//{}) | del(.["kubectl.kubernetes.io/last-applied-configuration"],.["pv.kubernetes.io/bind-completed"],.["pv.kubernetes.io/bound-by-controller"],.["volume.kubernetes.io/storage-provisioner"],.["volume.beta.kubernetes.io/storage-provisioner"]))},
     spec:{accessModes:.spec.accessModes,resources:.spec.resources,
       storageClassName:.spec.storageClassName,volumeMode:(.spec.volumeMode//"Filesystem"),
       volumeName:$pv}}' <<<"$pvc_json" | "$KUBECTL" apply -f - >/dev/null || { log "  failed to create PVC $pvc_ns/$pvc_name"; return 1; }

  local bound=0
  for _ in $(seq 1 60); do
    if "$KUBECTL" -n "$pvc_ns" get pvc "$pvc_name" -o json 2>/dev/null \
      | "$JQ" -e '.status.phase == "Bound"' >/dev/null 2>&1; then
      bound=1
      break
    fi
    sleep 2
  done
  [ "$bound" -eq 1 ] || { log "  failed to bind recreated PVC $pvc_ns/$pvc_name"; return 1; }
  log "  restored $pvc_ns/$pvc_name using Longhorn volume $new_vol"
}

failed_count=0
restored_count=0

while IFS= read -r vol; do
  [ -n "$vol" ] || continue
  if [ "${#WANTED[@]}" -gt 0 ]; then
    selected=0
    for w in "${WANTED[@]}"; do
      [ "$w" = "$vol" ] && selected=1 && break
    done
    [ "$selected" -eq 1 ] || continue
  fi
  if restore_volume "$vol"; then
    restored_count=$((restored_count + 1))
  else
    failed_count=$((failed_count + 1))
  fi
done < <("$JQ" -r '.items[].metadata.name' "$TMP/volumes.json" | sort)

if [ "${#WANTED[@]}" -gt 0 ]; then
  for w in "${WANTED[@]}"; do
    "$JQ" -e --arg v "$w" '.items[] | select(.metadata.name==$v)' "$TMP/volumes.json" >/dev/null 2>&1 \
      || { log "ERROR: volume $w not found in Longhorn"; failed_count=$((failed_count + 1)); }
  done
fi

log "Summary: restored=$restored_count failed=$failed_count apply=$APPLY"
if [ "$failed_count" -eq 0 ]; then
  if [ "$APPLY" -eq 1 ] && [ "$FLUX_PAUSED" -eq 1 ]; then
    log "Resuming Flux controllers"
    for dep in kustomize-controller helm-controller; do
      "$KUBECTL" -n flux-system scale deployment "$dep" --replicas=1 >/dev/null
    done
  fi
  exit 0
fi
if [ "$APPLY" -eq 1 ] && [ "$FLUX_PAUSED" -eq 1 ]; then
  log "Flux controllers remain paused at 0 replicas; fix the failure, rerun, then scale them back to 1"
fi
exit 1
