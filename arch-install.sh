#!/bin/bash

# ARCH INSTALL
#
# Originally https://github.com/CalvinKev/arch-install, forked by fr000gs,
# then by gustavray (https://github.com/gustavray/arch-install).
#
# Run as root from the Arch Linux live ISO (UEFI boot only):
#   ./arch-install.sh                      interactive
#   ./arch-install.sh --config FILE        pre-answer questions (see install.conf.example)
#
# Two stages:
#   stage 1: ask questions, partition, format, mount, pacstrap (live ISO)
#   stage 2: configure the new system (inside arch-chroot, started automatically)

set -Eeuo pipefail
trap 'echo "ERROR: command failed at line $LINENO: $BASH_COMMAND" >&2
      echo "The system may be partly installed under /mnt (arch-chroot /mnt to inspect)." >&2
      echo "Fix the problem and re-run the script. The log is in /root/arch-install.log." >&2' ERR

ENV_FILE=/install.env
CONF_COPY=/install.conf
LOG_FILE=/root/arch-install.log
PARALLEL_DOWNLOADS=15
CONFIG_FILE=

# --- answers -----------------------------------------------------------------
# Every question below can be pre-answered in a --config file (plain shell
# assignments, see install.conf.example). Anything left empty is asked.
# Yes/no answers accept 1/0, y/n, yes/no, true/false.

keymap='' timezone='' locale='' hostname='' username=''
drive='' efi_partition='' root_partition='' format_efi='' confirm_format=''
subvols='' kernel='' fallback_kernel='' rtc_local='' desktop=''
zram='' firewall='' timeshift='' steam='' extras='' office='' proton_pass='' zsh_default='' aur_helper=''
nvidia='' nvidia_turing='' root_password_hash='' user_password_hash=''
hibernate='' swap_size='' laptop='' common_apps='' creative_apps='' printing=''
# Detected in stage 1 (not meant to be set by hand)
root_uuid='' virt='' has_nvidia=0 has_amd=0 has_intel=0

# Everything stage 2 needs to know
ANSWERS=(keymap timezone locale hostname username rtc_local subvols desktop
    zram firewall timeshift steam extras office proton_pass zsh_default aur_helper
    nvidia nvidia_turing virt has_nvidia has_amd has_intel
    hibernate swap_size laptop common_apps creative_apps printing root_uuid)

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

# yesno VAR "question" [y|n]  -> uses VAR if pre-answered, otherwise asks.
yesno() {
    local var=$1 preset
    preset=$(tr '[:upper:]' '[:lower:]' <<< "${!var:-}")
    case $preset in
        1|y|yes|true) return 0 ;;
        0|n|no|false) return 1 ;;
    esac
    confirm "$2" "${3:-n}"
}

# flag VAR "question" [y|n]  -> like yesno, but stores 1/0 in VAR.
flag() {
    if yesno "$@"; then printf -v "$1" 1; else printf -v "$1" 0; fi
}

# ask VAR "prompt" "default" validator -> uses VAR if valid, otherwise asks.
ask() {
    local var=$1 prompt=$2 default=$3 validator=$4 value=${!1:-}
    while true; do
        if [[ -z $value ]]; then
            read -rp "$prompt" value
            value=${value:-$default}
        fi
        if "$validator" "$value"; then
            printf -v "$var" '%s' "$value"
            return
        fi
        echo "Invalid value: '$value'" >&2
        value=
    done
}

valid_keymap()   { loadkeys "$1" >/dev/null 2>&1; }
valid_timezone() { [[ -f /usr/share/zoneinfo/$1 ]]; }
valid_locale()   { grep -q "^#\?$1 UTF-8" /etc/locale.gen; }
valid_hostname() { [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9-]*$ ]]; }
valid_username() { [[ $1 =~ ^[a-z_][a-z0-9_-]*$ ]]; }
valid_kernel()   { [[ $1 =~ ^(zen|linux|lts)$ ]]; }
valid_desktop()  { [[ $1 =~ ^(gnome|kde|none)$ ]]; }
valid_office()   { [[ $1 =~ ^(onlyoffice|libreoffice|none)$ ]]; }
valid_block()    { [[ -b $1 ]]; }
valid_size()     { [[ $1 =~ ^[1-9][0-9]*[GM]$ ]]; }

kernel_pkg() {
    case $1 in
        zen) echo linux-zen ;;
        lts) echo linux-lts ;;
        *)   echo linux ;;
    esac
}

set_parallel_downloads() {
    sed -i "s/^#\?ParallelDownloads.*/ParallelDownloads = ${PARALLEL_DOWNLOADS}/" /etc/pacman.conf
}

# NVIDIA: Arch only ships the open kernel modules, which support Turing
# (GTX 16xx / RTX 20xx) and newer. Older cards need an AUR legacy driver.
install_nvidia() {
    if ((! nvidia_turing)); then
        echo "Older NVIDIA cards are not supported by the open modules."
        echo "After install, use an AUR legacy driver (e.g. nvidia-580xx-dkms) or nouveau."
        return
    fi
    pacman -S --noconfirm --needed nvidia-open-dkms nvidia-utils lib32-nvidia-utils \
        nvidia-settings vulkan-icd-loader lib32-vulkan-icd-loader
    # Hybrid laptop: nvidia-prime provides `prime-run` for offloading
    if ((has_intel || has_amd)); then
        pacman -S --noconfirm --needed nvidia-prime
    fi
}

# Build yay as the new user, then install the AUR packages in $aur_pkgs.
# Needs temporary passwordless sudo, removed again afterwards. PKGBUILDs from
# the AUR are NOT reviewed by this script.
install_aur() {
    local sudoers=/etc/sudoers.d/99-aur-install
    echo "${username} ALL=(ALL) NOPASSWD: ALL" > "$sudoers"
    chmod 440 "$sudoers"
    # shellcheck disable=SC2016 # $() must expand in the user's shell, not here
    if runuser -l "$username" -c '
        set -e
        cd "$(mktemp -d)"
        git clone --depth 1 https://aur.archlinux.org/yay-bin.git
        cd yay-bin
        makepkg -si --noconfirm
    '; then
        if ((${#aur_pkgs[@]})); then
            runuser -l "$username" -c "yay -S --noconfirm --needed ${aur_pkgs[*]}" \
                || echo "WARNING: AUR install failed. After first boot run: yay -S ${aur_pkgs[*]}"
        fi
    else
        echo "WARNING: could not install yay. After first boot install it, then: yay -S ${aur_pkgs[*]:-}"
    fi
    rm -f "$sudoers"
}

# --- stage 1: live ISO -------------------------------------------------------

# Ask everything up front so the rest of the install can run unattended.
gather_answers() {
    ask keymap "Keyboard layout [us] (e.g. us, br-abnt2, de, fr, uk): " us valid_keymap
    ask timezone "Timezone [UTC] (format Continent/City, e.g. America/Sao_Paulo): " UTC valid_timezone
    ask locale "Locale [en_US.UTF-8]: " en_US.UTF-8 valid_locale
    ask hostname "Hostname: " "" valid_hostname
    ask username "Username (lowercase letters, digits, '-' or '_'): " "" valid_username

    ask kernel "Kernel: zen, linux (standard) or lts [zen]: " zen valid_kernel
    flag fallback_kernel "Also install a fallback kernel (to boot if an update breaks the main one)?" y
    flag subvols "Use btrfs subvolumes (@ and @home, needed for snapshots)?" y
    flag rtc_local "Dual-booting with Windows? (keeps the hardware clock in local time)" n
    ask desktop "Desktop environment: gnome, kde or none [kde]: " kde valid_desktop

    flag zram "Set up compressed swap in RAM (zram)?" y
    flag firewall "Install and enable a firewall (firewalld)?" y
    flag hibernate "Enable hibernation? (needs a swap file on disk, normally as big as your RAM)" n
    if ((hibernate)); then
        local ram_gb
        ram_gb=$(awk '/MemTotal/ {printf "%d", ($2 + 1048575) / 1048576}' /proc/meminfo)
        ask swap_size "Swap file size [${ram_gb}G] (e.g. 16G): " "${ram_gb}G" valid_size
    else
        swap_size=''
    fi
    if ((subvols)); then
        flag timeshift "Install Timeshift snapshots (plus grub-btrfs boot entries)?" y
    else
        timeshift=0
    fi
    flag steam "Install Steam, Discord and fonts?" n
    flag extras "Install extra tools (flatpak, calibre, lutris)?" n
    ask office "Office suite: onlyoffice, libreoffice or none [onlyoffice]: " onlyoffice valid_office
    flag proton_pass "Install Proton Pass (password manager)?" y
    flag common_apps "Install common apps (Thunderbird, qBittorrent)?" y
    flag creative_apps "Install OBS Studio and Krita?" y
    flag printing "Set up printing and scanning (CUPS, SANE)?" y
    flag zsh_default "Install zsh and make it the default shell?" n
    # ONLYOFFICE and Proton Pass only exist in the AUR, so they need the helper
    if [[ $office == onlyoffice ]] || ((proton_pass)); then
        aur_helper=1
        echo "ONLYOFFICE / Proton Pass come from the AUR: the yay AUR helper will be installed."
    else
        flag aur_helper "Install the yay AUR helper?" n
    fi

    # Laptop? (battery present) -> power management daemon
    if [[ -z $laptop ]]; then
        if compgen -G '/sys/class/power_supply/BAT*' >/dev/null; then laptop=1; else laptop=0; fi
    fi

    # Graphics hardware (live ISO ships lspci)
    local gpu
    gpu=$(lspci | grep -Ei 'vga|3d controller|display controller' || true)
    virt=$(systemd-detect-virt || true)
    [[ $virt == none ]] && virt=
    grep -qi 'nvidia' <<< "$gpu" && has_nvidia=1
    grep -Eqi 'Advanced Micro Devices|\[AMD|Radeon' <<< "$gpu" && has_amd=1
    grep -qi 'Intel Corporation' <<< "$gpu" && has_intel=1
    echo "Detected graphics: ${gpu:-none} (virtualization: ${virt:-none})"
    if [[ -z $virt ]] && ((has_nvidia)); then
        flag nvidia "NVIDIA GPU detected. Install NVIDIA drivers?" y
        if ((nvidia)); then
            flag nvidia_turing "Is it a GTX 16xx / RTX 20xx series or newer?" y
        else
            nvidia_turing=0
        fi
    else
        nvidia=0
        nvidia_turing=0
    fi
}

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
    # Rank mirrors by speed (pacstrap copies this list to the new system)
    reflector --latest 20 --protocol https --sort rate --save /etc/pacman.d/mirrorlist \
        || echo "WARNING: reflector failed, keeping the default mirror list."

    gather_answers

    # Pick and partition the drive (skipped when both partitions are pre-answered)
    if [[ -z $efi_partition || -z $root_partition ]]; then
        echo
        lsblk -dpno NAME,SIZE,MODEL
        ask drive "Enter the whole disk to partition (e.g. /dev/sda or /dev/nvme0n1): " "" valid_block
        echo "In cfdisk: use a GPT label, one 600-1024MB partition of type 'EFI System',"
        echo "and one partition for the rest (root and /home)."
        echo "Dual-boot: keep the existing EFI partition and only create the root partition."
        read -rp "Press Enter to open cfdisk..." _
        cfdisk "$drive"
        lsblk -pno NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT "$drive"
    fi
    ask efi_partition "Full /dev path of the EFI partition: " "" valid_block
    ask root_partition "Full /dev path of the root (Linux filesystem) partition: " "" valid_block
    if [[ $efi_partition == "$root_partition" ]]; then
        echo "The EFI and root partitions must be different." >&2
        exit 1
    fi

    flag format_efi "Format the EFI partition? (say NO to reuse an existing one, e.g. from Windows)" y
    if ((! format_efi)) && [[ $(blkid -s TYPE -o value "$efi_partition") != vfat ]]; then
        echo "$efi_partition is not a FAT32 EFI partition, so it can't be reused." >&2
        exit 1
    fi

    echo
    echo "About to FORMAT (all data on these partitions is lost):"
    if ((format_efi)); then
        echo "  EFI  (FAT32): $efi_partition"
    else
        echo "  EFI  (kept):  $efi_partition"
    fi
    echo "  Root (btrfs): $root_partition"
    if [[ $confirm_format != YES ]]; then
        read -rp "Type YES to continue: " confirm_format
        if [[ $confirm_format != YES ]]; then
            echo "Aborted. Nothing was formatted."
            exit 1
        fi
    fi

    ((format_efi)) && mkfs.fat -F32 "$efi_partition"
    mkfs.btrfs -f "$root_partition"
    root_uuid=$(blkid -s UUID -o value "$root_partition")

    if ((subvols)); then
        mount "$root_partition" /mnt
        btrfs subvolume create /mnt/@
        btrfs subvolume create /mnt/@home
        # Separate subvolume for the swap file so snapshots never include it
        ((hibernate)) && btrfs subvolume create /mnt/@swap
        umount /mnt
        mount -o subvol=@,compress=zstd,noatime "$root_partition" /mnt
        mkdir -p /mnt/home
        mount -o subvol=@home,compress=zstd,noatime "$root_partition" /mnt/home
        if ((hibernate)); then
            mkdir -p /mnt/swap
            mount -o subvol=@swap,noatime "$root_partition" /mnt/swap
        fi
    else
        mount "$root_partition" /mnt
        ((hibernate)) && mkdir -p /mnt/swap
    fi
    # Mount EFI before genfstab so it ends up in /etc/fstab
    mkdir -p /mnt/boot/efi
    mount "$efi_partition" /mnt/boot/efi

    local kernels=("$(kernel_pkg "$kernel")")
    if ((fallback_kernel)); then
        if [[ $kernel == lts ]]; then kernels+=(linux); else kernels+=(linux-lts); fi
    fi
    local kernel_pkgs=()
    for k in "${kernels[@]}"; do kernel_pkgs+=("$k" "${k}-headers"); done

    pacstrap /mnt base base-devel linux-firmware "${kernel_pkgs[@]}" \
        btrfs-progs vim nano networkmanager
    genfstab -U /mnt >> /mnt/etc/fstab

    # Hand the answers over to stage 2
    local v
    for v in "${ANSWERS[@]}"; do
        printf '%s=%q\n' "$v" "${!v}"
    done > "/mnt${ENV_FILE}"
    local stage2_args=(--chroot)
    if [[ -n $CONFIG_FILE ]]; then
        install -m 600 "$CONFIG_FILE" "/mnt${CONF_COPY}"
        stage2_args+=(--config "$CONF_COPY")
    fi

    # Run this same script inside the chroot as stage 2
    install -m 755 "$(readlink -f "$0")" /mnt/arch-install2.sh
    arch-chroot /mnt /arch-install2.sh "${stage2_args[@]}"

    rm -f /mnt/arch-install2.sh "/mnt${ENV_FILE}" "/mnt${CONF_COPY}"
    cp "$LOG_FILE" /mnt/var/log/arch-install.log 2>/dev/null || true
    umount -R /mnt
    echo "Installation complete! Type 'reboot' and remove the installation media."
}

# --- stage 2: inside the new system ------------------------------------------

stage2() {
    # shellcheck source=/dev/null
    source "$ENV_FILE"

    set_parallel_downloads
    # Enable [multilib] (uncomment the header and the Include line below it)
    sed -i '/^#\[multilib\]/{s/^#//;n;s/^#//}' /etc/pacman.conf
    if ! grep -q '^\[multilib\]' /etc/pacman.conf; then
        echo "Could not enable multilib in /etc/pacman.conf." >&2
        exit 1
    fi
    pacman --noconfirm -Syu sudo

    # Users first, so the passwords are the only thing asked in this stage
    useradd -m -G wheel,audio,video,storage "$username"
    set_password root "${root_password_hash:-}"
    set_password "$username" "${user_password_hash:-}"
    echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel
    chmod 440 /etc/sudoers.d/10-wheel
    visudo -cf /etc/sudoers.d/10-wheel

    # CPU microcode
    if grep -qm1 GenuineIntel /proc/cpuinfo; then
        pacman -S --noconfirm intel-ucode
    elif grep -qm1 AuthenticAMD /proc/cpuinfo; then
        pacman -S --noconfirm amd-ucode
    fi

    # Timezone, clock, locale, keyboard, hostname
    ln -sf "/usr/share/zoneinfo/${timezone}" /etc/localtime
    if ((rtc_local)); then
        hwclock --systohc --localtime
    else
        hwclock --systohc
    fi
    sed -i "s/^#\(${locale} UTF-8\)/\1/" /etc/locale.gen
    locale-gen
    echo "LANG=${locale}" > /etc/locale.conf
    echo "KEYMAP=${keymap}" > /etc/vconsole.conf
    echo "$hostname" > /etc/hostname
    cat > /etc/hosts <<EOF
127.0.0.1	localhost
::1		localhost
127.0.1.1	${hostname}.localdomain	${hostname}
EOF

    # Hibernation: swap file on btrfs + resume hook + kernel parameters
    local resume_offset=''
    if ((hibernate)); then
        btrfs filesystem mkswapfile --size "$swap_size" /swap/swapfile
        # Lower priority than zram, so the disk is only used for hibernation/overflow
        echo '/swap/swapfile none swap defaults,pri=1 0 0' >> /etc/fstab
        resume_offset=$(btrfs inspect-internal map-swapfile -r /swap/swapfile)
        sed -i '/^HOOKS=/{/\bresume\b/!s/\budev\b/udev resume/}' /etc/mkinitcpio.conf
        if ! grep -q '^HOOKS=.*\bresume\b' /etc/mkinitcpio.conf; then
            echo "Could not add the resume hook to /etc/mkinitcpio.conf." >&2
            exit 1
        fi
        mkinitcpio -P
    fi

    # GRUB (the EFI partition is already mounted on /boot/efi)
    pacman -S --noconfirm grub efibootmgr os-prober bluez bluez-utils
    if grep -q '^#\?GRUB_DISABLE_OS_PROBER' /etc/default/grub; then
        sed -i 's/^#\?GRUB_DISABLE_OS_PROBER.*/GRUB_DISABLE_OS_PROBER=false/' /etc/default/grub
    else
        echo 'GRUB_DISABLE_OS_PROBER=false' >> /etc/default/grub
    fi
    if ((hibernate)); then
        sed -i "s|^\(GRUB_CMDLINE_LINUX_DEFAULT=\"[^\"]*\)\"|\1 resume=UUID=${root_uuid} resume_offset=${resume_offset}\"|" /etc/default/grub
        grep -q "resume_offset=${resume_offset}" /etc/default/grub \
            || { echo "Could not set the resume parameters in /etc/default/grub." >&2; exit 1; }
    fi
    grub-install --target=x86_64-efi --bootloader-id=ArchLinux --efi-directory=/boot/efi
    grub-mkconfig -o /boot/grub/grub.cfg

    # Base userland: tools every system ends up needing that the desktops don't pull in
    pacman -S --noconfirm --needed git wget curl pciutils fastfetch xorg xorg-xinit \
        firefox vlc dmenu pavucontrol \
        man-db man-pages bash-completion rsync zip unzip 7zip unrar htop lsof usbutils \
        ntfs-3g exfatprogs dosfstools smartmontools lm_sensors openssh \
        bind traceroute iw wpa_supplicant fwupd xdg-utils \
        pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber \
        alsa-utils alsa-firmware alsa-ucm-conf sof-firmware \
        ffmpeg gst-plugins-good gst-plugins-bad gst-plugins-ugly gst-libav \
        ttf-cascadia-code ttf-dejavu ttf-liberation noto-fonts noto-fonts-emoji noto-fonts-cjk \
        reflector pacman-contrib xdg-user-dirs-gtk

    # Desktop environment (only one display manager is enabled)
    case $desktop in
        gnome)
            pacman -S --noconfirm gnome-shell gdm network-manager-applet gnome-keyring \
                gnome-backgrounds gnome-control-center xdg-user-dirs nautilus gnome-weather \
                gnome-tweaks gnome-clocks zed kitty \
                gnome-session gnome-settings-daemon gnome-shell-extensions gnome-themes-extra \
                xdg-desktop-portal-gnome gnome-text-editor gnome-calculator gnome-calendar \
                gnome-system-monitor gnome-disk-utility gnome-font-viewer gnome-characters \
                baobab file-roller loupe papers showtime snapshot sushi \
                gvfs-mtp gvfs-smb ffmpegthumbnailer
            systemctl enable gdm.service
            ;;
        kde)
            # plasma-meta (not the bloated plasma/kde-applications groups) plus the
            # apps most people use. Bluetooth (bluedevil) comes with plasma-meta.
            pacman -S --noconfirm plasma-meta sddm sddm-kcm phonon-qt6-vlc \
                dolphin dolphin-plugins konsole kate ark okular gwenview kcalc \
                kdeconnect filelight partitionmanager kwalletmanager kdialog elisa \
                kio-admin kio-extras kdenetwork-filesharing \
                kdegraphics-thumbnailers ffmpegthumbs kimageformats
            systemctl enable sddm.service
            ;;
        *) echo "Skipping desktop environment." ;;
    esac

    # Graphics drivers. Each vendor is handled independently so hybrid
    # laptops (Intel/AMD iGPU + NVIDIA) get every driver they need.
    if [[ -n $virt ]]; then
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
        if ((nvidia)); then
            install_nvidia
        fi
        if ((! has_intel && ! has_amd && ! has_nvidia)); then
            echo "No known GPU detected, installing generic Mesa."
            pacman -S --noconfirm --needed mesa lib32-mesa
        fi
    fi

    # Optional programs
    if ((steam)); then
        pacman -S --noconfirm lib32-pipewire discord steam gamemode lib32-gamemode mangohud lib32-mangohud
    fi
    if ((extras)); then
        pacman -S --noconfirm flatpak calibre lutris
        flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo \
            || echo "WARNING: could not add the Flathub remote; run it manually after first boot."
    fi
    aur_pkgs=()
    case $office in
        libreoffice) pacman -S --noconfirm libreoffice-fresh ;;
        onlyoffice)  aur_pkgs+=(onlyoffice-bin) ;;
    esac
    if ((proton_pass)); then
        aur_pkgs+=(proton-pass-bin)
    fi
    if ((common_apps)); then
        pacman -S --noconfirm thunderbird qbittorrent
    fi
    if ((creative_apps)); then
        pacman -S --noconfirm obs-studio krita
    fi
    if ((printing)); then
        # CUPS + common drivers + network printer/scanner discovery (Avahi, driverless IPP/eSCL)
        pacman -S --noconfirm cups cups-filters cups-pdf ghostscript gutenprint hplip \
            avahi nss-mdns sane sane-airscan
        case $desktop in
            gnome) pacman -S --noconfirm simple-scan ;;
            kde)   pacman -S --noconfirm skanpage ;;
        esac
        # Resolve .local printer names through mDNS
        if ! grep -q mdns_minimal /etc/nsswitch.conf; then
            sed -i 's/\bresolve \[!UNAVAIL=return\]/mdns_minimal [NOTFOUND=return] resolve [!UNAVAIL=return]/' /etc/nsswitch.conf
        fi
        systemctl enable cups.socket avahi-daemon.service
    fi
    if ((laptop)); then
        pacman -S --noconfirm power-profiles-daemon
        systemctl enable power-profiles-daemon.service
    fi
    if ((zsh_default)); then
        pacman -S --noconfirm zsh
        usermod -s /usr/bin/zsh "$username"
        # A minimal .zshrc stops zsh from starting its first-run wizard
        cat > "/home/${username}/.zshrc" <<'EOF'
autoload -Uz compinit && compinit
HISTFILE=~/.zsh_history
HISTSIZE=10000
SAVEHIST=10000
setopt SHARE_HISTORY
EOF
        chown "${username}:${username}" "/home/${username}/.zshrc"
    fi

    # Compressed swap in RAM (no swap partition needed)
    if ((zram)); then
        pacman -S --noconfirm zram-generator
        cat > /etc/systemd/zram-generator.conf <<'EOF'
[zram0]
zram-size = min(ram / 2, 8192)
compression-algorithm = zstd
EOF
    fi

    if ((firewall)); then
        pacman -S --noconfirm firewalld
        systemctl enable firewalld.service
        # KDE Connect needs its ports open to pair with a phone
        if [[ $desktop == kde ]]; then
            firewall-offline-cmd --add-service=kdeconnect || echo "WARNING: could not open KDE Connect in the firewall."
        fi
        # Let network printers/scanners be discovered (mDNS)
        if ((printing)); then
            firewall-offline-cmd --add-service=mdns || echo "WARNING: could not open mDNS in the firewall."
        fi
    fi

    # Timeshift (Time Machine-style snapshots). Needs the @ / @home layout.
    if ((timeshift)); then
        pacman -S --noconfirm timeshift cronie grub-btrfs inotify-tools
        systemctl enable cronie.service
        # Let grub-btrfs watch Timeshift's snapshot directory
        mkdir -p /etc/systemd/system/grub-btrfsd.service.d
        cat > /etc/systemd/system/grub-btrfsd.service.d/timeshift.conf <<'EOF'
[Service]
ExecStart=
ExecStart=/usr/bin/grub-btrfsd --syslog --timeshift-auto
EOF
        systemctl enable grub-btrfsd.service
        grub-mkconfig -o /boot/grub/grub.cfg
        echo "Timeshift installed: after first boot run 'sudo timeshift-gtk' and pick BTRFS."
    fi

    # Services
    systemctl enable NetworkManager.service
    systemctl enable bluetooth.service
    systemctl enable fstrim.timer paccache.timer reflector.timer

    # Last, because it builds from the AUR and may fail on a flaky network
    if ((aur_helper)); then
        install_aur
    fi
}

# set_password USER [HASH] -> uses a pre-made crypt hash, otherwise asks via passwd
set_password() {
    if [[ -n ${2:-} ]]; then
        echo "$1:$2" | chpasswd -e
    else
        echo "Set the password for ${1}:"
        until passwd "$1"; do :; done
    fi
}

# --- entry point -------------------------------------------------------------

chroot_stage=0
while (($#)); do
    case $1 in
        --chroot) chroot_stage=1 ;;
        --config)
            CONFIG_FILE=${2:?--config needs a file}
            shift
            ;;
        -h|--help)
            sed -n '7,11p' "$0" | sed 's/^# \?//'
            exit 0
            ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
    shift
done

if [[ -n $CONFIG_FILE ]]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

if ((chroot_stage)); then
    stage2
else
    # Log the whole session (keeps the terminal intact for cfdisk)
    if [[ -z ${ARCH_INSTALL_LOGGED:-} ]] && command -v script >/dev/null; then
        export ARCH_INSTALL_LOGGED=1
        args=(bash "$(readlink -f "$0")")
        [[ -n $CONFIG_FILE ]] && args+=(--config "$(readlink -f "$CONFIG_FILE")")
        exec script -qefa "$LOG_FILE" -c "$(printf '%q ' "${args[@]}")"
    fi
    stage1
fi
