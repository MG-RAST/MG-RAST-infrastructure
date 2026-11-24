# Plan (draft): newer Docker on the CoreOS hosts

Status: draft, nothing done. Written 2026-11-24.

## Problem

All fleet machines run Container Linux 1632.3.0 (EOL 2020), booted into RAM over PXE, with
Docker 17.09 delivered by torcx from the read-only OS image. Docker 17.09 cannot pull current
images (`missing signature key`) and its seccomp filter (libseccomp 2.3.1) blocks them.
A newer OS release is not an option: later Container Linux and Flatcar removed fleet and etcd2.

## Approach

Install Docker's static build (20.10 series, newest that supports kernel 4.14) on the persistent
disk and point `docker.service` at it. The static build bundles containerd and runc with their
own libseccomp.

- Binaries: `/media/ephemeral/docker-static/<version>/` (survives reboots).
- systemd drop-in for `docker.service` (and `containerd`), written by cloud-config so it is
  there after every PXE boot; a marker file selects old or new Docker per host.
- Replace `-g=/media/ephemeral/docker` with `--data-root`.

## Open questions to answer on the trial host

1. Does dockerd 20.10 start on kernel 4.14.19 with btrfs and SELinux as configured?
2. Does it migrate the 17.09 image/container store, and how long does that take?
   Decide: migrate in place, or start with an empty data root and reload images.
3. Do all fleet units' `docker` command lines still work (flags, `--env DOCKERVERSION`, skycore)?
4. Does `docker pull nginx:<current>` work, and does the image run with the default seccomp profile?
5. Rollback: can the host return to torcx Docker 17.09 (only safe with a separate data root)?

## Rollout

1. Trial on one host without databases and without a VIP (candidate chosen with the owner).
   Use a separate data root so rollback is a drop-in removal plus restart.
2. One week of normal operation.
3. Add the drop-in to `cloud-config-pxe.yaml.template`, regenerate, copy to matchbox.
4. Remaining hosts one at a time; Cassandra nodes with `nodetool drain` first, never two at once;
   bio-worker19 (MySQL) and the nginx hosts in an announced window.

## Risks

- Every container on a host restarts when Docker is swapped.
- Store migration is one-way if done in place.
- 20.10 is itself out of support; kernel 4.14 stays. This buys compatibility, not a current platform.
