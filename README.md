# arch-install

An interactive Arch Linux installer script. Originally made by CalvinKev, forked by fr000gs, then forked by me to add back options such as multilib, AMD/Intel microcode detection and a few optional programs. Credits to the people above.

**What it does:** UEFI install with GRUB, `linux-zen`, btrfs (optionally with `@` and `@home` subvolumes), NetworkManager, PipeWire and multilib enabled. You choose GNOME, KDE Plasma or no desktop. Optional extras: Timeshift snapshots (Time Machine-style, needs the btrfs subvolumes), NVIDIA (open kernel modules)/AMD/Intel GPU drivers (detected automatically), Steam, Discord, Flatpak, Calibre, Lutris, zsh and LibreOffice.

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

4. Answer the first prompts: keyboard layout (e.g. `us`, `br-abnt2`, `de`), timezone (e.g. `America/Sao_Paulo`) and locale. Layouts: https://wiki.archlinux.org/title/Linux_console/Keyboard_configuration#Listing_keymaps
5. Enter the whole disk to install on, e.g. `/dev/sda` or `/dev/nvme0n1`.
6. In cfdisk, choose the **GPT** label, then create:
   - one **EFI System** partition of 600-1024 MB at the top
   - one **Linux filesystem** partition for the rest (root and `/home`), at least 20 GB
   
   Select **Write**, type `yes`, then **Quit**.
7. Enter the EFI and root partitions as full paths, e.g. `/dev/sda1` and `/dev/sda2`, or `/dev/nvme0n1p1` and `/dev/nvme0n1p2`.
8. Review the summary and type `YES` to format. Choose whether to use btrfs subvolumes.
9. Installation starts. You'll be asked for a hostname, root password, username (lowercase) and user password. Passwords are not echoed while you type.
10. Pick a desktop environment and answer the optional-program prompts.
11. When you see "Installation complete!", run `reboot` and remove the USB drive.

## Notes

- The hardware clock is set to UTC. If you dual-boot Windows, tell Windows to use UTC too or fix the clock afterwards.
- CPU microcode (Intel/AMD) is detected automatically.
- **Graphics** are detected per vendor, so each setup gets what it needs:
  - Intel CPU with only integrated graphics: Mesa, Vulkan, 32-bit libraries (for Steam) and VA-API video acceleration. No prompt, nothing NVIDIA-related is installed.
  - AMD: Mesa and Vulkan (RADV).
  - NVIDIA: you're asked first; hybrid laptops also get `nvidia-prime` (use `prime-run <program>` to run something on the NVIDIA GPU).
  - Virtual machines: Mesa plus the guest tools for QEMU/KVM, VirtualBox or VMware.
- **Snapshots:** with subvolumes enabled the layout is `@` and `@home`, which is what Timeshift's BTRFS mode expects. After the first boot run `sudo timeshift-gtk`, choose BTRFS and set a schedule. `grub-btrfs` adds snapshots to the GRUB menu so you can boot into one.
- **NVIDIA:** the open kernel modules (`nvidia-open-dkms`) are used for GTX 16xx / RTX 20xx and newer. Arch no longer ships the proprietary modules, so older cards (GTX 10xx and earlier) are skipped: use an AUR legacy driver (e.g. `nvidia-580xx-dkms`) or nouveau.
- `shellcheck` runs on every push (see `.github/workflows`).

## License

GPL-3.0, see [LICENSE](LICENSE).
