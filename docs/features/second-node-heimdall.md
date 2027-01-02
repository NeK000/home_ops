# Second node: `heimdall` joins the cluster as a compute-only worker

- Status: proposed
- ADR: docs/adr/proposed/ADR-0024-second-node-worker.md
- Requested by: Nikolay, 2027-01-02, Home Ops
- Owner of the build: Bugsy
- Validated by: Quinn (see the Verdict section at the end)

## Goal

The ThinkPad `heimdall` becomes a second worker of the `freyja` cluster: joined, scheduling pods,
running the container network, and holding no data. Nikolay notices it as a second `Ready` line in
`kubectl get nodes`, as capacity when a workload is forced onto it, and as the documented procedure for
adding node three.

## Non-goals

- **No second control plane and no etcd change.** `freyja` stays the only etcd member; the Talos member
  list must still show exactly one `controlplane`.
- **No storage on `heimdall`.** No `UserVolumeConfig`, no Longhorn disk, no replica, no attempt to give
  the cluster redundant storage. Replica counts stay at 1.
- **No change to the ingress design.** No new Gateway, no `externalTrafficPolicy` change, no second VIP,
  no unpinning of the announcer.
- **No app, namespace or HelmRelease changes.** Nothing is installed for this task; the workloads that
  already exist may land on the new node, and that is all.
- **No automation of node lifecycle** (no Cluster API, no Terraform for Talos, no Ansible). The
  procedure is manual and documented, which is what this task is testing.
- **Not** a hardware refresh: do not re-seat disks, do not change the battery, do not move the machine.

## Acceptance criteria

1. `talosctl -n 10.50.10.162 get members` lists **exactly two** members: `freyja` with
   `machineType: controlplane` and `heimdall` with `machineType: worker`, both `phase: running`, both
   `Talos (v1.14.8)` — the same Talos release as `freyja`, no version skew.
2. `kubectl get nodes -o wide` shows `heimdall` `Ready`, `ROLES <none>`, `VERSION v1.37.4`,
   `INTERNAL-IP 10.50.10.163`. `kubectl get node heimdall -o jsonpath='{.status.allocatable}'` reports
   `cpu` of at least `7000m` and `memory` of at least `35000000Ki`.
3. The new node carries no taint that would keep ordinary pods off it: `kubectl get node heimdall
   -o jsonpath='{.spec.taints}'` prints nothing (or an empty list), and it carries no
   `node-role.kubernetes.io/control-plane` label.
4. Container networking works on the new node. A pod forced there resolves cluster DNS and reaches the
   gateway VIP: `kubectl run netcheck --rm -i --restart=Never --image=busybox:1.36 --overrides='{"spec":{"nodeName":"heimdall"}}'
   -- sh -c 'nslookup kubernetes.default && nc -z -w3 10.50.10.60 443 && echo NET-OK'` prints `NET-OK`.
5. The node is storage-free. `kubectl -n longhorn-system get nodes.longhorn.io heimdall -o
   jsonpath='{.spec.disks}'` prints `{}` (or the resource has no disk entry), and
   `kubectl -n longhorn-system get replicas.longhorn.io -A -o wide | grep -c heimdall` prints `0`. No
   `longhorn` volume exists on the node: `talosctl -n 10.50.10.163 get volumestatus` shows the system
   volumes only.
6. The LAN entry point did not move. `kubectl get ciliuml2announcementpolicies.cilium.io home-ops -o
   jsonpath='{.spec.nodeSelector}'` prints `{"matchLabels":{"kubernetes.io/hostname":"freyja"}}`;
   `kubectl -n envoy-gateway-system get pods -o wide -l
   gateway.envoyproxy.io/owning-gateway-name=envoy-internal` shows its pod `Running` on `freyja`; and
   `curl -sS -o /dev/null -w '%{http_code}\n' https://monitoring.nikolov.fyi` returns the same status as
   recorded in the PR body before the change (302 or 200 — record, do not assume).
7. The node survives a cold restart without a human. `talosctl -n 10.50.10.163 reboot`, then within 5
   minutes `kubectl get node heimdall` is `Ready` again, and `talosctl -n 10.50.10.163 get addresses`
   still shows `10.50.10.163/24` on `eth0` — which proves both the DHCP reservation and the link alias.
8. `talos/patches/heimdall.yaml` is in Git and holds no secret material:
   `grep -Eic 'token|BEGIN|LS0t' talos/patches/heimdall.yaml` prints `0`, and the file is the only node
   artefact added (no `*.pem`, no `controlplane.yaml`, no `worker.yaml`, no `talosconfig`).
9. `docs/talos.md` has an "Adding a node" procedure whose worked example is `heimdall`, listing the
   installer image URL, the `talosctl apply-config --config-patch` invocation, and the physical steps
   that belong to Nikolay; `docs/architecture.md` no longer says one machine runs everything and lists
   `heimdall` as a compute-only worker, or the diagram plus its `.mmd` source is updated to match.
10. Nothing was pushed to `main` and no secret appears in the diff: the work arrives as a PR against
    `main`, and `git log origin/main --oneline -1` is unchanged by it.

## Design

### Files

| File | Change |
| --- | --- |
| `talos/patches/heimdall.yaml` | **new** — the non-secret machine patch for the node |
| `kubernetes/apps/kube-system/cilium/lb.yaml` | add `nodeSelector` to `CiliumL2AnnouncementPolicy home-ops` |
| `kubernetes/infrastructure/network/envoyproxy.yaml` | add `envoyDeployment.pod.nodeSelector` |
| `docs/talos.md` | new "Adding a node" section; `heimdall` row in the machine-patch table |
| `docs/architecture.md` | node topology: two machines, one control plane, one compute-only worker |
| `docs/diagrams/architecture.mmd` + `docs/img/architecture.svg` | only if the diagram shows a single node |

Nothing else. No namespace, no HelmRelease, no Flux Kustomization, no DNS record.

### `talos/patches/heimdall.yaml`

One document per concern, same style as `talos/patches/freyja.yaml`:

```yaml
apiVersion: v1alpha1
kind: HostnameConfig
auto: "off"
hostname: heimdall
---
apiVersion: v1alpha1
kind: UnattendedInstallConfig
installer:
  image: factory.talos.dev/metal-installer/640482ebce505b71d8c7043bbebd694f1aa85e459cc26e72d8d519dff1f3275b:v1.14.8
provisioning:
  diskSelector:
    match: disk.model == "SAMSUNG MZVKV512HAJH-000L1"
  wipe: true
---
apiVersion: v1alpha1
kind: LinkAliasConfig
name: eth0
selector:
  match: glob("c8:5b:76:fa:ed:a1", mac(link.hardware_addr)) && glob("e1000e", link.driver)
---
apiVersion: v1alpha1
kind: DHCPv4Config
name: eth0
---
apiVersion: v1alpha1
kind: KubeNetworkConfig
dnsDomain: cluster.local
podSubnets:
  - 10.69.0.0/16
serviceSubnets:
  - 10.96.0.0/16
---
apiVersion: v1alpha1
kind: KubeFlannelCNIConfig
$patch: delete
---
apiVersion: v1alpha1
kind: KubeProxyConfig
enabled: false
```

Notes on the values, so they are not "fixed" later by accident:

- The installer image is the **existing** schematic (`talos/schematic.yaml`, ID `640482eb…`). It is not
  rebuilt: every extension in it is Intel-relevant and the P51 is Intel, and one schematic ID for the
  whole estate is the point. `v1.14.8` matches `freyja`.
- `wipe: true` is scoped to the 476.9 GB model string *only*, which is the empty disk. It is deliberately
  not the NixOS disk (`SAMSUNG MZVLW256HEHP-000L7`), which must survive with its partitions and boot
  entry intact.
- `eth0` is the name Talos gives the NIC with `net.ifnames=0` (from the schematic's kernel args). The
  `LinkAliasConfig` pins it by MAC and driver so the name does not depend on boot order, and so it
  matches `devices: bond+,eth0` in `kubernetes/apps/kube-system/cilium/values.yaml`. It is named `eth0`,
  **not** `bond0`: there is one NIC on this machine and pretending otherwise is what this ADR refuses.
- No `UserVolumeConfig`, no `KubeNodeConfig` taint edit: a worker is untainted by default and there is no
  Longhorn disk to declare.

### Network guards

`kubernetes/apps/kube-system/cilium/lb.yaml`, in `CiliumL2AnnouncementPolicy home-ops`:

```yaml
spec:
  nodeSelector:
    matchLabels:
      kubernetes.io/hostname: freyja
```

Today the announcer is already excluded from `heimdall` in practice, because the policy only allows
`^bond0$` and `heimdall` has no `bond0`. That is a coincidence of naming, not a decision: the explicit
selector makes it one. It is removed, deliberately, by whatever ADR first designs a moveable VIP.

`kubernetes/infrastructure/network/envoyproxy.yaml`:

```yaml
spec:
  provider:
    type: Kubernetes
    kubernetes:
      envoyService:
        externalTrafficPolicy: Local
        type: LoadBalancer
      envoyDeployment:
        replicas: 1
        pod:
          nodeSelector:
            kubernetes.io/hostname: freyja
```

`externalTrafficPolicy: Local` means the VIP needs an Envoy endpoint on the node that announces it. One
replica pinned to `freyja` keeps that true and keeps today's behaviour byte-for-byte.

### Procedure

Owner steps (Nikolay, physical) and builder steps (Bugsy, on `thor`) in the order they must happen:

1. **Guards first, through Flux.** Land the two `nodeSelector`s in a PR, merge, `flux reconcile
   kustomization cilium` / `infrastructure`, and confirm criterion 6's readings *before* the new node
   exists. Ordering matters: with the guards in place the join cannot steal the VIP, with the node first
   there is a window where it can.
2. **Owner:** write the ISO to a USB stick — `https://factory.talos.dev/image/640482ebce505b71d8c7043bbebd694f1aa85e459cc26e72d8d519dff1f3275b/v1.14.8/metal-amd64.iso`
   (610,611,200 bytes; the same image `freyja` was installed from). Secure Boot is already off.
3. **Owner:** connect the ethernet cable, plug in AC, boot from the stick, and leave the machine at the
   maintenance-mode prompt. Note the boot entry order — Talos' entry must be first, the NixOS entry stays
   available.
4. **Builder:** from `thor`, apply the cluster's stored worker config plus the repo patch, without
   copying either file anywhere:

   ```sh
   talosctl apply-config --insecure -n 10.50.10.163 \
     -f ~/.config/talos/freyja/trial-config/worker.yaml \
     --config-patch @talos/patches/heimdall.yaml
   ```
   `worker.yaml` carries the cluster CA and tokens; it lives with the admin credentials and never enters
   Git. If it is missing, the node cannot be joined and the task stops — do not regenerate the cluster's
   secrets to get one.
5. **Builder:** wait for the install and the reboot, then prove criteria 1–5 and 7. Then run the storage
   and reboot checks.
6. **Owner:** after delivery, boot the NixOS entry once to prove that install survived, then set Talos
   first again.

`talosctl apply-config` prints a plan and applies it; a repeat run is safe. Nothing in this procedure
runs `talosctl reset` — that is the rollback, and it is the owner's call.

## Failure behaviour

| Failure | What the operator sees | Recovery |
| --- | --- | --- |
| Disk selector matches nothing | Node stays in maintenance mode; `talosctl -n 10.50.10.163 dmesg` and the console show no matching disk; it never registers | `talosctl -n 10.50.10.163 get disks` from `thor` lists the real model strings; fix the selector and re-apply |
| Wrong MAC in the link alias | Node boots with no DHCP address on `eth0`; Cilium finds no `eth0` device and the kubelet never goes Ready; the console shows the maintenance prompt | Re-apply a corrected patch; the console is the only way in, which is why the machine needs to be reachable by hand |
| Hostname not applied | Node joins as `talos-xxxxx`; criterion 2 fails on the name, everything else passes | Re-apply the patch, node renames itself |
| Node drops off (NIC hang, power, lid) | `NotReady` within ~40 s; pods on it are rescheduled after the eviction timeout; no volume is affected because no replica lives there; the VIP is unaffected | Power-cycle by hand; document that this is the expected cost of a laptop worker |
| L2 or Envoy guard wrong or missing | `10.50.10.60` stops answering for every LAN name at once — the loudest possible failure | Revert the guard change through Flux; the node's membership is irrelevant to it |
| Talos install wrote to the NixOS disk | NixOS will not boot when the owner tries it | Owner stops and reports; the disk is not recoverable and that is the risk this task carries |
| Rollback | — | `talosctl -n 10.50.10.163 reset --graceful=false`, delete `talos/patches/heimdall.yaml`, revert the two `nodeSelector`s, restore boot order to NixOS. Owner-run; needs Nikolay's word |

`main` is protected and stays untouched; all of the above is a PR plus a manual `apply-config`.

## Test plan

- Criteria 1, 3, 5: `talosctl -n 10.50.10.162 get members`, `kubectl get node heimdall -o jsonpath=…`,
  `kubectl -n longhorn-system get nodes.longhorn.io heimdall -o jsonpath='{.spec.disks}'`,
  `… get replicas.longhorn.io -A -o wide | grep -c heimdall`. Expected: two members, no taints, `{}`,
  `0`.
- Criterion 2: `kubectl get node heimdall -o jsonpath='{.status.allocatable}'`. Expected `cpu` ≥
  `7000m`, `memory` ≥ `35000000Ki`. A laptop that reports 4 CPUs means `hyperthreading` is off in BIOS
  — a finding, not a failure of the build, and it goes in the Delivery section.
- Criterion 4: the `kubectl run` in the criterion; expected `NET-OK`. Repeat it once with
  `--overrides='{"spec":{"nodeName":"freyja"}}'` and expect the same, so a broken VIP path is not
  mistaken for a broken new node.
- Criterion 6: record `curl -sS -o /dev/null -w '%{http_code}'` for three hostnames from the applications
  page before the join, then after. Expected: identical. Also `arping -c2 10.50.10.60` / `ip neigh` from
  a LAN workstation should resolve to `freyja`'s MAC, not the laptop's.
- Criterion 7: `talosctl -n 10.50.10.163 reboot`, then poll `kubectl get node heimdall` for 5 minutes.
  This reboots only the new node; it is allowed. `talosctl reset` is **not** part of the test plan and
  requires Nikolay.
- Criterion 8: the `grep -Eic` above, plus `git grep -I -l 'LS0t\|BEGIN' -- talos/` returns only files
  that were already there.
- Criterion 9: read the two docs pages and follow the "Adding a node" section as written, on paper;
  every path and command in it must exist. Any command that only works because the author had shell
  history is a defect.
- Regression check: `flux get kustomizations -A` all `True` after the joins, `kubectl get pods -A |
  grep -v Running` shows only completed jobs, and no PVC gains or loses a replica.

## Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| The L2 announcer or the Envoy proxy ends up on `heimdall`, and every LAN hostname goes dark | low — both selectors land first | high — the whole household notices within a minute | Guards applied and verified before the join (criterion 6); `arping` check from a workstation |
| `heimdall`'s I219 NIC hangs under load, as it did under NixOS | medium | medium — that node goes `NotReady`, nothing else | No suspend, lid ignored, keep on AC; documented power-cycle; nothing important is scheduled there |
| A pod with a single-replica Longhorn volume is scheduled on `heimdall` and stalls when the laptop drops | medium | low — the app restarts elsewhere once the volume reattaches | Volumes stay on `freyja`; `iscsi-tools` is in the schematic, but cross-node attach is untested here and is a follow-up, not a criterion |
| The install writes to the NixOS disk and destroys the only other OS install | low — selector is by model string, the disks differ | high — unrecoverable | Owner confirms the model string on screen (`talosctl get disks`) before booting the installer; `wipe: true` is scoped to one model only |
| Battery or PSU gives out and the "node" silently disappears | low — on AC | low | It is not a UPS; do not put anything on it that cannot be rescheduled |
| A future node copies this patch and gets the `freyja`-pinned guards removed "because they were for freyja" | medium | high | The removed guard is named as a deliberate decision in the ADR; a change to it needs its own ADR |

## Open prerequisites for the owner

- **Nikolay:** confirm the empty 476.9 GB `SAMSUNG MZVKV512HAJH-000L1` is expendable, and flash
  `metal-amd64.iso` for schematic `640482eb…` to a USB stick. Secure Boot is already off; the only BIOS
  expectation is "boot from USB, then Talos first", plus "Wake on LAN off" if it is on (an I219 bug and a
  scheduled wake are a bad pair).
- **Subnet Sheriff (`subnet-sheriff`):** confirm `10.50.10.163` is a **fixed DHCP reservation** for
  `c8:5b:76:fa:ed:a1` and not a dynamic lease that could be handed to Talos' maintenance boot under a
  different MAC expectation, and own the review of the two `nodeSelector`s. This is quoted in the ADR's
  `Network:` line — an answer is required before `Pipeline: agreed`.
- **Nikolay:** after delivery, boot the NixOS entry once to confirm that install survived, then set
  Talos first in the boot order.

## Verdict

(Quinn appends here: PASS/FAIL, date, evidence pointers. Nobody else edits this section.)
