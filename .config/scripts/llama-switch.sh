#!/usr/bin/env bash
set -euo pipefail

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/llama/server"
PROFILES_DIR="$CONFIG_DIR/profiles"
ENV_FILE="$CONFIG_DIR/environment.conf"
SERVICE="llama-server.service"
PORT=8080

notify() {
    local urgency="$1"
    local title="$2"
    local body="$3"
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -a "Local AI" -u "$urgency" -h "string:x-canonical-private-synchronous:llama-switch" "$title" "$body" || true
    fi
    printf '[Local AI] %s: %s\n' "$title" "$body"
}

vram_summary() {
    # Prefer the discrete AMD GPU (largest VRAM) via sysfs; fall back to nvidia-smi
    local best_total=0 best_used=0 total_file used_file total_bytes used_bytes
    for total_file in /sys/class/drm/card*/device/mem_info_vram_total; do
        [[ -r "$total_file" ]] || continue
        used_file="${total_file%_total}_used"
        [[ -r "$used_file" ]] || continue
        total_bytes="$(cat "$total_file" 2>/dev/null || echo 0)"
        used_bytes="$(cat "$used_file" 2>/dev/null || echo 0)"
        if (( total_bytes > best_total )); then
            best_total="$total_bytes"
            best_used="$used_bytes"
        fi
    done

    if (( best_total > 0 )); then
        local total_mib used_mib free_mib
        total_mib=$(( best_total / 1024 / 1024 ))
        used_mib=$(( best_used / 1024 / 1024 ))
        free_mib=$(( total_mib - used_mib ))
        printf '%d / %d MiB used (%d MiB free)' "$used_mib" "$total_mib" "$free_mib"
        return 0
    fi

    if command -v nvidia-smi >/dev/null 2>&1; then
        local nv
        nv="$(nvidia-smi --query-gpu=memory.used,memory.total,memory.free --format=csv,noheader,nounits 2>/dev/null | head -n1 || true)"
        if [[ -n "$nv" ]]; then
            local used_mib total_mib free_mib
            IFS=',' read -r used_mib total_mib free_mib <<< "$nv"
            printf '%d / %d MiB used (%d MiB free)' "${used_mib// /}" "${total_mib// /}" "${free_mib// /}"
            return 0
        fi
    fi

    printf 'VRAM unavailable'
}

expand_home() {
    local val="$1"
    val="${val//\$\{HOME\}/$HOME}"
    val="${val//\$HOME/$HOME}"
    printf '%s' "$val"
}

active_alias() {
    if [[ -r "$ENV_FILE" ]]; then
        grep -E '^LLAMA_ARG_ALIAS=' "$ENV_FILE" | head -n1 | cut -d= -f2- || true
    fi
}

stop_server() {
    if ! systemctl --user is-active --quiet "$SERVICE"; then
        notify normal "Local AI already stopped" "VRAM: $(vram_summary)"
        return 0
    fi
    systemctl --user stop "$SERVICE"
    sleep 0.5
    notify normal "Local AI stopped" "GPU VRAM released ($(vram_summary))"
}

status_server() {
    if systemctl --user is-active --quiet "$SERVICE"; then
        local model health
        model="$(active_alias)"
        health="loading…"
        if curl -sf --max-time 2 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
            health="ready on port ${PORT}"
        fi
        notify normal "Local AI active: ${model:-unknown}" "${health} · VRAM: $(vram_summary)"
    else
        notify normal "Local AI inactive" "No model loaded · VRAM: $(vram_summary)"
    fi
}

start_profile() {
    local profile="$1"
    local profile_file="$PROFILES_DIR/${profile}.conf"

    if [[ ! -f "$profile_file" ]]; then
        notify critical "Unknown Local AI profile" "Profile not found: $profile_file"
        exit 1
    fi

    local raw_model_path model_path
    raw_model_path="$(grep -E '^LLAMA_ARG_MODEL=' "$profile_file" | head -n1 | cut -d= -f2-)"
    model_path="$(expand_home "$raw_model_path")"
    if [[ -z "$model_path" || ! -f "$model_path" ]]; then
        notify normal "Model file missing" "Please download it first to:"$'\n'"${model_path:-$HOME/models/}"
        exit 1
    fi

    # For 2-part split GGUFs (00001-of-00002), ensure shard 2 is also present
    if [[ "$model_path" == *"-00001-of-00002.gguf" ]]; then
        local shard2="${model_path/-00001-of-00002.gguf/-00002-of-00002.gguf}"
        if [[ ! -f "$shard2" ]]; then
            notify normal "Second model shard missing" "Please also download:"$'\n'"${shard2}"
            exit 1
        fi
    fi

    mkdir -p "$CONFIG_DIR"
    # Render profile into environment.conf with $HOME resolved (systemd EnvironmentFile does not expand $HOME)
    sed "s|\${HOME}|$HOME|g; s|\$HOME|$HOME|g" "$profile_file" > "$ENV_FILE"
    notify normal "Starting Local AI…" "Loading ${profile} on GPU…"

    systemctl --user daemon-reload
    systemctl --user restart "$SERVICE"

    # Wait until llama-server /health responds HTTP 200 (up to 90s)
    local i
    for ((i = 0; i < 180; i++)); do
        if ! systemctl --user is-active --quiet "$SERVICE"; then
            notify critical "Local AI failed to start" "Check logs: journalctl --user -u ${SERVICE} -n 30"
            exit 1
        fi
        if curl -sf --max-time 2 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
            notify normal "Local AI ready: ${profile}" "API: http://127.0.0.1:${PORT}/v1"$'\n'"VRAM: $(vram_summary)"
            return 0
        fi
        sleep 0.5
    done

    notify normal "Local AI still loading…" "Server is running but /health is not ready yet. Check: journalctl --user -u ${SERVICE}"
}

cmd="${1:-status}"
case "$cmd" in
    stop|off|disable)
        stop_server
        ;;
    status)
        status_server
        ;;
    toggle)
        if systemctl --user is-active --quiet "$SERVICE"; then
            stop_server
        else
            last="$(active_alias)"
            start_profile "${last:-gpt-oss-20b}"
        fi
        ;;
    *)
        start_profile "$cmd"
        ;;
esac
