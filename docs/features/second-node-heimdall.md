# Second node and second replica: `heimdall` joins, and every volume gains a copy

- Status: proposed
- ADR: docs/adr/proposed/ADR-0024-second-node-worker.md
- Requested by: Nikolay, 2027-01-02, Home Ops
- Owner of the build: Bugsy
- Validated by: Quinn (see the Verdict section at the end)

## Goal

The ThinkPad `heimdall` becomes the cluster's second worker and its second Longhorn disk, so that losing
a node leaves every volume degraded but serving instead of gone. Nikolay notices it as a second `Ready`
line in `kubectl get nodes`, as two replicas per volume in Longhorn, and as the documented procedure for
adding node three.

Two phases, because the second cannot be safe before the first is true: **A** join the node and expose
its 476.9 GB disk to Longhorn; **B** raise the replica count and rebuild every existing volume onto it.
Phase B does not start until phase A's criteria pass.

## Non-goals

- **No second control plane and no etcd change.** `freyja` stays the only etcd member; the Talos member
  list must still show exactly one `controlplane`.
- **No third copy.** Two nodes can hold two replicas; `numberOfReplicas` is 2, never 3.
- **No change to the ingress design.** No new Gateway, no `externalTrafficPolicy` change, no second VIP,
  no unpinning of the announcer or of the Envoy proxy.
- **No app, namespace or HelmRelease changes.** Nothing is installed for this task; existing workloads
  may land on the new node, and that is all.
- **No preservation of NixOS.** The 238.5 GB disk is wiped on purpose (ADR-0024). Do not spend effort
  keeping it bootable, and do not back it up as part of the task.
- **No automation of node lifecycle** (no Cluster API, no Terraform for Talos, no Ansible).
- **Not** a hardware refresh: do not re-seat disks, change the battery, or move the machine.

## Acceptance criteria

1. `talosctl -n 10.50.10.162 get members` lists **exactly two** members: `freyja` `machineType:
   controlplane` and `heimdall` `machineType: worker`, both `phase: running`, both `Talos (v1.14.8)`.
2. `kubectl get nodes -o wide` shows `heimdall` `Ready`, `ROLES <none>`, `VERSION v1.37.4`,
   `INTERNAL-IP 10.50.10.163`; `kubectl get node heimdall -o jsonpath='{.status.allocatable}'` reports
   `cpu` ≥ `7000m` and `memory` ≥ `35000000Ki`; `kubectl get node heimdall -o
   jsonpath='{.spec.taints}'` prints nothing.
3. Talos is the only OS and the disks are the right way round: `talosctl -n 10.50.10.163 get disks -o
   yaml` lists `SAMSUNG MZVLW256HEHP-000L7` as the system disk and `SAMSUNG MZVKV512HAJH-000L1` with no
   system partitions; `talosctl -n 10.50.10.163 get volumestatus longhorn -o yaml` shows the `longhorn`
   user volume `ready: true`, and `talosctl -n 10.50.10.163 read /proc/mounts` contains
   `/var/mnt/longhorn` with roughly 440 GB.
4. Longhorn adopts the disk: `kubectl -n longhorn-system get nodes.longhorn.io` lists two rows, both
   `allowScheduling: true`, and `kubectl -n longhorn-system get nodes.longhorn.io heimdall -o
   jsonpath='{.status.diskStatus}'` shows one disk at `/var/mnt/longhorn` with `storageMaximum` ≈ 4.7e11
   bytes and at least 3e11 bytes schedulable.
5. Replica 2 is the default for anything new: `kubectl get sc longhorn -o
   jsonpath='{.parameters.numberOfReplicas}'` prints `2`, `kubectl -n longhorn-system get settings.longhorn.io
   default-replica-count -o jsonpath='{.value}'` contains `"v1":"2"`, and `… replica-soft-anti-affinity
   -o jsonpath='{.value}'` prints `true` — without that last one both replicas can land on one node and
   the whole exercise buys nothing.
6. Every volume that existed before the change is at **2 replicas, healthy, one copy per node**. This
   loop prints one row per volume and every row must read `healthy 2 freyja,heimdall`:

   ```sh
   for v in $(kubectl -n longhorn-system get volumes.longhorn.io -o jsonpath='{.items[*].metadata.name}'); do
     r=$(kubectl -n longhorn-system get volumes.longhorn.io "$v" -o jsonpath='{.status.robustness}')
     n=$(kubectl -n longhorn-system get volumes.longhorn.io "$v" -o jsonpath='{.spec.numberOfReplicas}')
     nodes=$(kubectl -n longhorn-system get replicas.longhorn.io -o jsonpath="{range .items[?(@.spec.volumeName==\"$v\")]}{.spec.nodeID}{\",\"}{end}" | sed 's/,$//')
     echo "$v $r $n $nodes"
   done
   ```
7. The sweep did not disturb the estate: `flux get kustomizations -A` is all `True`; no pod is
   `CrashLoopBackOff`; and the restart counts of the CloudNativePG pods, `nextcloud`, `paperless` and
   `mealie` are unchanged from the values recorded in the PR body before phase B.
8. Data survives a node loss. `talosctl -n 10.50.10.163 reboot`; while it is down every volume reports
   `robustness: degraded` and **none** reports `faulted`, and one HTTP check per app on the applications
   page still returns its normal status. Within 5 minutes of the node returning, `kubectl get node
   heimdall` is `Ready`, `talosctl -n 10.50.10.163 get addresses` still shows `10.50.10.163/24` on
   `eth0`, and every volume is back to criterion 6's baseline. Record the rebuild duration in the PR.
9. The LAN entry point did not move, read at all five places that can disagree:
   `kubectl get ciliuml2announcementpolicies.cilium.io home-ops -o
   jsonpath='{.spec.nodeSelector.matchLabels.kubernetes\.io/hostname}'` prints `freyja`. It is
   `matchLabels` and not `{.spec.nodeSelector.kubernetes\.io/hostname}`: the policy's `nodeSelector` is a
   `LabelSelector` struct, so a path straight through it prints nothing even when the guard is present
   (checked against the live object after the guard landed — the short path is empty, the `matchLabels`
   path prints `freyja`, and `{.spec.nodeSelector}` prints `{"matchLabels":{"kubernetes.io/hostname":"freyja"}}`);
   `kubectl -n envoy-gateway-system get deploy envoy-network-envoy-internal-1102ed95 -o
   jsonpath='{.spec.template.spec.nodeSelector.kubernetes\.io/hostname}'` prints `freyja` — the
   `EnvoyProxy` CR is `network/envoy` and its `envoyDeployment.pod.nodeSelector` is intent until Envoy
   Gateway renders it into that Deployment, so the Deployment is the evidence and the CR is not;
   `kubectl -n envoy-gateway-system get pod -l gateway.networking.k8s.io/gateway-name=envoy-internal -o
   wide` shows that pod `Running 2/2` with `NODE freyja` — a selector that renders but strands the pod
   `Pending` still prints `freyja` in every other read, so this is the clause that says the proxy exists;
   `kubectl -n kube-system get lease
   cilium-l2announce-envoy-gateway-system.envoy-network-envoy-internal-1102ed95 -o
   jsonpath='{.spec.holderIdentity}'` prints `freyja` — the lease holder is the only object that says who
   actually answers ARP for `10.50.10.60`, and it stays green when the proxy pod has moved;
   from a workstation on the LAN `ping -c1 10.50.10.60 && ip neigh show 10.50.10.60` shows
   `c8:5b:76:2e:29:8c` (`freyja`'s MAC — `arping` needs `CAP_NET_RAW` and does not run as this account),
   matching `talosctl -n 10.50.10.162 get links` → `bond0 … c8:5b:76:2e:29:8c`; and three hostnames from
   the applications page return the status codes recorded before the change.

   The Deployment's generated name `1102ed95` is `sha256("network/envoy-internal")[:8]`, derived from the
   Gateway rather than from the `EnvoyProxy` spec, so landing the guard does not rename it.
10. `talos/patches/heimdall.yaml` is in Git with no secret material (`grep -Eic 'token|BEGIN|LS0t'` → `0`)
    and is the only node artefact added — no `*.pem`, no `controlplane.yaml`, no `worker.yaml`, no
    `talosconfig`.
11. Docs follow the change: `docs/talos.md` has an "Adding a node" procedure whose worked example is
    `heimdall` (ISO URL, `apply-config --config-patch` line, the owner's physical steps, and the
    Longhorn `UserVolumeConfig`); `docs/architecture.md` no longer claims one machine runs everything and
    lists `heimdall` as worker + second storage node; `docs/storage-and-backups.md` states replica count
    2, two disks, and that a node outage makes volumes degraded-not-faulted.
12. Nothing was pushed to `main` and no secret appears in the diff; `git log origin/main --oneline -1` is
    unchanged by the work.
13. The battery's charge window is the one Nikolay states, and it survived the OS change. The "before"
    is **his statement of the window**, quoted in the PR body — not a reading, because there is none:
    the maintenance runtime serves no filesystem read (`talosctl read` has no `--insecure`, so
    `/sys/class/power_supply/BAT0/…` is unreachable before the install), and a post-install `60/80` is
    equally consistent with a window that was set to something else and then reset. After the install,
    `talosctl read -n 10.50.10.163 /sys/class/power_supply/BAT0/charge_control_start_threshold` and
    `…_end_threshold` (older kernels name them `charge_start_threshold` / `charge_stop_threshold`; accept
    either) print the same pair, and again after criterion 8's reboot. Pass = the pair equals what he
    stated; fail = it differs, and the fix is a one-off firmware or live-USB write because Talos has no
    service that re-applies it — record which happened. If he never states a window, the criterion is
    recorded `not executed — no readable baseline`; that does not block phase A or B, and the pair that
    is read is still reported.

## Design

### Files

| File | Change |
| --- | --- |
| `talos/patches/heimdall.yaml` | **new** — the non-secret machine patch: hostname, install disk, `longhorn` user volume, link alias, DHCP, kube network, kube-proxy off, flannel off |
| `kubernetes/infrastructure/longhorn/helmrelease.yaml` | `defaultSettings.defaultReplicaCount: 2`, `defaultSettings.replicaSoftAntiAffinity: true`, `persistence.defaultClassReplicaCount: 2` |
| `kubernetes/apps/kube-system/cilium/lb.yaml` | `nodeSelector` pinning `CiliumL2AnnouncementPolicy home-ops` to `freyja` |
| `kubernetes/infrastructure/network/envoyproxy.yaml` | `envoyDeployment.pod.nodeSelector` pinning the proxy to `freyja` |
| `docs/talos.md` | "Adding a node" section; `heimdall` row in the machine-patch table |
| `docs/architecture.md` | two machines: one control plane, one worker that also holds replicas |
| `docs/storage-and-backups.md` | replica count, second disk, what a node outage now does |
| `docs/diagrams/architecture.mmd` + `docs/img/architecture.svg` | only if the diagram shows a single node |

### `talos/patches/heimdall.yaml`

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
    match: disk.model == "SAMSUNG MZVLW256HEHP-000L7"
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
# The base worker config carries freyja's bond0 trio (LinkAliasConfig bond0-m0,
# BondConfig bond0, DHCPv4Config bond0) keyed on freyja's MAC. Delete them here
# instead of relying on the glob not matching: the L2 announcement policy
# selects any node with a bond0, and "the selector happens not to match" is not
# a guarantee (ADR-0024, Network).
apiVersion: v1alpha1
kind: LinkAliasConfig
name: bond0-m0
$patch: delete
---
apiVersion: v1alpha1
kind: BondConfig
name: bond0
$patch: delete
---
apiVersion: v1alpha1
kind: DHCPv4Config
name: bond0
$patch: delete
---
apiVersion: v1alpha1
kind: UserVolumeConfig
name: longhorn
provisioning:
  diskSelector:
    match: disk.model == "SAMSUNG MZVKV512HAJH-000L1"
  minSize: 10GiB
  grow: true
```

There is deliberately **no `KubeProxyConfig`** in this patch: Talos rejects it on a worker
(`the following document kinds are only allowed on control plane machines: [KubeProxyConfig]`), and it is
not needed — kube-proxy is a control-plane workload, and the base worker config this patch is applied over
already carries the estate's network settings.

Values that must not be "corrected" later:

- **The install disk is the small one.** `wipe: true` on `SAMSUNG MZVLW256HEHP-000L7` destroys the NixOS
  install — Nikolay accepted that on 2027-01-02. The two selectors name two *different* models on
  purpose: a single wrong model string must not be able to both install and grab the volume disk.
- The installer image is the **existing** schematic (`talos/schematic.yaml`, ID `640482eb…`), not a rebuild:
  every extension is Intel-relevant, the P51 is Intel, one schematic ID for the estate is the point, and
  `v1.14.8` matches `freyja`. Same digest as `https://factory.talos.dev/image/640482eb…/v1.14.8/metal-amd64.iso`
  (610,611,200 bytes).
- `UserVolumeConfig` name `longhorn` is not free choice: it becomes `/var/mnt/longhorn`, which is
  `defaultSettings.defaultDataPath` in the Longhorn HelmRelease and what `freyja` already uses. `grow:
  true` lets Longhorn use the whole 476.9 GB.
- `eth0` is what Talos names the NIC under `net.ifnames=0`; the alias pins it by MAC and driver and
  matches `devices: bond+,eth0` in the Cilium values. It is **not** called `bond0` — one NIC on this
  machine, and a fake bond name is exactly the fiction this ADR refuses. The base `worker.yaml` is never
  edited: the patch *deletes* that file's `bond0` documents by name (`$patch: delete`), so the node has no
  `bond0` at all rather than a `bond0` whose selector happens not to match. Verify with
  `talosctl apply-config --dry-run … | grep -c 'kind: BondConfig'` → `0` before the real apply.

### Longhorn values

`kubernetes/infrastructure/longhorn/helmrelease.yaml`:

```yaml
    defaultSettings:
      defaultDataPath: /var/mnt/longhorn
      defaultReplicaCount: 2
      replicaSoftAntiAffinity: true
      allowRecurringJobWhileVolumeDetached: true
    persistence:
      defaultClass: true
      defaultClassReplicaCount: 2
```

`replicaSoftAntiAffinity` is `false` in the cluster today (verified: `kubectl -n longhorn-system get
settings.longhorn.io replica-soft-anti-affinity -o jsonpath='{.value}'` → `false`). With two nodes and
without it, both replicas of a volume may sit on `freyja` and the change would look done while buying
nothing. It is part of this task, not a follow-up.

### Network, as verified 2027-01-02

Subnet Sheriff read UniFi and both live objects; this is what the builder can rely on, and nothing else
in the network changes:

- **The address is fixed.** Reservation id `0a4c6110-fb64-4aff-9ad5-50d158222c7b`, `use_fixedip: true`,
  MAC `c8:5b:76:fa:ed:a1`, client name `heimdall`, sitting below the MGMT-NET pool
  (`10.50.10.180`–`10.50.10.254` on VLAN 10). No dynamic lease can be handed `.163`, so criterion 2's
  `INTERNAL-IP` and every `talosctl -n 10.50.10.163` call are stable across the wipe and reboots.
- **A LAN-only name appears by itself.** `heimdall.nikolov.fyi → 10.50.10.163` is synthesised by the
  gateway from the reservation's hostname. It is not a hand-made local-DNS row and returns no public
  answer, so there is nothing to add and nothing to check — do not create a DNS row for it.
- **The guards were step 1, and they landed.** Neither `nodeSelector` was in Git or in the cluster on
  2027-01-02; both came in with #49 (`35b2446`) and are live from `main@73c3ce2`. The VIP is pinned to
  `freyja` now, not merely placed there. What still has to hold before the node join is criterion 9's
  read-back, all five reads — the pin, the rendered Deployment, the scheduled pod, the lease holder and
  the ARP entry — because any one of them alone goes green on a broken entry point.
- **`bond0` is what moves the VIP.** The policy's `interfaces: [^bond0$]` selects any node that has a
  `bond0`. `heimdall`'s patch aliases its NIC to `eth0` for that reason; the base `worker.yaml` kept with
  the admin credentials (`~/.config/talos/freyja/trial-config/worker.yaml`) still builds `bond0` and
  `hostname: freyja` for `freyja`'s MAC. Apply `talos/patches/heimdall.yaml` **as a patch on top of it**
  and do not retarget the base file's `LinkAliasConfig` at heimdall — a `bond0` there makes the policy
  select the new node, and with `externalTrafficPolicy: Local` and one proxy replica a `.60` announced
  by `heimdall` dead-ends.
- **Nothing else moves.** No port forwards, no dynamic DNS, no VPN tunnels, no `cloudflared` workload,
  cert `wildcard-nikolov-fyi-tls` unchanged, and `.163` is already in the `Allow nixos laptop to k3s
  nodes` IP list, so rejoining opens no rule. A stale second reservation named `heimdall`
  (`10.10.1.45`, MAC `e4:5f:01:29:2a:cb`) exists in UniFi — out of scope, do not touch it.

### Capacity, so nobody schedules a 300 GB volume later

Each node must be able to hold the **whole** dataset, because either one may end up with both replicas
after a rebuild. Today: 31 Longhorn volumes, 185 GiB scheduled on `freyja`'s 465.5 GiB disk with 139.7 GiB
reserved (30% of the default disk) → about 326 GiB usable. `heimdall`'s 476.9 GB disk gives ≈ 444 GiB
maximum and, at the same 30% reserve, ≈ 311 GiB usable. So the two-replica estate fits with roughly 125
GiB of headroom per node, and the practical ceiling is a dataset of ~300 GiB until a third disk exists.

### Phase B — raising the 31 existing volumes

`defaultReplicaCount` only affects volumes created afterwards, so the existing ones are patched one at a
time, never in a loop that does not wait:

```sh
kubectl -n longhorn-system patch volumes.longhorn.io <volume> --type merge -p '{"spec":{"numberOfReplicas":2}}'
```

Rules for the sweep:

- One volume at a time; wait for `healthy` **and** for the replica pair `{freyja,heimdall}` before the
  next. A volume that does not reach `healthy` in 30 minutes is left as-is, reported, and the sweep stops.
- Start with the smallest, non-database volumes to prove the mechanism, and leave the CloudNativePG
  volumes for the middle of the window when nothing is writing: a replica rebuild on an attached engine
  is real IO.
- Do not run it between 00:25 and 02:00: the `daily-backup` RecurringJob and the rebuild would fight for
  the same two disks.
- Expect hours, not minutes: 185 GiB across a 1 GbE link, with `concurrent-replica-rebuild-per-node-limit`
  at today's `5` per node. Record the wall time; it is the number that tells Nikolay whether node three
  is worth its power draw.
- Order of the whole task: guards → join the node → Longhorn adopts the disk (phase A criteria) → only
  then the Helm values and the sweep. Raising the replica count before a second disk exists leaves new
  volumes degraded on creation.

### Procedure

1. **Guards first, through Flux**: land the two `nodeSelector`s, merge, `flux reconcile kustomization
   cilium` and `infrastructure`, and confirm criterion 9's readings *before* a second node exists.
2. **Owner:** write the ISO to a USB stick —
   `https://factory.talos.dev/image/640482ebce505b71d8c7043bbebd694f1aa85e459cc26e72d8d519dff1f3275b/v1.14.8/metal-amd64.iso`
   — plug in ethernet and AC, boot from it, and leave the machine in maintenance mode.
3. **Builder:** confirm the disk models from the live maintenance node **before** applying anything, so
   the destructive selector is verified rather than assumed:

   ```sh
   talosctl -n 10.50.10.163 get disks -o yaml | grep -E 'model|size|systemDisk'
   ```
   Expected: `MZVLW256HEHP-000L7` (238.5 GB) and `MZVKV512HAJH-000L1` (476.9 GB), neither marked
   `systemDisk`. If the model strings differ by so much as a suffix, stop and fix the patch.
4. **Builder:** dry-run the merged config before applying it, and make the check fail loudly. Two traps
   sit in this one line and both make it pass without checking anything: `apply-config --dry-run` writes
   the diff to **stderr**, and `grep -c` exits 1 when the count is 0 — exactly when the config is right.

   ```sh
   if talosctl apply-config --insecure -n 10.50.10.163 --dry-run \
        -f ~/.config/talos/freyja/trial-config/worker.yaml \
        --config-patch @talos/patches/heimdall.yaml 2>&1 \
        | grep -qE 'kind: (BondConfig|KubeProxyConfig)'; then
     echo 'bond0 or KubeProxyConfig survived the patch — stop before the wipe'; exit 1
   fi
   ```

   Proven against the live maintenance node in both directions: the base config **alone** matches
   (`BondConfig`), base + patch matches nothing, and the merged set is 17 documents — one
   `UnattendedInstallConfig` on `MZVLW256HEHP-000L7` with `wipe: true`, one `eth0` alias on
   `c8:5b:76:fa:ed:a1`, one `longhorn` volume on `MZVKV512HAJH-000L1`, and the base file's
   `wipe: false` install line replaced rather than merged. Then the same command without `--dry-run`.
   `worker.yaml` carries the cluster CA and tokens; it stays with the admin credentials and never enters
   Git. If it is missing, the task stops — do not regenerate the cluster's secrets to get one.
5. **Builder:** wait for install + reboot, prove criteria 1–4 and 10, then change the Longhorn values and
   run the sweep (phase B) to prove criteria 5–8.
6. **Owner:** set Talos first in the boot order; nothing else to restore, the old OS is gone by design.

`talosctl apply-config` prints a plan and re-running is safe. Nothing here runs `talosctl reset`: that is
the rollback and it is the owner's call.

## Failure behaviour

| Failure | What the operator sees | Recovery |
| --- | --- | --- |
| Disk selector matches nothing | Node stays in maintenance mode, never registers | Fix the selector from `talosctl get disks` and re-apply |
| Selectors swapped | Talos installs onto the 476.9 GB disk and the `longhorn` volume lands on what is left of the 238.5 GB one | Catch it at procedure step 3, before applying. Afterwards: reinstall, both disks again |
| Wrong MAC in the link alias | No DHCP address on `eth0`, Cilium finds no `eth0`, kubelet never Ready, console shows the maintenance prompt | Correct the patch and re-apply; the console is the only way in |
| `longhorn` volume not adopted | `kubectl -n longhorn-system get nodes.longhorn.io heimdall` exists with `disks: {}` | Check `/var/mnt/longhorn` is mounted on the node and that `defaultDataPath` matches; Longhorn creates the disk within a minute or two |
| A sweep volume never reaches `healthy` | That volume stays `degraded`, the new replica sits `starting` or `rebuilding` forever | Stop the sweep, `spec.numberOfReplicas: 1` on that volume, report it; the rest of the estate is untouched |
| Anti-affinity left `false` | Criterion 6 shows both replicas with `nodeID: freyja` for some volumes, criterion 5 fails | Set it true and let Longhorn re-place the second replica; nothing is lost |
| Node drops off (NIC hang, power) | `NotReady` in ~40 s, every volume `degraded`, apps keep serving, rebuild starts when it returns | Power-cycle by hand; record how long the rebuild takes |
| The charge window (60/80 today) does not survive the wipe | Criterion 13 shows a different pair after the install, and the pack will sit at 100% on AC for the rest of its life — the exact wear the window exists to prevent, on a machine that has just been made a data holder | Set the pair once from firmware or a live USB and re-read it; Talos cannot re-apply it, so it is an owner step, not a repo change |
| L2 or Envoy guard wrong | `10.50.10.60` stops answering for every LAN name at once | Revert the guard through Flux; unrelated to the node |
| Rollback | — | `spec.numberOfReplicas: 1` per volume and the Helm values back to 1; `talosctl -n 10.50.10.163 reset --graceful=false` and delete the patch. NixOS is not coming back; that is accepted |

## Test plan

- Criteria 1–3: `talosctl -n 10.50.10.162 get members`, `kubectl get node heimdall -o jsonpath=…`,
  `talosctl -n 10.50.10.163 get disks -o yaml`, `… get volumestatus longhorn -o yaml`, `… read /proc/mounts`.
- Criterion 4: `kubectl -n longhorn-system get nodes.longhorn.io -o wide` and the `diskStatus` jsonpath.
  Expected two nodes, two disks, ≥ 3e11 bytes schedulable on `heimdall`.
- Criterion 5: the three `jsonpath` reads. Expected `2`, `{"v1":"2","v2":"2"}`, `true`.
- Criterion 6: the loop above, run before the sweep (all `1`) and after (all `healthy 2
  freyja,heimdall`). Keep both outputs in the PR.
- Criterion 7: `flux get kustomizations -A` before and after; `kubectl get pods -A -o
  custom-columns=NS:.metadata.namespace,NAME:.metadata.name,RESTARTS:.status.containerStatuses[*].restartCount`
  captured before the sweep and compared after.
- Criterion 8: `talosctl -n 10.50.10.163 reboot`, then poll volumes and one HTTP check per app during
  the outage and after the rebuild; record the rebuild wall time. This reboots only the new node and is
  allowed. `talosctl reset` is not part of the test plan and needs Nikolay.
- Criterion 9: **all five reads in the criterion are the evidence; this line is a reminder, not the list.**
  Capture the policy field, the rendered Deployment, the scheduled pod, the lease holder, and the LAN
  ARP entry — an entry that quotes only the HTTP codes and the `ip neigh` MAC comes back unevidenced for
  the first three. `curl -sS -o /dev/null -w '%{http_code}'` for three hostnames before and after, and
  from a LAN workstation `ping -c1 10.50.10.60 && ip neigh show 10.50.10.60` resolves to
  `c8:5b:76:2e:29:8c` (`freyja`'s MAC). `arping` is not usable here — it needs `CAP_NET_RAW` and returns
  `socket: Operation not permitted` under this account, so do not reach for it and do not explain the
  failure away.
- Criterion 10: the `grep -Eic`, plus `git grep -I -l 'LS0t\|BEGIN' -- talos/` returns only pre-existing
  files.
- Criterion 11: follow the "Adding a node" section on paper; every path and command in it must exist.
- Regression: no PVC changes capacity, `kubectl get pvc -A` count unchanged at 31, and Longhorn shows no
  `faulted` volume at any point in the sweep.

## Risks

| Risk | Likelihood | Impact | Mitigation |
| --- | --- | --- | --- |
| The L2 announcer or the Envoy proxy ends up on `heimdall`, and every LAN hostname goes dark | low — both selectors land first | high — the household notices within a minute | Guards applied and verified before the join, all five reads of criterion 9 — the policy field, the rendered Deployment, the scheduled pod, the lease holder, and `ping` + `ip neigh` from a workstation (`arping` cannot run as this account) |
| Every volume now has a replica on the least reliable machine, so one laptop hiccup degrades the whole estate at once | high — that is the design | medium — degraded, not lost; apps keep serving | Replica 2 keeps a healthy copy on `freyja`; criterion 8 measures the degrade-and-rebuild cycle once, on purpose |
| 185 GiB of rebuild over 1 GbE saturates both disks for hours, fighting the nightly backup | medium | medium — slow apps, one noisy night | Sweep outside 00:25–02:00 and one volume at a time; record the wall time |
| Both replicas land on one node, because anti-affinity is off today | medium if the setting is missed | high — the task would be marked done and buy nothing | `replicaSoftAntiAffinity: true` is in the values change, and criterion 5/6 fail without it |
| The install goes to the wrong disk and the design loses its storage volume | low — two distinct model strings, checked on the live node first | high — a reinstall of both disks | Procedure step 3 reads the real model strings before applying anything |
| `heimdall`'s disk fails: every volume is degraded at once, and `freyja` holds the only healthy copy | low | high — nothing is lost, but there is no redundancy for the duration | It is the same exposure the estate has today with one disk, now with a copy; off-cluster backups (ADR-0010) remain the answer |
| A future node copies this patch and quietly drops the `freyja`-pinned guards | medium | high | Named as a deliberate decision in ADR-0024; changing it needs its own ADR |

## Open prerequisites for the owner

- **Nikolay:** flash `metal-amd64.iso` for schematic `640482eb…`, plug in ethernet and AC, boot from it,
  leave the machine in maintenance mode. Secure Boot is already off; the BIOS expectations are "boot from
  USB, then Talos first" and "Wake on LAN off" if it is set (an I219 bug plus a scheduled wake is a bad
  pair). The NixOS install will not survive this — already agreed on 2027-01-02.
- **Subnet Sheriff (`subnet-sheriff`):** **answered 2027-01-02, closed.** `10.50.10.163` is a fixed DHCP
  reservation (UniFi id `0a4c6110-fb64-4aff-9ad5-50d158222c7b`), `use_fixedip: true`, MAC
  `c8:5b:76:fa:ed:a1`, client name `heimdall`, below the MGMT-NET pool `10.50.10.180`–`10.50.10.254` on
  VLAN 10, so no dynamic lease can take it. Nothing else moves: no port forwards, no dynamic DNS, no
  VPN tunnels, no `cloudflared`, no new firewall rule (`.163` already sits in `Allow nixos laptop to
  k3s nodes`). Two facts he found that this doc now carries: a LAN-only `heimdall.nikolov.fyi` record is
  synthesised from the reservation's hostname (see *Network*, above), and a stale second reservation
  named `heimdall` at `10.10.1.45` (MAC `e4:5f:01:29:2a:cb`) exists in the table — no conflict, deletion
  is the owner's call. Separately, he confirmed by inspection the same day that **neither guard was in
  place** — the live `CiliumL2AnnouncementPolicy home-ops` and `EnvoyProxy envoy` carried no
  `spec.nodeSelector`, and neither did the two manifests on `main` — which is why step 1 is real work and
  not a formality: until it merges, `10.50.10.60` stays on `freyja` only because `freyja` is the only
  node. He still owns the review of criterion 9's post-join evidence.
- **Nikolay:** **state** the charge window you set in NixOS (`60`/`80` unless you say otherwise). Criterion
  13 has no other baseline: the machine is now in maintenance mode, where `talosctl read` cannot reach
  `/sys` at all (`--insecure` does not exist for that verb), so the pair cannot be read before the wipe.
  Your statement is what the post-install read is compared against, and it is quoted in the PR body.
- **Nikolay:** approve the replica sweep window. It touches every volume the family uses and takes hours;
  it must not run while somebody is working in Paperless or Nextcloud.

## Verdict

(Quinn appends here: PASS/FAIL, date, evidence pointers. Nobody else edits this section.)
