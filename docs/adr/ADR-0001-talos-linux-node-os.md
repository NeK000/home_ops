# ADR-0001 — Talos Linux as the operating system of the node

- Status: accepted; the hardening cost recorded below is what ADR-0020 proposes to give back
- Date: 2027-01-01 (recorded retrospectively; the cluster has run this since 2026-12-18)
- Deciders: Nikolay (decision), Ada (recording)
- Evidence: `talos/schematic.yaml`, `talos/patches/freyja.yaml`, `docs/talos.md`

## Context

`freyja` is one bare-metal x86_64 box — 8 cores, 32 GiB, a 256 GB Toshiba NVMe for the OS and images,
a 500 GB Kingston NVMe reserved for Longhorn, two `e1000e` NICs. It has to boot, run Kubernetes, and
survive being reinstalled from a document in Git if the disk dies. The workloads need three things from
the host that a stock distribution does not ship: iSCSI and mount tooling in the host namespace for
Longhorn, Intel GPU firmware for transcoding, and Intel microcode. Nothing on the node is hand-tuned
after install, and nobody wants a mutable OS that drifts between reinstalls.

## Decision

Run **Talos Linux**, installed from an Image Factory build of `talos/schematic.yaml`, configured
by the multi-document patch `talos/patches/freyja.yaml`. Both are applied by hand with `talosctl`; Flux
never touches them, because they describe the machine underneath Kubernetes.

How it is wired:

- **Schematic** (`talos/schematic.yaml`) adds six system extensions — `i915` (GPU firmware),
  `intel-ucode`, `gvisor`, `iscsi-tools` and `util-linux-tools` (Longhorn's iSCSI target and its
  `nsenter`/`mount` helpers), `nvme-cli` — and the kernel arguments. Changing it changes the installer
  image ID, which is pinned in the patch (`installer.image` in `talos/patches/freyja.yaml`), so a
  reinstall reproduces the running node byte for byte instead of an approximation.
- **Machine patch** (`talos/patches/freyja.yaml`), one document per concern: `HostnameConfig` (`freyja`,
  auto-detection off), `UnattendedInstallConfig` (installs to the Toshiba NVMe matched by disk *model*,
  `wipe: false`), `LinkAliasConfig` + `BondConfig` (`bond0`, `active-backup`, link named by MAC),
  `DHCPv4Config`, `KubeNetworkConfig` (pods `10.69.0.0/16`, services `10.96.0.0/16`), `KubeProxyConfig`
  disabled, `KubeFlannelCNIConfig` deleted, `UserVolumeConfig` (a `longhorn` volume on the Kingston NVMe,
  `grow: true`).
- **No SSH and no package manager.** The only way in is the Talos API (`talosctl`): `dmesg`, `logs`,
  `get disks`, `upgrade`, `apply-config`. A host-level change is a config edit and a reboot, which is the
  point — it cannot rot between reboots.
- **Upgrades** are manual: read the release notes, check the schematic still builds on the factory, bump
  the pinned installer image, `talosctl upgrade`, watch the node return. Renovate tracks the installer tag
  with a regex manager so the pin does not silently age.

## Alternatives considered

| Option | Why not |
| --- | --- |
| Ubuntu Server + kubeadm | A mutable OS with a package manager, unattended-upgrades and a kubelet version nobody pins. Every reinstall is a rediscovery; kernel args and modules would live in a shell history. |
| Proxmox VE with one big VM | Adds a hypervisor and a second patch surface for no availability gain — one host is still one host — and gives up 2–4 GiB of the 32 available. |
| NixOS + k3s | Declarative and already familiar, but k3s is not upstream Kubernetes, and the CNI/storage/LB story would be bolted on and maintained here. |
| Debian + Docker Compose (the Fenrir shape) | No self-healing, no desired-state reconciliation, no declarative node config. Rejected for the estate in ADR-0014. |
| Talos with the default image | Loses iSCSI (Longhorn cannot work) and the GPU firmware; the extensions are not optional on this hardware. |

## Consequences

- Good: the whole node is reproducible from two committed files; no drift, no SSH, no snowflake packages;
  the same mechanism upgrades Kubernetes (containerd and kubelet move with the OS image).
- Bad / cost: the kernel arguments trade hardening for throughput — `mitigations=off`, `security=none`,
  `apparmor=0`, `-selinux`, `talos.auditd.disabled=1`, `init_on_alloc=0`, `init_on_free=0`. The node runs
  with no MAC, no kernel lockdown and no audit trail; that is defensible only because nothing is reachable
  from outside the LAN (ADR-0006). `gvisor` is installed but no pod uses a `gvisor` RuntimeClass — today it
  is dead weight in every image build. Disk selectors match *model strings*, so swapping either NVMe for a
  different model breaks install and volume growth until the patch is edited. Talos and Kubernetes upgrades
  are a full-cluster outage (ADR-0002).
- Reversible? Only by reinstalling the machine onto another OS — hours, and it loses the declarative node
  config. Not a decision to revisit casually.
- Blast radius: everything. A bad `apply-config` or upgrade takes the whole estate down at once and there is
  no second node to fail over to; recovery is the documented reinstall in `docs/talos.md`.
