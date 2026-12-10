#!/bin/bash
#
# sysmaintenance.sh - System maintenance script for CachyOS / Arch Linux
#
# Author: stormy
# Created: 2025-06-01
#
# Description:
# Automates CachyOS / Arch Linux system maintenance: optional mirrorlist rating,
# official & AUR package upgrades, orphan cleanup, pacman (paccache) & yay cache
# pruning, journal vacuuming, post-update health checks (.pacnew / failed units),
# and optional dotfiles restore.
# (Btrfs snapshots are handled automatically by Snapper / snap-pac on CachyOS.)
#
# Note:
# Run this script WITHOUT sudo. It manages sudo internally when necessary.
#
# Website: stormyark.de

set -euo pipefail

# Colors
readonly C_RED='\033[1;31m'
readonly C_GREEN='\033[1;32m'
readonly C_YELLOW='\033[1;33m'
readonly C_BLUE='\033[1;34m'
readonly C_CYAN='\033[1;36m'
readonly C_RESET='\033[0m'

# Check Root
if [[ $UID -eq 0 ]]; then
    echo -e "${C_RED}Please run this script WITHOUT sudo:${C_RESET}"
    echo "$0 $*"
    exit 1
fi

# Get current date/timestamp
CURRENT_DATE=$(date +"%Y-%m-%d")
CURRENT_TS=$(date +"%Y-%m-%d_%H-%M-%S")

# Defaults / options
AUTO_YES=0
INTERACTIVE_PKGS=0
NO_REBOOT=0
UPDATE_MIRRORS_FLAG=0
KEEP_PACCACHE=2
KEEP_LOGS=15
UPDATE_DOTFILES=0
FULL_DOTFILES_REPAIR=0
SKIP_AUR=0

show_help() {
    local exit_code="${1:-0}"
    cat <<EOF
Usage: $0 [options]
Options:
  -f, --full            Full run: enable --yes and --update-mirrors
  -y, --yes             Fully unattended mode (also skip end prompts)
  -i, --interactive     Ask before pacman/yay/orphan actions (default: non-interactive)
  -m, --update-mirrors  Update mirrorlists (cachyos-rate-mirrors or reflector)
  --no-reboot           Don't reboot or prompt to reboot at the end
  --no-aur              Skip AUR updates and AUR cache cleanup
  -k N, --keep-cache N  Keep last N installed pacman package versions (default: 2)
  -d, --update-dots     Restore/update custom dotfiles from GitHub
  --repair-dots         Full repair: update ii-p3drovfx upstream + restore custom dotfiles
  -h, --help            Show this help
EOF
    exit "$exit_code"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -f|--full) AUTO_YES=1; UPDATE_MIRRORS_FLAG=1; shift ;;
        -y|--yes) AUTO_YES=1; shift ;;
        -i|--interactive) INTERACTIVE_PKGS=1; shift ;;
        -m|--update-mirrors) UPDATE_MIRRORS_FLAG=1; shift ;;
        --no-reboot) NO_REBOOT=1; shift ;;
        --no-aur) SKIP_AUR=1; shift ;;
        -k|--keep-cache)
            if [[ $# -lt 2 || ! "$2" =~ ^[0-9]+$ ]]; then
                echo -e "${C_RED}Error: $1 requires a non-negative integer.${C_RESET}" >&2
                show_help 1
            fi
            KEEP_PACCACHE="$2"
            shift 2
            ;;
        -d|--update-dots) UPDATE_DOTFILES=1; shift ;;
        --repair-dots) UPDATE_DOTFILES=1; FULL_DOTFILES_REPAIR=1; shift ;;
        -h|--help) show_help 0 ;;
        --) shift; break ;;
        *)
            echo -e "${C_RED}Unknown option: $1${C_RESET}" >&2
            show_help 1
            ;;
    esac
done

# Setup logging (prune old logs to keep directory tidy)
log_dir="$HOME/.local/state/sysmaintenance_logs"
mkdir -p "$log_dir"
log_file="$log_dir/sysmaintenance_${CURRENT_DATE}.log"

# Keep only the latest KEEP_LOGS log files
mapfile -t old_logs < <(find "$log_dir" -maxdepth 1 -type f -name 'sysmaintenance_*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn | tail -n +"$((KEEP_LOGS + 1))" | cut -d' ' -f2-)
if [[ ${#old_logs[@]} -gt 0 ]]; then
    rm -f -- "${old_logs[@]}"
fi

exec > >(tee -a "$log_file") 2>&1

echo -e "${C_CYAN}--- System Maintenance Script ---${C_RESET}"
echo "Timestamp: $CURRENT_TS"
echo "User:      $USER"
echo "Kernel:    $(uname -r)"

# Warn if running on critically low battery (<20%)
for bat in /sys/class/power_supply/BAT*; do
    [[ -r "$bat/status" && -r "$bat/capacity" ]] || continue
    bat_status=$(<"$bat/status")
    bat_cap=$(<"$bat/capacity")
    if [[ "$bat_status" == "Discharging" && "$bat_cap" -lt 20 ]]; then
        echo -e "${C_YELLOW}Warning: Battery is discharging at ${bat_cap}%. Plugging in AC power is recommended during system upgrades.${C_RESET}"
    fi
done

# Quick network check before asking for sudo
if command -v nm-online &> /dev/null && systemctl is-active --quiet NetworkManager; then
    if ! nm-online -q -t 2; then
        echo -e "${C_RED}No active network connection detected. Aborting.${C_RESET}"
        exit 1
    fi
fi

# Refresh sudo credentials and keep them alive until script exits
echo -e "${C_BLUE}Refreshing sudo credentials...${C_RESET}"
sudo -v || {
    echo -e "${C_RED}Failed to obtain sudo credentials. Aborting.${C_RESET}"
    exit 1
}

SUDO_KEEPALIVE_PID=""
cleanup() {
    if [[ -n "$SUDO_KEEPALIVE_PID" ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

(
    while true; do
        sleep 55
        sudo -n true 2>/dev/null || exit 0
        kill -0 "$$" 2>/dev/null || exit 0
    done
) </dev/null >/dev/null 2>&1 &
SUDO_KEEPALIVE_PID=$!

# Locale-safe, pipefail-safe directory size helpers
dir_size_hr() {
    local out
    out=$(du -sh "$1" 2>/dev/null || true)
    out=$(awk '{print $1}' <<< "$out")
    echo "${out:-N/A}"
}

dir_size_bytes() {
    local out
    out=$(du -sb "$1" 2>/dev/null || true)
    out=$(awk '{print $1}' <<< "$out")
    echo "${out:-0}"
}

# Package commands are non-interactive by default (unless -i/--interactive is set)
noconfirm_args=(--noconfirm)
yay_noninteractive_args=(--noconfirm --answerdiff None --answerclean None --answeredit None --answerupgrade None)
if (( INTERACTIVE_PKGS == 1 && AUTO_YES == 0 )); then
    noconfirm_args=()
    yay_noninteractive_args=()
fi

# ---------------------------------------------------------------------------
# 1. Mirrorlist Update (prefer cachyos-rate-mirrors on CachyOS)
# ---------------------------------------------------------------------------
mirrors_updated=0
if (( UPDATE_MIRRORS_FLAG == 1 )); then
    if command -v cachyos-rate-mirrors &> /dev/null; then
        echo -e "${C_BLUE}Updating CachyOS & Arch mirrorlists using cachyos-rate-mirrors...${C_RESET}"
        if sudo cachyos-rate-mirrors; then
            mirrors_updated=1
        else
            echo -e "${C_YELLOW}cachyos-rate-mirrors failed (continuing with existing mirrors).${C_RESET}"
        fi
    elif command -v reflector &> /dev/null; then
        echo -e "${C_BLUE}Updating Arch mirrorlist using reflector...${C_RESET}"
        if sudo reflector --country Germany,Switzerland,Austria --age 12 --protocol https --sort rate --save /etc/pacman.d/mirrorlist; then
            mirrors_updated=1
        else
            echo -e "${C_YELLOW}reflector failed (continuing with existing mirrors).${C_RESET}"
        fi
    else
        echo -e "${C_YELLOW}Neither cachyos-rate-mirrors nor reflector found; skipping mirrorlist update.${C_RESET}"
    fi
else
    echo -e "${C_YELLOW}Skipping mirrorlist update.${C_RESET}"
fi

# ---------------------------------------------------------------------------
# 2. Official Repository Upgrade (pacman)
# ---------------------------------------------------------------------------
echo -e "${C_BLUE}Updating official packages using pacman...${C_RESET}"
start_ts=$(date +%s)
pacman_args="-Syu"
if (( mirrors_updated == 1 )); then
    pacman_args="-Syyu"
fi

pacman_ok=1
if ! sudo pacman "$pacman_args" "${noconfirm_args[@]}"; then
    pacman_ok=0
    echo -e "${C_YELLOW}pacman returned non-zero (continuing with caution).${C_RESET}"
fi
end_ts=$(date +%s)
echo "pacman wall time: $((end_ts - start_ts))s"

# ---------------------------------------------------------------------------
# 3. AUR Package Upgrade (only if official upgrade succeeded)
# ---------------------------------------------------------------------------
aur_status="Skipped"
aur_helper=""
if command -v yay &> /dev/null; then
    aur_helper="yay"
elif command -v paru &> /dev/null; then
    aur_helper="paru"
elif command -v pamac &> /dev/null; then
    aur_helper="pamac"
fi

if (( SKIP_AUR == 1 )); then
    echo -e "${C_YELLOW}Skipping AUR updates (--no-aur).${C_RESET}"
elif (( pacman_ok == 0 )); then
    aur_status="Skipped (pacman failed)"
    echo -e "${C_YELLOW}Skipping AUR updates because official pacman upgrade failed (prevents partial upgrades).${C_RESET}"
elif [[ -z "$aur_helper" ]]; then
    aur_status="None installed"
    echo -e "${C_YELLOW}No AUR helper found (yay/paru/pamac); skipping AUR updates.${C_RESET}"
else
    echo -e "${C_BLUE}Updating AUR packages using ${aur_helper}...${C_RESET}"
    aur_start_ts=$(date +%s)
    case "$aur_helper" in
        yay)
            # -Sua updates AUR only (no redundant repo sync); --cleanafter & --removemake prevent build bloat & orphan makedepends
            if yay -Sua --cleanafter --removemake --sudoloop "${yay_noninteractive_args[@]}"; then
                aur_status="Updated (yay)"
            else
                aur_status="Failed (yay)"
                echo -e "${C_YELLOW}'yay' AUR update failed (continuing).${C_RESET}"
            fi
            ;;
        paru)
            if paru -Sua --cleanafter --removemake --sudoloop "${noconfirm_args[@]}"; then
                aur_status="Updated (paru)"
            else
                aur_status="Failed (paru)"
                echo -e "${C_YELLOW}'paru' AUR update failed (continuing).${C_RESET}"
            fi
            ;;
        pamac)
            pamac_args=(--no-confirm)
            (( INTERACTIVE_PKGS == 1 && AUTO_YES == 0 )) && pamac_args=()
            if pamac upgrade --aur "${pamac_args[@]}"; then
                aur_status="Updated (pamac)"
            else
                aur_status="Failed (pamac)"
                echo -e "${C_YELLOW}'pamac' AUR update failed (continuing).${C_RESET}"
            fi
            ;;
    esac
    aur_end_ts=$(date +%s)
    echo "${aur_helper} wall time: $((aur_end_ts - aur_start_ts))s"
fi

# ---------------------------------------------------------------------------
# 4. Orphan Package Cleanup (after BOTH pacman & AUR updates)
# ---------------------------------------------------------------------------
orphans_removed_count=0
orphans_status="None found"
if (( pacman_ok == 1 )); then
    pass=0
    while (( pass < 5 )); do
        mapfile -t orphans < <(pacman -Qdtq 2>/dev/null | awk 'NF' || true)
        if [[ ${#orphans[@]} -eq 0 ]]; then
            break
        fi
        echo -e "${C_BLUE}Found ${#orphans[@]} orphan package(s):${C_RESET}"
        printf '  - %s\n' "${orphans[@]}"

        remove_orphans=1
        if (( INTERACTIVE_PKGS == 1 && AUTO_YES == 0 )) && [[ -t 0 ]]; then
            remove_orphans=0
            read -r -p $'\033[1;34mRemove these orphan packages? (Tip: mark wanted tools with "sudo pacman -D --asexplicit <pkg>") [y/N] \033[0m' orphan_resp
            [[ "$orphan_resp" =~ ^[Yy]$ ]] && remove_orphans=1
        fi

        if (( remove_orphans == 1 )); then
            if sudo pacman -Rns --noconfirm "${orphans[@]}"; then
                orphans_removed_count=$((orphans_removed_count + ${#orphans[@]}))
                orphans_status="Removed (${orphans_removed_count})"
            else
                orphans_status="Partial/Failed"
                echo -e "${C_YELLOW}Failed to remove some orphans (continuing).${C_RESET}"
                break
            fi
        else
            orphans_status="Skipped (${#orphans[@]} remaining)"
            echo -e "${C_YELLOW}Skipping orphan removal.${C_RESET}"
            break
        fi
        pass=$((pass + 1))
    done

    if [[ "$orphans_status" == "None found" ]]; then
        echo -e "${C_GREEN}No orphan packages found.${C_RESET}"
    fi
else
    orphans_status="Skipped (pacman failed)"
    echo -e "${C_YELLOW}Skipping orphan removal because pacman upgrade returned non-zero.${C_RESET}"
fi

# ---------------------------------------------------------------------------
# 5. Package Cache Cleanup (pacman paccache + AUR helper cache)
# ---------------------------------------------------------------------------
echo -e "${C_BLUE}Cleaning pacman cache (keep last ${KEEP_PACCACHE} installed versions + purge uninstalled)...${C_RESET}"
pac_cache_before=$(dir_size_hr /var/cache/pacman/pkg/)
pac_cache_after="$pac_cache_before"

if command -v paccache &> /dev/null; then
    # Keep last KEEP_PACCACHE versions of installed packages
    sudo paccache -rk"$KEEP_PACCACHE" || echo -e "${C_YELLOW}paccache -rk${KEEP_PACCACHE} reported an issue (continuing).${C_RESET}"
    # Remove all cached versions of uninstalled packages
    sudo paccache -ruk0 || echo -e "${C_YELLOW}paccache -ruk0 reported an issue (continuing).${C_RESET}"
    pac_cache_after=$(dir_size_hr /var/cache/pacman/pkg/)
    echo "Pacman cache: ${pac_cache_before} -> ${pac_cache_after}"
else
    echo -e "${C_YELLOW}paccache is unavailable; skipping pacman cache prune.${C_RESET}"
fi

# Clean AUR helper cache (~/.cache/yay or ~/.cache/paru) without touching pacman cache
aur_cache_summary="Skipped"
if (( SKIP_AUR == 0 )); then
    if [[ "$aur_helper" == "yay" ]]; then
        yay_cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/yay"
        if [[ -d "$yay_cache_dir" ]]; then
            echo -e "${C_BLUE}Cleaning yay AUR build cache (${yay_cache_dir})...${C_RESET}"
            yay_before=$(dir_size_hr "$yay_cache_dir")
            # -Sca cleans AUR cache only (uninstalled build dirs + untracked build artifacts), preserving pacman paccache policy
            yay -Sca --noconfirm || echo -e "${C_YELLOW}yay -Sca returned non-zero (continuing).${C_RESET}"
            yay_after=$(dir_size_hr "$yay_cache_dir")
            aur_cache_summary="${yay_before} -> ${yay_after}"
            echo "yay cache:    ${aur_cache_summary}"
        else
            aur_cache_summary="Empty"
        fi
    elif [[ "$aur_helper" == "paru" ]]; then
        paru_cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/paru"
        if [[ -d "$paru_cache_dir" ]]; then
            echo -e "${C_BLUE}Cleaning paru AUR build cache (${paru_cache_dir})...${C_RESET}"
            paru_before=$(dir_size_hr "$paru_cache_dir")
            paru -Sca --noconfirm || echo -e "${C_YELLOW}paru -Sca returned non-zero (continuing).${C_RESET}"
            paru_after=$(dir_size_hr "$paru_cache_dir")
            aur_cache_summary="${paru_before} -> ${paru_after}"
            echo "paru cache:   ${aur_cache_summary}"
        else
            aur_cache_summary="Empty"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 6. System Journal Vacuum (locale-safe byte calculation)
# ---------------------------------------------------------------------------
echo -e "${C_BLUE}Vacuuming systemd journal older than 7 days...${C_RESET}"
journal_before_bytes=0
journal_after_bytes=0
if [[ -d /var/log/journal ]]; then
    journal_before_bytes=$(dir_size_bytes /var/log/journal)
fi
sudo journalctl --vacuum-time=7d || echo -e "${C_YELLOW}journalctl vacuum had an issue (continuing).${C_RESET}"
if [[ -d /var/log/journal ]]; then
    journal_after_bytes=$(dir_size_bytes /var/log/journal)
fi
space_freed_bytes=$((journal_before_bytes - journal_after_bytes))
if (( space_freed_bytes > 0 )); then
    journal_saved=$(numfmt --to=iec-i --suffix=B "$space_freed_bytes" 2>/dev/null || echo "${space_freed_bytes}B")
    echo -e "${C_GREEN}Journal space saved:${C_RESET} ${journal_saved}"
else
    journal_saved="0B"
    echo -e "${C_GREEN}Journal already clean (no space freed).${C_RESET}"
fi

# ---------------------------------------------------------------------------
# 7. Post-Update Health Checks (.pacnew files, failed systemd units, kernel)
# ---------------------------------------------------------------------------
pacnew_files=()
if command -v pacdiff &> /dev/null; then
    mapfile -t pacnew_files < <(pacdiff -o 2>/dev/null | awk 'NF' || true)
    if [[ ${#pacnew_files[@]} -gt 0 ]]; then
        echo -e "\n${C_YELLOW}Warning: ${#pacnew_files[@]} .pacnew/.pacsave file(s) need review (run 'sudo pacdiff'):${C_RESET}"
        printf '  - %s\n' "${pacnew_files[@]}"
    fi
fi

failed_sys=()
failed_usr=()
mapfile -t failed_sys < <(systemctl --failed --no-legend --plain 2>/dev/null | awk 'NF {print $1}' || true)
mapfile -t failed_usr < <(systemctl --user --failed --no-legend --plain 2>/dev/null | awk 'NF {print $1}' || true)
if [[ ${#failed_sys[@]} -gt 0 ]]; then
    echo -e "\n${C_YELLOW}Warning: Failed system units:${C_RESET} ${failed_sys[*]}"
fi
if [[ ${#failed_usr[@]} -gt 0 ]]; then
    echo -e "${C_YELLOW}Warning: Failed user units:${C_RESET} ${failed_usr[*]}"
fi

kernel_updated=0
if [[ ! -d "/usr/lib/modules/$(uname -r)" ]]; then
    kernel_updated=1
    echo -e "\n${C_YELLOW}Notice: Running kernel ($(uname -r)) was upgraded — reboot is strongly recommended.${C_RESET}"
fi

# ---------------------------------------------------------------------------
# 8. Dotfiles Restore / Repair
# ---------------------------------------------------------------------------
find_restore_script() {
    local sdir
    sdir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if [[ -f "$sdir/restore-dotfiles.sh" ]]; then
        echo "$sdir/restore-dotfiles.sh"
    elif [[ -f "$HOME/.config/scripts/restore-dotfiles.sh" ]]; then
        echo "$HOME/.config/scripts/restore-dotfiles.sh"
    elif [[ -f "$HOME/dotfiles/.config/scripts/restore-dotfiles.sh" ]]; then
        echo "$HOME/dotfiles/.config/scripts/restore-dotfiles.sh"
    elif [[ -f "$HOME/p3drovfx-dotfiles/.config/scripts/restore-dotfiles.sh" ]]; then
        echo "$HOME/p3drovfx-dotfiles/.config/scripts/restore-dotfiles.sh"
    else
        echo ""
    fi
}

dots_script="$(find_restore_script)"

if (( UPDATE_DOTFILES == 1 )); then
    echo -e "\n${C_BLUE}Restoring custom dotfiles from GitHub...${C_RESET}"
    if [[ -n "$dots_script" && -f "$dots_script" ]]; then
        if (( FULL_DOTFILES_REPAIR == 1 )); then
            bash "$dots_script" || echo -e "${C_YELLOW}Dotfiles update failed (continuing).${C_RESET}"
        else
            bash "$dots_script" --no-upstream || echo -e "${C_YELLOW}Dotfiles restore failed (continuing).${C_RESET}"
        fi
    else
        echo -e "${C_YELLOW}restore-dotfiles.sh not found (checked script dir, ~/.config/scripts, ~/dotfiles).${C_RESET}"
    fi
elif (( AUTO_YES == 0 )) && [[ -t 0 ]]; then
    read -r -p $'\n\033[1;34mDid the update break dotfiles or do you want to restore custom dotfiles from GitHub? [y/N] \033[0m' dots_resp
    if [[ "$dots_resp" =~ ^[Yy]$ ]]; then
        if [[ -n "$dots_script" && -f "$dots_script" ]]; then
            read -r -p $'\033[1;34mRun full repair? (Update ii-p3drovfx upstream first via ii-p3drovfx update) [Y/n] \033[0m' full_resp
            if [[ "$full_resp" =~ ^[Nn]$ ]]; then
                bash "$dots_script" --no-upstream || echo -e "${C_YELLOW}Dotfiles restore failed (continuing).${C_RESET}"
            else
                bash "$dots_script" || echo -e "${C_YELLOW}Dotfiles repair failed (continuing).${C_RESET}"
                FULL_DOTFILES_REPAIR=1
            fi
            UPDATE_DOTFILES=1
        else
            echo -e "${C_YELLOW}restore-dotfiles.sh not found (checked script dir, ~/.config/scripts, ~/dotfiles).${C_RESET}"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 9. Reboot Prompt
# ---------------------------------------------------------------------------
reboot_wanted=0
if (( NO_REBOOT == 1 )); then
    echo -e "${C_YELLOW}Reboot suppressed by option (--no-reboot).${C_RESET}"
elif (( AUTO_YES == 1 )); then
    if (( kernel_updated == 1 )); then
        reboot_wanted=1
    else
        echo -e "${C_GREEN}Kernel unchanged — skipping automatic reboot in --yes mode.${C_RESET}"
    fi
elif [[ -t 0 ]]; then
    if (( kernel_updated == 1 )); then
        read -r -p $'\n\033[1;33mKernel was updated. Reboot now? [Y/n] \033[0m' reboot_resp
        [[ "$reboot_resp" =~ ^[Yy]$ || -z "$reboot_resp" ]] && reboot_wanted=1
    else
        read -r -p $'\n\033[1;34mWould you like to reboot now? [y/N] \033[0m' reboot_resp
        [[ "$reboot_resp" =~ ^[Yy]$ ]] && reboot_wanted=1
    fi
fi

# ---------------------------------------------------------------------------
# 10. Summary
# ---------------------------------------------------------------------------
echo -e "\n${C_CYAN}--- Maintenance Summary ---${C_RESET}"
echo "Mirrors updated:  $([[ $mirrors_updated -eq 1 ]] && echo Yes || echo Skipped/Failed)"
echo "System updated:   $([[ $pacman_ok -eq 1 ]] && echo Yes || echo "Partial/Failed")"
echo "AUR packages:     $aur_status"
echo "Orphans:          $orphans_status"
echo "Pacman cache:     ${pac_cache_before} -> ${pac_cache_after} (kept last ${KEEP_PACCACHE}, purged uninstalled)"
echo "AUR cache:        $aur_cache_summary"
echo "Journal freed:    $journal_saved"
echo ".pacnew pending:  ${#pacnew_files[@]}"
echo "Failed units:     system=${#failed_sys[@]}, user=${#failed_usr[@]}"
echo "Kernel upgraded:  $([[ $kernel_updated -eq 1 ]] && echo "Yes (reboot recommended)" || echo No)"
echo "Dotfiles:         $([[ $UPDATE_DOTFILES -eq 1 ]] && echo "Restored$([[ $FULL_DOTFILES_REPAIR -eq 1 ]] && echo " (Full repair)" || echo "")" || echo Skipped)"
echo "Reboot:           $([[ $reboot_wanted -eq 1 ]] && echo Yes || echo No)"
echo "Log file:         $log_file"
echo -e "\n${C_CYAN}Tip: To repair/restore dotfiles anytime: restore-dots (or ~/.config/scripts/restore-dotfiles.sh)${C_RESET}"
echo -e "${C_RESET}"

# Allow tee subshell to finish flushing to logfile
sleep 0.2

if (( reboot_wanted == 1 )); then
    echo -e "${C_GREEN}Rebooting now...${C_RESET}"
    sudo reboot
else
    if (( NO_REBOOT == 1 )); then
        echo -e "${C_YELLOW}Reboot suppressed by option.${C_RESET}"
    elif (( kernel_updated == 1 )); then
        echo -e "${C_YELLOW}Reboot skipped — please reboot soon to load the new kernel.${C_RESET}"
    else
        echo -e "${C_GREEN}Maintenance finished — no reboot required.${C_RESET}"
    fi
    if command -v notify-send &> /dev/null; then
        if (( pacman_ok == 0 )) || [[ "$aur_status" == Failed* ]]; then
            notify-send -u critical "System maintenance finished with errors" "Check log: $log_file"
        elif (( kernel_updated == 1 )); then
            notify-send "System maintenance completed" "Kernel updated — reboot recommended."
        else
            notify-send "System maintenance completed" "All tasks finished."
        fi
    fi
fi
