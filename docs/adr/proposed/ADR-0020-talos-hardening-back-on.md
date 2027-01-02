# ADR-0020 — Turn the Talos kernel hardening back on and drop the unused gvisor extension

- Status: proposed
- Pipeline: draft
- Date: 2027-01-01
- Deciders: Nikolay (request), Ada (proposal)
- Amends: ADR-0001 (the same machine and the same schematic; this narrows the cost that ADR records)
- Task: (to be written when the ADR is agreed)
- Network: none — no hostname; the machine is `10.50.10.162` and the change is a `talosctl upgrade` plus a reboot
- Evidence: `talos/schematic.yaml`, `talos/patches/freyja.yaml` (`installer.image`), `docs/talos.md`

## Context

`talos/schematic.yaml` ships a low-latency profile that is really a list of hardening features that
have been switched off:

```
extraKernelArgs: -init_on_alloc -init_on_free -selinux apparmor=0 init_on_alloc=0 init_on_free=0
                 mitigations=off intel_iommu=on iommu=pt net.ifnames=0 security=none
                 talos.auditd.disabled=1
```

`mitigations=off` removes the CPU mitigations for Spectre/MDS-class attacks, `security=none`
disables kernel lockdown, `apparmor=0` removes mandatory access control, `-selinux` keeps SELinux
off, `init_on_alloc=0`/`init_on_free=0` stop memory being zeroed on allocation and free, and
`talos.auditd.disabled=1` removes the audit trail. ADR-0001 recorded that trade as defensible
"because nothing is reachable from outside the LAN" — which the review found to be untrue: there is
one public name (ADR-0021), and in any case a family service with a browser session is exactly the
workload that benefits from a MAC and an audit log. The same file also installs the `gvisor`
extension, and **no pod in the cluster sets a gvisor `RuntimeClass`** (`grep -rn "runtimeClassName"
kubernetes/` returns nothing), so it is dead weight in every image build.

## Decision

**Phase 1 — take the cheap half: restore the kernel hardening, keep SELinux off, remove gvisor.**
In `talos/schematic.yaml`:

- delete `mitigations=off`, `security=none`, `apparmor=0`, `init_on_alloc=0`, `init_on_free=0`,
  `talos.auditd.disabled=1` and the now-redundant `-init_on_alloc` / `-init_on_free` negations;
- keep `intel_iommu=on`, `iommu=pt` (passthrough is a functional need, not a hardening knob),
  `net.ifnames=0` (the bond alias in `freyja.yaml` depends on predictable naming) and `-selinux`;
- remove `siderolabs/gvisor` from `systemExtensions`.

**Phase 2 — SELinux, later, on purpose.** Enabling SELinux on a Talos node with third-party
extensions and pods that need host access (Cilium, Longhorn's iSCSI) is a policy-writing job, not a
flag flip; `-selinux` stays until that work is scoped and this ADR is superseded by one that does it.
Saying that out loud is the point: the node keeps *one* known gap (no SELinux enforcing) instead of
six.

Applying it is a machine change, not an app change:

```sh
# 1. Edit talos/schematic.yaml, rebuild it on the Image Factory, note the new installer image ID.
# 2. Put that ID in talos/patches/freyja.yaml (installer.image), commit, PR, merge.
# 3. Take a fresh Longhorn backup and confirm the last one is Completed.
talosctl -n 10.50.10.162 upgrade --image factory.talos.dev/metal-installer/<new-id>:<talos-version>
talosctl -n 10.50.10.162 read /proc/cmdline          # no mitigations=off / security=none
talosctl -n 10.50.10.162 get extensions              # gvisor gone (name depends on talosctl version)
kubectl get node freyja && kubectl get pods -A | grep -vE 'Running|Completed'
kubectl -n longhorn-system get volumes.longhorn.io  # all attached and healthy before calling it done
```

Rollback is `talosctl upgrade --image <the old installer image>` — which is why the old ID stays in
the PR description and the reinstall document until the node has run a week.

Verification that matters: `grep -i mitigation /proc/cpuinfo` shows the mitigations enabled, the GPU
still enumerates (`talosctl -n … read /proc/driver/nvidia/version` or `dmesg | grep i915`), Longhorn
volumes reattach, Cilium and Envoy Gateway come back `Ready`, and every app's Gatus check is green.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Leave the profile as it is | The throughput it buys has never been measured here, while the exposure it accepts (no MAC, no audit, no mitigations, a public hostname) is real. Keeping a cost nobody can quantify is the worst of both. |
| Flip everything at once, SELinux included | One reboot, one chance to be wrong, and the failure mode is a node that does not accept pods — on a single-node cluster that is a full outage with no second node to fall back to. |
| Keep `gvisor` "in case something wants it later" | An extension costs image build time and update risk every time; adding it back is one line and a reinstall whenever there is a real workload for it. |
| Use `mitigations=auto` plus a tuned profile instead of removing the flag | The default *is* the safe setting; there is nothing to tune on a home node whose bottleneck was never Spectre. |

## Consequences

- Good: kernel-level mitigations, lockdown, AppArmor and the audit daemon come back with one change;
  the estate stops relying on "the LAN is safe" as its only control; a smaller image and one less
  Extension in the upgrade path; ADR-0001's cost paragraph shrinks to the one gap that is actually
  left.
- Bad / cost: **a measurable performance cost that has not been measured here** — mitigations and
  memory zeroing are not free, and `init_on_free` in particular costs memory throughput on a box that
  runs Prometheus, Meilisearch and Postgres. AppArmor in enforcing mode can break a workload that
  writes to an unexpected host path; that shows up as a single app failing, and the honest fallback is
  a targeted policy, not turning AppArmor back off. The audit daemon writes to the node's own disk, so
  it competes with images on the 256 GB NVMe. And the whole change is a **full-estate reboot** on a
  single-node cluster (ADR-0002).
- Reversible? Yes, with the same mechanism: `talosctl upgrade` back to the previous installer image.
  Ten minutes plus a reboot, if the old ID was kept.
- Blast radius: everything, for the duration of the reboot; and for months afterwards, any app that
  turns out to need privileges AppArmor refuses. That is why it is phase 1 of two and why the old
  image ID is part of the change, not folklore.
