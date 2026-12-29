# Talos

Talos is installed from a **factory image** built from `talos/schematic.yaml`; the machine config
patches in `talos/patches/freyja.yaml` are applied on top. Neither file is managed by Flux — they
describe the machine beneath Kubernetes, and changing them means a `talosctl apply-config` or a
reinstall, run by hand.

## Schematic

`talos/schematic.yaml` is fed to the Talos Image Factory; the resulting installer image ID is pinned
in the machine patch (`factory.talos.dev/metal-installer/640482eb…:v1.14.8`). If the schematic
changes, the ID changes, and both the patch and any reinstall must use the new image.

| System extension | Why |
| --- | --- |
| `siderolabs/i915` | Intel GPU firmware (quick sync / transcoding) |
| `siderolabs/intel-ucode` | CPU microcode updates |
| `siderolabs/gvisor` | sandboxed runtime available to the kubelet |
| `siderolabs/iscsi-tools` | Longhorn iSCSI target |
| `siderolabs/util-linux-tools` | `nsenter`, `mount` helpers Longhorn's tooling expects |
| `siderolabs/nvme-cli` | NVMe inspection |

Kernel arguments include IOMMU passthrough (`intel_iommu=on`, `iommu=pt`, `mitigations=off`,
`init_on_alloc=0`, `init_on_free=0`, `security=none`, `net.ifnames=0`,
`talos.auditd.disabled=1`). These trade hardening for performance on a home lab box — they are a
deliberate choice, not an oversight, and they mean this machine should never be exposed to the
internet.

## Machine patch

`talos/patches/freyja.yaml`, one document per concern:

| Document | Effect |
| --- | --- |
| `HostnameConfig` | hostname `freyja`, auto-detection off |
| `UnattendedInstallConfig` | installs to the Toshiba NVMe matched by disk model, `wipe: false` |
| `LinkAliasConfig` | names the `e1000e` link `bond0-m0` by MAC address |
| `BondConfig` | `bond0` in `active-backup` mode |
| `DHCPv4Config` | addressing from the LAN DHCP server (reserved lease for `10.50.10.162`) |
| `KubeNetworkConfig` | `cluster.local`, pods `10.69.0.0/16`, services `10.96.0.0/16` |
| `KubeFlannelCNIConfig` | deleted — Cilium is the only CNI |
| `KubeProxyConfig` | disabled — Cilium replaces kube-proxy |
| `UserVolumeConfig` | `longhorn` volume on the Kingston NVMe, `grow: true`, min 10 GiB |

The disk selectors use **model strings**, so replacing a disk with a different model requires
editing the patch before the machine will install or grow the volume correctly.

## Day-to-day

```sh
talosctl -n 10.50.10.162 version
talosctl -n 10.50.10.162 get members
talosctl -n 10.50.10.162 get disks
talosctl -n 10.50.10.162 dmesg | tail -50
talosctl -n 10.50.10.162 logs controller-runtime | tail -50
talosctl -n 10.50.10.162 get volumestatus longhorn    # the UserVolumeConfig output
```

`talosctl` needs a `talosconfig` plus the cluster's CA — kept with the admin credentials, never in
this repository.

## Upgrading Talos or Kubernetes

1. Confirm the Longhorn daily backup ran and the last set is `Completed`.
2. Read the Talos release notes for the target version, and check the Image Factory schematic still
   builds for it.
3. `talosctl upgrade` (or `upgrade-k8s` for Kubernetes) against `10.50.10.162`.
4. Watch the node come back: `talosctl health`, `kubectl get node freyja -w`, then
   `kubectl -n flux-system get kustomization` once the API answers.
5. Update the pinned installer image in `talos/patches/freyja.yaml` so a reinstall uses the same
   version.

Expect a full outage of everything: there is one control-plane node and it is also the worker.
Do this when nobody is mid-document in Paperless.

## Reinstalling the node

1. Boot the factory image for the current schematic (`talos/schematic.yaml` → Image Factory).
2. Apply `talos/patches/freyja.yaml` — it installs to the Toshiba disk without wiping it and
   provisions the Longhorn volume on the Kingston disk.
3. Recreate the Talos secrets/config from the admin credentials (this is the step that has no copy
   in Git).
4. Once the API answers, restore volumes with `talos/scripts/restore-longhorn.sh` — it also
   re-seeds the Longhorn disk UUID so existing replicas attach.
5. Flux rebuilds every workload from `main`.

## What breaks if the machine is replaced

| Change | Consequence |
| --- | --- |
| different disk model | install and `UserVolumeConfig` selectors stop matching |
| different NIC driver or MAC | the bond alias does not form, node comes up on DHCP with a new address |
| schematic changed | new installer image ID; the pinned one in the patch is stale |
| different CPU vendor | `intel-ucode` and `i915` extensions are pointless; kernel args mention Intel IOMMU |
