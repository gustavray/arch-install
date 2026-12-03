#!/bin/bash

# ARCH INSTALL
#
# Originally https://github.com/CalvinKev/arch-install, forked by fr000gs,
# then by gustavray (https://github.com/gustavray/arch-install).
#
# Run as root from the Arch Linux live ISO (UEFI boot only).
#
# The script runs in two stages:
#   stage 1: partition, format, mount, pacstrap (live ISO)
#   stage 2: configure the new system (inside arch-chroot, started automatically)

set -euo pipefail

ENV_FILE=/install.env
PARALLEL_DOWNLOADS=15

# --- helpers -----------------------------------------------------------------

# confirm "question" [y|n]  -> returns 0 for yes. Second argument is the default.
confirm() {
    local default=${2:-n} hint reply
    [[ $default == y ]] && hint='[Y/n]' || hint='[y/N]'
    read -rp "$1 $hint " -n 1 reply || true
    echo
    [[ -z $reply ]] && reply=$default
    [[ $reply =~ ^[Yy]$ ]]
}

# ask_block_device VARNAME "prompt" -> keeps asking until a block device is given
ask_block_device() {
    local __var=$1 __prompt=$2 __answer
    while true; do
        read -rp "$__prompt" __answer
        if [[ -b $__answer ]]; then
            printf -v "$__var" '%s' "$__answer"
            return
        fi
        echo "'$__answer' is not a block device, try again."
    done
}

# NVIDIA: Arch only ships the open kernel modules, which support Turing
# (GTX 16xx / RTX 20xx) and newer. Older cards need an AUR legacy driver.
install_nvidia() {
    if ! confirm "Is the GPU GTX 16xx / RTX 20xx series or newer?" y; then
        echo "Older NVIDIA cards are not supported by the open modules."
        echo "After install, use an AUR legacy driver (e.g. nvidia-580xx-dkms) or nouveau."
        return
    fi
    pacman -S --noconfirm --needed nvidia-open-dkms nvidia-utils lib32-nvidia-utils \
        nvidia-settings vulkan-icd-loader lib32-vulkan-icd-loader
}

set_parallel_downloads() {
    sed -i "s/^#\?ParallelDownloads.*/ParallelDownloads = ${PARALLEL_DOWNLOADS}/" /etc/pacman.conf
}

# --- stage 1: live ISO -------------------------------------------------------

stage1() {
    clear
    echo "Welcome to Haruki's Arch installer."

    if [[ $EUID -ne 0 ]]; then
        echo "This script must be run as root." >&2
        exit 1
    fi
    if [[ ! -d /sys/firmware/efi ]]; then
        echo "This installer only supports UEFI. Boot the ISO in UEFI mode." >&2
        exit 1
    fi
    if ! ping -c 1 -W 3 archlinux.org >/dev/null 2>&1; then
        echo "No internet connection. Connect first (e.g. iwctl for Wi-Fi) and re-run." >&2
        exit 1
    fi

    set_parallel_downloads
    pacman --noconfirm -Sy archlinux-keyring
    timedatectl set-ntp true

    # Keyboard layout, timezone and locale are asked up front and passed to stage 2
    local keymap timezone locale
    read -rp "Keyboard layout [us] (e.g. us, br-abnt2, de, fr, uk): " keymap
    keymap=${keymap:-us}
    until loadkeys "$keymap"; do
        read -rp "Unknown layout, try again: " keymap
    done

    read -rp "Timezone [UTC] (format Continent/City, e.g. America/Sao_Paulo): " timezone
    timezone=${timezone:-UTC}
    until [[ -f /usr/share/zoneinfo/$timezone ]]; do
        read -rp "Unknown timezone, try again: " timezone
    done

    read -rp "Locale [en_US.UTF-8]: " locale
    locale=${locale:-en_US.UTF-8}
    until grep -q "^#\?${locale} UTF-8" /etc/locale.gen; do
        read -rp "Locale not found in /etc/locale.gen, try again: " locale
    done

    # Pick and partition the drive
    echo
    lsblk -dpno NAME,SIZE,MODEL
    local drive
    ask_block_device drive "Enter the whole disk to partition (e.g. /dev/sda or /dev/nvme0n1): "
    echo "In cfdisk: use a GPT label, one 600-1024MB partition of type 'EFI System',"
    echo "and one partition for the rest (root and /home)."
    read -rp "Press Enter to open cfdisk..." _
    cfdisk "$drive"

    local efipartition partition
    lsblk -pno NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT "$drive"
    ask_block_device efipartition "Full /dev path of the EFI partition: "
    ask_block_device partition "Full /dev path of the root (Linux filesystem) partition: "

    if [[ $efipartition == "$partition" ]]; then
        echo "The EFI and root partitions must be different." >&2
        exit 1
    fi

    echo
    echo "About to FORMAT (all data lost):"
    echo "  EFI  (FAT32): $efipartition"
    echo "  Root (btrfs): $partition"
    read -rp "Type YES to continue: " answer
    if [[ $answer != YES ]]; then
        echo "Aborted. Nothing was formatted."
        exit 1
    fi

    local use_subvols=0
    if confirm "Use btrfs subvolumes (@ and @home, handy for snapshots)?" y; then
        use_subvols=1
    fi

    mkfs.fat -F32 "$efipartition"
    mkfs.btrfs -f "$partition"

    if ((use_subvols)); then
        mount "$partition" /mnt
        btrfs subvolume create /mnt/@
        btrfs subvolume create /mnt/@home
        umount /mnt
        mount -o subvol=@,compress=zstd,noatime "$partition" /mnt
        mkdir -p /mnt/home
        mount -o subvol=@home,compress=zstd,noatime "$partition" /mnt/home
    else
        mount "$partition" /mnt
    fi
    # Mount EFI before genfstab so it ends up in /etc/fstab
    mkdir -p /mnt/boot/efi
    mount "$efipartition" /mnt/boot/efi

    pacstrap /mnt base base-devel linux-zen linux-zen-headers linux-firmware \
        btrfs-progs vim nano networkmanager
    genfstab -U /mnt >> /mnt/etc/fstab

    # Hand the answers over to stage 2
    {
        printf 'keymap=%q\n' "$keymap"
        printf 'timezone=%q\n' "$timezone"
        printf 'locale=%q\n' "$locale"
        printf 'use_subvols=%q\n' "$use_subvols"
    } > "/mnt${ENV_FILE}"

    # Run this same script inside the chroot as stage 2
    install -m 755 "$(readlink -f "$0")" /mnt/arch-install2.sh
    arch-chroot /mnt /arch-install2.sh --chroot

    rm -f /mnt/arch-install2.sh "/mnt${ENV_FILE}"
    umount -R /mnt
    echo "Installation complete! Type 'reboot' and remove the installation media."
}

# --- stage 2: inside the new system ------------------------------------------

stage2() {
    # shellcheck source=/dev/null
    source "$ENV_FILE"
    : "${keymap:?}" "${timezone:?}" "${locale:?}" "${use_subvols:?}"

    set_parallel_downloads
    # Enable [multilib] (uncomment the header and the Include line below it)
    sed -i '/^#\[multilib\]/{s/^#//;n;s/^#//}' /etc/pacman.conf
    if ! grep -q '^\[multilib\]' /etc/pacman.conf; then
        echo "Could not enable multilib in /etc/pacman.conf." >&2
        exit 1
    fi
    pacman --noconfirm -Syu

    # CPU microcode
    if grep -qm1 GenuineIntel /proc/cpuinfo; then
        pacman -S --noconfirm intel-ucode
    elif grep -qm1 AuthenticAMD /proc/cpuinfo; then
        pacman -S --noconfirm amd-ucode
    elif confirm "Could not detect the CPU. Intel CPU? (No installs the AMD microcode)"; then
        pacman -S --noconfirm intel-ucode
    else
        pacman -S --noconfirm amd-ucode
    fi

    # Timezone, clock (UTC), locale, keyboard
    ln -sf "/usr/share/zoneinfo/${timezone}" /etc/localtime
    hwclock --systohc
    sed -i "s/^#\(${locale} UTF-8\)/\1/" /etc/locale.gen
    locale-gen
    echo "LANG=${locale}" > /etc/locale.conf
    echo "KEYMAP=${keymap}" > /etc/vconsole.conf

    # Hostname
    local hostname
    read -rp "Hostname: " hostname
    until [[ $hostname =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]]; do
        read -rp "Invalid hostname (letters, digits, '-'), try again: " hostname
    done
    echo "$hostname" > /etc/hostname
    cat > /etc/hosts <<EOF
127.0.0.1	localhost
::1		localhost
127.0.1.1	${hostname}.localdomain	${hostname}
EOF

    # Users and sudo
    pacman -S --noconfirm sudo
    echo "Set the root password:"
    until passwd; do :; done

    local user
    read -rp "Username (lowercase letters, digits, '-' or '_'): " user
    until [[ $user =~ ^[a-z_][a-z0-9_-]*$ ]]; do
        read -rp "Invalid username, try again: " user
    done
    useradd -m -G wheel,audio,video,storage "$user"
    echo "Set the password for ${user}:"
    until passwd "$user"; do :; done

    echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel
    chmod 440 /etc/sudoers.d/10-wheel
    visudo -cf /etc/sudoers.d/10-wheel

    # GRUB (the EFI partition is already mounted on /boot/efi)
    pacman -S --noconfirm grub efibootmgr os-prober bluez bluez-utils
    if grep -q '^#\?GRUB_DISABLE_OS_PROBER' /etc/default/grub; then
        sed -i 's/^#\?GRUB_DISABLE_OS_PROBER.*/GRUB_DISABLE_OS_PROBER=false/' /etc/default/grub
    else
        echo 'GRUB_DISABLE_OS_PROBER=false' >> /etc/default/grub
    fi
    grub-install --target=x86_64-efi --bootloader-id=ArchLinux --efi-directory=/boot/efi
    grub-mkconfig -o /boot/grub/grub.cfg

    # Base userland
    pacman -S --noconfirm --needed git wget curl pciutils fastfetch xorg xorg-xinit \
        firefox pipewire pipewire-alsa pipewire-pulse pavucontrol dmenu vlc ttf-cascadia-code

    # Desktop environment (only one display manager can be enabled)
    local de
    echo
    echo "Desktop environment:  1) GNOME   2) KDE Plasma   3) None"
    read -rp "Choose [1-3]: " de
    case $de in
        1)
            pacman -S --noconfirm gnome-shell gdm network-manager-applet gnome-keyring \
                gnome-backgrounds gnome-control-center xdg-user-dirs nautilus gnome-weather \
                gnome-tweaks gnome-clocks zed kitty
            systemctl enable gdm.service
            ;;
        2)
            pacman -S --noconfirm plasma kde-applications sddm
            systemctl enable sddm.service
            ;;
        *) echo "Skipping desktop environment." ;;
    esac

    # Graphics drivers. Each vendor is detected independently so hybrid
    # laptops (Intel/AMD iGPU + NVIDIA) get every driver they need.
    local gpu virt has_nvidia=0 has_amd=0 has_intel=0
    gpu=$(lspci | grep -Ei 'vga|3d controller|display controller' || true)
    virt=$(systemd-detect-virt || true)
    grep -qi 'nvidia' <<< "$gpu" && has_nvidia=1
    grep -Eqi 'Advanced Micro Devices|\[AMD|Radeon' <<< "$gpu" && has_amd=1
    grep -qi 'Intel Corporation' <<< "$gpu" && has_intel=1
    echo "Detected graphics: ${gpu:-none} (virtualization: ${virt:-none})"

    if [[ -n $virt && $virt != none ]]; then
        # Virtual machine: Mesa plus the matching guest tools
        pacman -S --noconfirm --needed mesa lib32-mesa
        case $virt in
            kvm|qemu) pacman -S --noconfirm --needed qemu-guest-agent spice-vdagent
                      systemctl enable qemu-guest-agent.service ;;
            oracle)   pacman -S --noconfirm --needed virtualbox-guest-utils
                      systemctl enable vboxservice.service ;;
            vmware)   pacman -S --noconfirm --needed open-vm-tools
                      systemctl enable vmtoolsd.service vmware-vmblock-fuse.service ;;
        esac
    else
        if ((has_intel)); then
            # Integrated Intel graphics: Mesa, Vulkan and VA-API video acceleration
            pacman -S --noconfirm --needed mesa lib32-mesa vulkan-intel lib32-vulkan-intel \
                intel-media-driver libva-utils
        fi
        if ((has_amd)); then
            pacman -S --noconfirm --needed mesa lib32-mesa vulkan-radeon lib32-vulkan-radeon \
                libva-utils
        fi
        if ((has_nvidia)); then
            if confirm "NVIDIA GPU detected. Install NVIDIA drivers?" y; then
                install_nvidia
                # Hybrid laptop: nvidia-prime provides `prime-run` for offloading
                if ((has_intel || has_amd)); then
                    pacman -S --noconfirm --needed nvidia-prime
                fi
            fi
        fi
        if ((! has_intel && ! has_amd && ! has_nvidia)); then
            echo "No known GPU detected, installing generic Mesa."
            pacman -S --noconfirm --needed mesa lib32-mesa
        fi
    fi

    # Optional programs
    if confirm "Install Steam, Discord and fonts?"; then
        pacman -S --noconfirm lib32-pipewire discord steam ttf-liberation
    fi
    if confirm "Install extra tools (flatpak, calibre, lutris, zsh)?"; then
        pacman -S --noconfirm flatpak calibre lutris zsh
    fi
    if confirm "Install LibreOffice?"; then
        pacman -S --noconfirm libreoffice-fresh
    fi
    pacman -S --noconfirm xdg-user-dirs-gtk

    # Timeshift (Time Machine-style snapshots). Needs the @ / @home layout.
    if ((use_subvols)) && confirm "Install Timeshift for btrfs snapshots (plus grub-btrfs boot entries)?" y; then
        pacman -S --noconfirm timeshift cronie grub-btrfs inotify-tools
        systemctl enable cronie.service
        # Let grub-btrfs watch Timeshift's snapshot directory
        mkdir -p /etc/systemd/system/grub-btrfsd.service.d
        cat > /etc/systemd/system/grub-btrfsd.service.d/timeshift.conf <<'EOF2'
[Service]
ExecStart=
ExecStart=/usr/bin/grub-btrfsd --syslog --timeshift-auto
EOF2
        systemctl enable grub-btrfsd.service
        grub-mkconfig -o /boot/grub/grub.cfg
        echo "Timeshift installed: after first boot run 'sudo timeshift-gtk' and pick BTRFS."
    fi

    # Services
    systemctl enable NetworkManager.service
    systemctl enable bluetooth.service
}

# --- entry point -------------------------------------------------------------

if [[ ${1:-} == --chroot ]]; then
    stage2
else
    stage1
fi
