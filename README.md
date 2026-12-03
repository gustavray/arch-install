# arch-install

An interactive Arch Linux installer script. Originally made by CalvinKev, forked by fr000gs, then forked by me to add back options such as multilib, AMD/Intel microcode detection and a few optional programs. Credits to the people above.

**What it does:** UEFI install with GRUB, btrfs (optionally with `@`/`@home` subvolumes), NetworkManager, PipeWire, compressed swap (zram) and multilib enabled. Pick GNOME, KDE Plasma (lean: `plasma-meta` plus a curated app set, not the whole `kde-applications` group) or no desktop, and your kernel (`linux-zen`, `linux` or `linux-lts`, with an optional fallback kernel). Always installed: man pages, archive/NTFS/exFAT tools, audio firmware (incl. Intel SOF), media codecs, fonts, `fwupd`, `openssh` and other system basics; on laptops `power-profiles-daemon`; for GNOME a full set of core apps (text editor, calculator, disk utility, image/PDF/video viewers, archive manager...). Optional extras (most default to yes): ONLYOFFICE (or LibreOffice), Proton Pass, Thunderbird, qBittorrent, OBS Studio, Krita, printing and scanning, Timeshift snapshots (Time Machine-style), firewall, NVIDIA (open modules)/AMD/Intel graphics (detected automatically), Steam, Discord, Flatpak, Calibre, Lutris, zsh and the `yay` AUR helper.

> **Warning:** this script formats the partitions you pick. Back up your data first, and try it in a virtual machine before using it on real hardware. It only supports UEFI.

## Requirements

- A PC (or VM) that can boot Arch Linux in UEFI mode
- An internet connection
- The Arch Linux ISO: https://archlinux.org/download/
- A USB flash drive, unless you're installing in a virtual machine

## Installation

1. Write the Arch Linux ISO to a USB drive (Rufus, Ventoy, `dd`, etc.) and boot it in UEFI mode.
2. Connect to the internet (wired works automatically; for Wi-Fi use `iwctl`).
3. Download and run the script (you're already root on the live ISO):

   ```
   curl -sL https://raw.githubusercontent.com/gustavray/arch-install/main/arch-install.sh -o install.sh
   chmod +x install.sh
   ./install.sh
   ```

4. Answer the questions up front: keyboard layout (e.g. `us`, `br-abnt2`, `de`), timezone (e.g. `America/Sao_Paulo`), locale, hostname, username, kernel, desktop and which optional programs you want. Layouts: https://wiki.archlinux.org/title/Linux_console/Keyboard_configuration#Listing_keymaps
5. Enter the whole disk to install on, e.g. `/dev/sda` or `/dev/nvme0n1`.
6. In cfdisk, choose the **GPT** label, then create:
   - one **EFI System** partition of 600-1024 MB at the top
   - one **Linux filesystem** partition for the rest (root and `/home`), at least 20 GB

   Select **Write**, type `yes`, then **Quit**. *Dual-booting?* Keep the existing EFI partition and only create the root partition.
7. Enter the EFI and root partitions as full paths, e.g. `/dev/sda1` and `/dev/sda2`, or `/dev/nvme0n1p1` and `/dev/nvme0n1p2`. Say **no** to "Format the EFI partition?" if you're reusing Windows' one.
8. Review the summary and type `YES` to format.
9. Installation starts. When the base system is ready you'll be asked for the root and user passwords (they aren't echoed). After that you can walk away.
10. When you see "Installation complete!", run `reboot` and remove the USB drive.

## Unattended installs

All questions can be pre-answered in a config file, so reinstalls and VM tests need no typing:

```
cp install.conf.example install.conf   # edit it
./install.sh --config install.conf
```

Anything missing from the file is simply asked. If you set both `efi_partition` and `root_partition`, cfdisk is skipped (partition the disk beforehand). Passwords can be given as crypt hashes (`openssl passwd -6`), never as plain text. Download `install.conf.example` from the repository next to the script.

## Notes

- The hardware clock is UTC. When dual-booting, answer yes to the Windows question and the clock is kept in local time instead.
- **Swap:** zram (compressed RAM swap) is used instead of a swap partition.
- **Hibernation (optional, off by default):** creates a swap file in its own `@swap` btrfs subvolume (so Timeshift snapshots never include it), sized to your RAM unless you pick another size, adds the `resume` hook and the `resume=`/`resume_offset=` kernel parameters. zram keeps priority for everyday swapping. Test `systemctl hibernate` before relying on it: it depends on your hardware (NVIDIA, Secure Boot and some laptops can be problematic). GNOME hides the hibernate button by default; use the command or an extension.
- **AUR packages:** ONLYOFFICE (`onlyoffice-bin`) and Proton Pass (`proton-pass-bin`) aren't in the official repos, so choosing either installs the `yay` helper and builds them from the AUR at the end of the install. The AUR PKGBUILDs aren't reviewed by the script. `proton-pass-bin` was flagged out of date on the AUR when I checked, so it may lag behind Proton's latest release. If an AUR step fails, the install still finishes and prints the `yay` command to run later.
- **Printing and scanning:** CUPS with the common drivers (Gutenprint, HPLIP, PDF printer), Avahi for finding network printers, and SANE with driverless (eSCL) scanner support. Add printers from the desktop's settings (GNOME: Settings > Printers, KDE: System Settings > Printers) or at http://localhost:631.
- **Bluetooth:** `bluez` is installed and enabled for both desktops; KDE has `bluedevil` and GNOME has its Bluetooth panel. Audio over Bluetooth works through PipeWire.
- **Firewall:** `firewalld` with its default zones is enabled if you choose it.
- **Maintenance:** mirrors are re-ranked weekly (`reflector.timer`), the package cache is trimmed (`paccache.timer`) and SSDs are trimmed (`fstrim.timer`).
- **Logs and errors:** the whole install is logged to `/var/log/arch-install.log` on the new system. If a step fails, the script prints the failing line and stops.
- CPU microcode (Intel/AMD) is detected automatically.
- **Graphics** are detected per vendor, so each setup gets what it needs:
  - Intel CPU with only integrated graphics: Mesa, Vulkan, 32-bit libraries (for Steam) and VA-API video acceleration. No prompt, nothing NVIDIA-related is installed.
  - AMD: Mesa and Vulkan (RADV).
  - NVIDIA: you're asked first; hybrid laptops also get `nvidia-prime` (use `prime-run <program>` to run something on the NVIDIA GPU).
  - Virtual machines: Mesa plus the guest tools for QEMU/KVM, VirtualBox or VMware.
- **Snapshots:** with subvolumes enabled the layout is `@` and `@home`, which is what Timeshift's BTRFS mode expects. After the first boot run `sudo timeshift-gtk`, choose BTRFS and set a schedule. `grub-btrfs` adds snapshots to the GRUB menu so you can boot into one.
- **NVIDIA:** the open kernel modules (`nvidia-open-dkms`) are used for GTX 16xx / RTX 20xx and newer. Arch no longer ships the proprietary modules, so older cards (GTX 10xx and earlier) are skipped: use an AUR legacy driver (e.g. `nvidia-580xx-dkms`) or nouveau.
- CI runs `shellcheck` on every push, and checks every package name against the Arch repos on every push and once a week, so a package that Arch removes gets noticed.
- To avoid running whatever happens to be on `main`, you can pin a commit in the download URL (replace `main` with a commit hash).

## License

GPL-3.0, see [LICENSE](LICENSE).
