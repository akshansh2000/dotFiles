---
title: Storage
order: 23
icon: F02CA
paths:
  ui:
    - quickshell/control/sections/Storage.qml
  scripts:
    - path: quickshell/control/scripts/storage-info.py
      note: lsblk, findmnt, /proc/swaps, btrfs usage, sysfs -> JSON; no root
    - path: quickshell/control/scripts/storage-du.py
      note: du of ~ on a click, cached; tests in test_storage_info.py
  system:
    - path: /etc/fstab
      note: btrfs / with defaults, the swap partition, /boot/efi, /tmp as tmpfs
    - path: /boot/efi/
      note: the EFI partition, shared with Windows
    - /sys/fs/btrfs/
checks:
  - path: /boot/efi/EFI/void
  - pkg: btrfs-progs
  - pkg: ncdu
---
One 1 TB Samsung NVMe, shared with Windows: Void has a 168 GiB btrfs root and 32 GiB of swap. This section only reads.

## At a glance
- Disk: Samsung MZVLQ1T0HBLB, 953.9 GiB, PCIe 3.0 x4
- Root: btrfs on nvme0n1p5, the top level
- Swap: nvme0n1p6, 32 GiB (RAM: 15 GiB)
- /tmp: tmpfs, up to half the RAM

## Layout
- p1 is the EFI partition (`/boot/efi/`): Void's GRUB next to the Windows loader
- p2–p4, p7 are Windows (reserved, System, Data, recovery); p8 MYASUS is ASUS's recovery
- no Windows partition is in `/etc/fstab`
> [!NOTE]
> /tmp lives in RAM: emptied at every boot.

## btrfs
- `/etc/fstab` says `defaults`; ssd, discard=async and space_cache=v2 are the kernel's own picks
- mounted at the top level (subvolid=5): no subvolumes, /home included
- compression is off; zstd would only shrink what's written after it's turned on
> [!IMPORTANT]
> discard=async trims freed space in the background, so no fstrim job is needed.
> [!WARNING]
> Read-only snapshots of / work as it is; booting back into one (rollback) first needs a one-time move into @ and @home from a live USB.
```sh
sudo btrfs filesystem usage /
```

## Later
- snapshots and a Raspberry Pi backup target: with the Backups section
- SMART health and wear: needs smartmontools (not installed)
- mounting NTFS or USB drives from here: udisksctl
- hibernate (the Power suspend fix): the swap partition is big enough; the kernel line has no resume= yet
