#!/usr/bin/env python3
"""
Lightweight Hyprland -> Discord Rich Presence daemon (Python stdlib only).

Listens to Hyprland's IPC event socket (socket2.sock) and publishes the active
application to Equibop/Vesktop/Discord's local IPC socket (discord-ipc-0).

Privacy-first:
  - Window titles are never sent by default.
  - Only explicitly allowlisted browser sites (via title regex or MPRIS domain)
    are matched for browser windows (e.g. SoundCloud, Twitch, Jellyfin).
  - Discord clients, Spotify, and running games are ignored by default.
  - Client ID can live in untracked ~/.config/hypr-discord-rpc/client_id.
"""

from __future__ import annotations

import argparse
import fcntl
import fnmatch
import json
import os
import re
import select
import shutil
import signal
import socket
import struct
import subprocess
import sys
import time
import tomllib
import uuid
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "hypr-discord-rpc"
DEFAULT_CONFIG_PATH = CONFIG_DIR / "config.toml"
CLIENT_ID_FILE = CONFIG_DIR / "client_id"

OP_HANDSHAKE = 0
OP_FRAME = 1
OP_CLOSE = 2
OP_PING = 3
OP_PONG = 4

PLACEHOLDER_IDS = {"", "YOUR_DISCORD_APPLICATION_ID", "000000000000000000"}
HAS_PLAYERCTL = shutil.which("playerctl") is not None


def log(msg: str, *, debug_only: bool = False, debug: bool = False) -> None:
    if debug_only and not debug:
        return
    ts = time.strftime("%H:%M:%S")
    print(f"[{ts}] [hypr-discord-rpc] {msg}", file=sys.stderr, flush=True)


def clamp_discord_text(text: str | None) -> str | None:
    """Discord requires Rich Presence text fields to be 2..128 chars."""
    if not text:
        return None
    cleaned = " ".join(text.strip().split())
    if not cleaned:
        return None
    if len(cleaned) == 1:
        cleaned += " "
    if len(cleaned) > 128:
        cleaned = cleaned[:125].rstrip() + "..."
    return cleaned


def load_desktop_names() -> dict[str, str]:
    """Build a lowercase lookup table of WMClass / desktop-id -> pretty Name."""
    mapping: dict[str, str] = {}
    search_dirs = [
        Path("/usr/share/applications"),
        Path("/usr/local/share/applications"),
        Path.home() / ".local/share/applications",
    ]
    for directory in search_dirs:
        if not directory.is_dir():
            continue
        for desktop_file in directory.glob("*.desktop"):
            try:
                name = ""
                wm_class = ""
                in_entry = False
                with desktop_file.open("r", encoding="utf-8", errors="ignore") as f:
                    for raw_line in f:
                        line = raw_line.strip()
                        if line.startswith("["):
                            in_entry = line == "[Desktop Entry]"
                            continue
                        if not in_entry or "=" not in line:
                            continue
                        key, val = line.split("=", 1)
                        if key == "Name" and not name:
                            name = val.strip()
                        elif key == "StartupWMClass" and not wm_class:
                            wm_class = val.strip()
                if not name:
                    continue
                stem = desktop_file.stem.lower()
                mapping.setdefault(stem, name)
                if "." in stem:
                    mapping.setdefault(stem.rsplit(".", 1)[-1], name)
                if wm_class:
                    mapping[wm_class.lower()] = name
            except OSError:
                continue
    return mapping


def prettify_class(win_class: str, desktop_names: dict[str, str]) -> str:
    low = win_class.strip().lower()
    if not low:
        return ""
    if low in desktop_names:
        return desktop_names[low]
    if "." in low:
        short = low.rsplit(".", 1)[-1]
        if short in desktop_names:
            return desktop_names[short]
        low = short
    return low.replace("-", " ").replace("_", " ").title()


def matches_any(value: str, patterns: list[str]) -> bool:
    low = value.lower()
    return any(fnmatch.fnmatchcase(low, pat.lower()) for pat in patterns)


def host_matches_domains(url: str, domains: list[str]) -> bool:
    if not url or not domains:
        return False
    try:
        host = (urlparse(url).hostname or "").lower()
    except ValueError:
        return False
    if not host:
        return False
    for domain in domains:
        dom = domain.strip().lower().lstrip(".")
        if dom and (host == dom or host.endswith(f".{dom}")):
            return True
    return False


def read_client_id(cfg: dict[str, Any]) -> str | None:
    env_id = os.environ.get("HYPR_DISCORD_RPC_CLIENT_ID", "").strip()
    if env_id and env_id not in PLACEHOLDER_IDS and env_id.isdigit():
        return env_id

    if CLIENT_ID_FILE.is_file():
        try:
            for line in CLIENT_ID_FILE.read_text(encoding="utf-8").splitlines():
                line = line.strip()
                if line and not line.startswith("#"):
                    if line not in PLACEHOLDER_IDS and line.isdigit():
                        return line
                    break
        except OSError:
            pass

    cfg_id = str(cfg.get("client_id", "")).strip()
    if cfg_id and cfg_id not in PLACEHOLDER_IDS and cfg_id.isdigit():
        return cfg_id

    return None


class ConfigManager:
    def __init__(self, path: Path, debug: bool = False) -> None:
        self.path = path
        self.debug = debug
        self._mtimes: tuple[float, float] = (-1.0, -1.0)
        self.data: dict[str, Any] = {}
        self.compiled_sites: list[tuple[dict[str, Any], re.Pattern[str]]] = []
        self.mpris_sites: list[dict[str, Any]] = []
        self.apps: dict[str, dict[str, Any]] = {}
        self.client_id: str | None = None
        self.reload(force=True)

    def _current_mtimes(self) -> tuple[float, float]:
        cfg_mt = self.path.stat().st_mtime if self.path.exists() else -1.0
        cid_mt = CLIENT_ID_FILE.stat().st_mtime if CLIENT_ID_FILE.exists() else -1.0
        return (cfg_mt, cid_mt)

    def reload(self, force: bool = False) -> bool:
        mtimes = self._current_mtimes()
        if not force and mtimes == self._mtimes:
            return False
        self._mtimes = mtimes

        try:
            with self.path.open("rb") as f:
                data = tomllib.load(f)
        except Exception as exc:
            log(f"Failed to load {self.path}: {exc}")
            if not self.data:
                self.data = {}
            return False

        self.data = data
        self.apps = {k.lower(): v for k, v in data.get("apps", {}).items() if isinstance(v, dict)}
        self.mpris_sites = [s for s in data.get("mpris_sites", []) if isinstance(s, dict)]
        self.compiled_sites = []
        for site in data.get("browser_sites", []):
            pat = site.get("pattern")
            if not pat:
                continue
            try:
                self.compiled_sites.append((site, re.compile(pat, re.IGNORECASE)))
            except re.error as exc:
                log(f"Invalid regex in browser_sites ({site.get('name')}): {exc}")

        self.client_id = read_client_id(data)
        log(
            f"Loaded config ({len(self.apps)} apps, {len(self.compiled_sites)} title rules, "
            f"{len(self.mpris_sites)} MPRIS rules).",
            debug_only=True,
            debug=self.debug,
        )
        return True


class DiscordIPC:
    def __init__(self, debug: bool = False) -> None:
        self.debug = debug
        self.sock: socket.socket | None = None
        self.connected_client_id: str | None = None

    @staticmethod
    def _candidate_paths() -> list[Path]:
        dirs: list[Path] = []
        for env_key in ("XDG_RUNTIME_DIR", "TMPDIR", "TMP", "TEMP"):
            val = os.environ.get(env_key)
            if val:
                p = Path(val)
                if p not in dirs:
                    dirs.append(p)
        tmp = Path("/tmp")
        if tmp not in dirs:
            dirs.append(tmp)

        paths: list[Path] = []
        for d in dirs:
            for i in range(10):
                paths.append(d / f"discord-ipc-{i}")
        return paths

    def is_connected(self) -> bool:
        return self.sock is not None

    def close(self) -> None:
        if self.sock is not None:
            try:
                self._send_raw(OP_CLOSE, {})
            except OSError:
                pass
            try:
                self.sock.close()
            except OSError:
                pass
        self.sock = None
        self.connected_client_id = None

    def _send_raw(self, opcode: int, payload: dict[str, Any]) -> None:
        if self.sock is None:
            raise OSError("Not connected")
        body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
        header = struct.pack("<II", opcode, len(body))
        self.sock.sendall(header + body)

    def _recv_exact(self, n: int) -> bytes:
        assert self.sock is not None
        chunks: list[bytes] = []
        remaining = n
        while remaining > 0:
            chunk = self.sock.recv(remaining)
            if not chunk:
                raise ConnectionError("Discord IPC closed")
            chunks.append(chunk)
            remaining -= len(chunk)
        return b"".join(chunks)

    def _recv_frame(self, timeout: float = 3.0) -> tuple[int, dict[str, Any]]:
        assert self.sock is not None
        self.sock.settimeout(timeout)
        header = self._recv_exact(8)
        opcode, length = struct.unpack("<II", header)
        if length > 5 * 1024 * 1024:
            raise ValueError(f"Frame too large: {length}")
        raw = self._recv_exact(length) if length else b"{}"
        data = json.loads(raw.decode("utf-8", errors="replace")) if raw else {}
        return opcode, data

    def drain_incoming(self) -> None:
        """Read pending frames without blocking so socket buffers never fill up."""
        if self.sock is None:
            return
        try:
            while True:
                readable, _, _ = select.select([self.sock], [], [], 0.0)
                if not readable:
                    break
                opcode, data = self._recv_frame(timeout=0.5)
                if opcode == OP_PING:
                    self._send_raw(OP_PONG, data)
                elif opcode == OP_CLOSE:
                    log("Discord IPC closed connection.", debug_only=True, debug=self.debug)
                    self.close()
                    break
        except (OSError, ConnectionError, ValueError, json.JSONDecodeError):
            self.close()

    def connect(self, client_id: str) -> bool:
        if self.sock is not None and self.connected_client_id == client_id:
            return True
        self.close()

        for path in self._candidate_paths():
            if not path.exists():
                continue
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            try:
                s.settimeout(3.0)
                s.connect(str(path))
                self.sock = s
                self._send_raw(OP_HANDSHAKE, {"v": 1, "client_id": client_id})
                opcode, resp = self._recv_frame(timeout=3.0)
                if opcode == OP_FRAME and resp.get("evt") == "READY":
                    self.connected_client_id = client_id
                    log(f"Connected to Discord IPC ({path}).", debug_only=True, debug=self.debug)
                    return True
                log(f"Unexpected handshake reply from {path}: {resp}", debug_only=True, debug=self.debug)
                self.close()
            except (OSError, ConnectionError, ValueError, json.JSONDecodeError) as exc:
                log(f"Failed connecting to {path}: {exc}", debug_only=True, debug=self.debug)
                try:
                    s.close()
                except OSError:
                    pass
                self.sock = None
        return False

    def set_activity(self, activity: dict[str, Any] | None) -> bool:
        if self.sock is None:
            return False
        payload = {
            "cmd": "SET_ACTIVITY",
            "args": {
                "pid": os.getpid(),
                "activity": activity,
            },
            "nonce": str(uuid.uuid4()),
        }
        try:
            self._send_raw(OP_FRAME, payload)
            self.drain_incoming()
            return self.sock is not None
        except (OSError, ConnectionError) as exc:
            log(f"Failed to send activity to Discord IPC: {exc}", debug_only=True, debug=self.debug)
            self.close()
            return False


def get_hyprland_socket2() -> Path | None:
    sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
    if not sig:
        return None
    runtime_dir = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    sock_path = runtime_dir / "hypr" / sig / ".socket2.sock"
    if sock_path.exists():
        return sock_path
    legacy = Path("/tmp/hypr") / sig / ".socket2.sock"
    return legacy if legacy.exists() else None


def query_active_window() -> tuple[str, str, str]:
    try:
        out = subprocess.check_output(
            ["hyprctl", "activewindow", "-j"],
            stderr=subprocess.DEVNULL,
            timeout=2.0,
        )
        info = json.loads(out.decode("utf-8", errors="replace"))
        if isinstance(info, dict):
            addr = str(info.get("address") or "").removeprefix("0x").lower()
            return addr, str(info.get("class") or ""), str(info.get("title") or "")
    except Exception:
        pass
    return "", "", ""


def is_any_game_running(game_patterns: list[str]) -> bool:
    if not game_patterns:
        return False
    try:
        out = subprocess.check_output(
            ["hyprctl", "clients", "-j"],
            stderr=subprocess.DEVNULL,
            timeout=2.0,
        )
        clients = json.loads(out.decode("utf-8", errors="replace"))
        if not isinstance(clients, list):
            return False
        for client in clients:
            cls = str(client.get("class") or "")
            init_cls = str(client.get("initialClass") or "")
            if (cls and matches_any(cls, game_patterns)) or (init_cls and matches_any(init_cls, game_patterns)):
                return True
    except Exception:
        pass
    return False


def query_browser_mpris(allowed_players: list[str]) -> list[dict[str, str]]:
    """Query active browser MPRIS metadata via playerctl."""
    if not HAS_PLAYERCTL:
        return []
    try:
        out = subprocess.check_output(
            [
                "playerctl",
                "-a",
                "metadata",
                "--format",
                "{{playerName}}\t{{status}}\t{{xesam:url}}\t{{xesam:title}}\t{{xesam:artist}}",
            ],
            stderr=subprocess.DEVNULL,
            timeout=1.5,
        )
    except Exception:
        return []

    players_low = [p.lower() for p in allowed_players]
    entries: list[dict[str, str]] = []
    for raw_line in out.decode("utf-8", errors="replace").splitlines():
        parts = raw_line.split("\t")
        if len(parts) < 5:
            continue
        player, status, url, title, artist = (p.strip() for p in parts[:5])
        if players_low and not any(player.lower().startswith(p) for p in players_low):
            continue
        entries.append(
            {
                "player": player,
                "status": status,
                "url": url,
                "title": title,
                "artist": artist,
            }
        )
    return entries


def match_browser_mpris(
    win_title: str,
    cfg: ConfigManager,
    mpris_entries: list[dict[str, str]] | None = None,
    *,
    playing_only: bool = False,
) -> dict[str, Any] | None:
    if not cfg.mpris_sites:
        return None
    if mpris_entries is None:
        allowed_players = cfg.data.get(
            "browser_mpris_players",
            ["firefox", "zen", "chromium", "brave", "plasma-browser-integration"],
        )
        mpris_entries = query_browser_mpris(allowed_players)
    if not mpris_entries:
        return None

    default_icon = str(cfg.data.get("default_icon", "")).strip()
    win_title_low = win_title.lower()

    for site in cfg.mpris_sites:
        domains = [str(d) for d in site.get("domains", [])]
        matching: list[dict[str, str]] = []
        for entry in mpris_entries:
            if not host_matches_domains(entry["url"], domains):
                continue
            is_playing = entry["status"].lower() == "playing"
            if playing_only and not is_playing:
                continue
            title_matches_tab = bool(entry["title"]) and entry["title"].lower() in win_title_low
            if is_playing or title_matches_tab:
                matching.append(entry)

        if not matching:
            continue

        # Prefer actively playing entries with a separate artist field (e.g. plasma-browser-integration)
        matching.sort(
            key=lambda e: (
                e["status"].lower() == "playing",
                bool(e["artist"]),
                bool(e["title"]),
            ),
            reverse=True,
        )
        best = matching[0]
        site_name = str(site.get("name", "Media"))
        site_icon = str(site.get("icon", "")).strip() or default_icon
        site_default_state = str(site.get("default_state", f"Using {site_name}"))
        show_title = bool(site.get("show_title", False))

        track_text = ""
        if show_title and best["title"]:
            track_text = f"{best['title']} — {best['artist']}" if best["artist"] else best["title"]

        details = clamp_discord_text(site_name)
        state = clamp_discord_text(track_text) if track_text else clamp_discord_text(site_default_state)

        activity: dict[str, Any] = {"type": 0}
        if details:
            activity["details"] = details
        if state:
            activity["state"] = state
        if site_icon:
            activity["assets"] = {
                "large_image": site_icon,
                "large_text": clamp_discord_text(site_name) or site_name,
            }
        return activity

    return None


def build_presence(
    win_class: str,
    win_title: str,
    cfg: ConfigManager,
    desktop_names: dict[str, str],
    mpris_entries: list[dict[str, str]] | None = None,
) -> tuple[str, dict[str, Any] | None]:
    """
    Resolve a Hyprland window (class, title) into (action, activity_dict).
    action is one of: "set", "clear", "keep".
    """
    data = cfg.data
    cls = win_class.strip()
    if not cls:
        return "clear", None

    ignore_classes: list[str] = data.get("ignore_classes", [])
    if matches_any(cls, ignore_classes):
        behavior = str(data.get("ignore_behavior", "clear")).lower()
        return ("keep" if behavior == "keep" else "clear"), None

    if data.get("pause_when_game_running", True):
        game_patterns: list[str] = data.get("game_patterns", [])
        if is_any_game_running(game_patterns):
            return "clear", None

    cls_low = cls.lower()
    default_state = str(data.get("default_state", "Active on Hyprland"))
    default_icon = str(data.get("default_icon", "")).strip()
    default_icon_text = str(data.get("default_icon_text", "Hyprland")).strip()
    global_show_title = bool(data.get("show_window_title", False))

    browser_classes: list[str] = [b.lower() for b in data.get("browser_classes", [])]
    if cls_low in browser_classes:
        resolved_mpris = mpris_entries
        if resolved_mpris is None and cfg.mpris_sites:
            allowed_players = data.get(
                "browser_mpris_players",
                ["firefox", "zen", "chromium", "brave", "plasma-browser-integration"],
            )
            resolved_mpris = query_browser_mpris(allowed_players)

        # 1. Actively playing allowlisted browser media via MPRIS takes precedence
        #    (gives exact track + artist even on profile pages or title-less tabs)
        mpris_activity = match_browser_mpris(win_title, cfg, mpris_entries=resolved_mpris, playing_only=True)
        if mpris_activity is not None:
            return "set", mpris_activity

        # 2. Explicit allowlisted browser tab titles (SoundCloud, Twitch, Jellyfin)
        if win_title:
            for site, regex in cfg.compiled_sites:
                match = regex.match(win_title.strip())
                if not match:
                    continue
                site_name = str(site.get("name", "Browser"))
                site_icon = str(site.get("icon", "")).strip() or default_icon
                site_default_state = str(site.get("default_state", f"Using {site_name}"))
                show_title = bool(site.get("show_title", False))

                matched_title = ""
                if show_title:
                    groups = match.groupdict()
                    matched_title = (groups.get("title") or groups.get("title2") or "").strip()

                details = clamp_discord_text(site_name)
                state = clamp_discord_text(matched_title) if matched_title else clamp_discord_text(site_default_state)

                activity: dict[str, Any] = {"type": 0}
                if details:
                    activity["details"] = details
                if state:
                    activity["state"] = state
                if site_icon:
                    activity["assets"] = {
                        "large_image": site_icon,
                        "large_text": clamp_discord_text(site_name) or site_name,
                    }
                return "set", activity

        # 3. Paused allowlisted MPRIS media whose track title matches the active tab
        mpris_activity = match_browser_mpris(win_title, cfg, mpris_entries=resolved_mpris, playing_only=False)
        if mpris_activity is not None:
            return "set", mpris_activity

    app_cfg = cfg.apps.get(cls_low)
    if app_cfg:
        app_name = str(app_cfg.get("name") or prettify_class(cls, desktop_names))
        app_state = str(app_cfg.get("state") or default_state)
        app_icon = str(app_cfg.get("icon") or default_icon).strip()
        app_show_title = bool(app_cfg.get("show_title", global_show_title))
    else:
        app_name = prettify_class(cls, desktop_names)
        app_state = default_state
        app_icon = default_icon
        app_show_title = global_show_title

    details = clamp_discord_text(app_name)
    state = clamp_discord_text(win_title) if (app_show_title and win_title) else clamp_discord_text(app_state)

    activity = {"type": 0}
    if details:
        activity["details"] = details
    if state:
        activity["state"] = state
    if app_icon:
        activity["assets"] = {
            "large_image": app_icon,
            "large_text": clamp_discord_text(app_name if app_cfg else default_icon_text) or app_name,
        }
    return "set", activity


def acquire_single_instance_lock() -> Any:
    runtime_dir = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp"))
    lock_path = runtime_dir / "hypr-discord-rpc.lock"
    lock_file = lock_path.open("w")
    try:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        lock_file.close()
        return None
    lock_file.write(f"{os.getpid()}\n")
    lock_file.flush()
    return lock_file


def main() -> int:
    parser = argparse.ArgumentParser(description="Hyprland -> Discord Rich Presence daemon")
    parser.add_argument("--config", type=Path, default=DEFAULT_CONFIG_PATH, help="Path to config.toml")
    parser.add_argument("--debug", action="store_true", help="Enable verbose debug logging to stderr")
    parser.add_argument("--dry-run", action="store_true", help="Evaluate windows without connecting to Discord")
    args = parser.parse_args()

    if not args.dry_run:
        lock = acquire_single_instance_lock()
        if lock is None:
            log("Already running (lock held) - exiting duplicate instance.", debug_only=True, debug=args.debug)
            return 0
    else:
        lock = None

    running = True

    def handle_signal(_signum: int, _frame: Any) -> None:
        nonlocal running
        running = False

    signal.signal(signal.SIGINT, handle_signal)
    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGPIPE, signal.SIG_IGN)

    cfg = ConfigManager(args.config, debug=args.debug)
    desktop_names = load_desktop_names()
    ipc = DiscordIPC(debug=args.debug)

    current_addr, current_class, current_title = query_active_window()
    pending_since: float | None = time.monotonic()
    last_sent_key: str | None = None
    activity_start_ts: int = int(time.time())
    warned_missing_id = False
    last_reconnect_attempt = 0.0
    last_config_check = time.monotonic()
    last_mpris_poll = time.monotonic()

    hypr_sock: socket.socket | None = None
    hypr_buf = ""

    def connect_hypr() -> socket.socket | None:
        sock_path = get_hyprland_socket2()
        if sock_path is None:
            return None
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            s.connect(str(sock_path))
            s.setblocking(False)
            log(f"Connected to Hyprland event socket ({sock_path}).", debug_only=True, debug=args.debug)
            return s
        except OSError as exc:
            log(f"Hyprland socket2 error: {exc}", debug_only=True, debug=args.debug)
            s.close()
            return None

    hypr_sock = connect_hypr()

    try:
        while running:
            now = time.monotonic()

            if now - last_config_check >= 2.0:
                last_config_check = now
                if cfg.reload():
                    warned_missing_id = False
                    last_sent_key = None
                    pending_since = now
                    if ipc.is_connected() and ipc.connected_client_id != cfg.client_id:
                        ipc.close()

            if hypr_sock is None:
                hypr_sock = connect_hypr()

            rlist = [hypr_sock] if hypr_sock is not None else []
            wait_time = 0.5
            if pending_since is not None:
                debounce = float(cfg.data.get("debounce_seconds", 1.5))
                wait_time = max(0.05, min(wait_time, debounce - (now - pending_since)))

            if rlist:
                readable, _, _ = select.select(rlist, [], [], wait_time)
            else:
                time.sleep(wait_time)
                readable = []

            if hypr_sock is not None and hypr_sock in readable:
                try:
                    chunk = hypr_sock.recv(8192)
                    if not chunk:
                        raise ConnectionError("Hyprland socket closed")
                    hypr_buf += chunk.decode("utf-8", errors="replace")
                    while "\n" in hypr_buf:
                        line, hypr_buf = hypr_buf.split("\n", 1)
                        if line.startswith("activewindow>>"):
                            payload = line[len("activewindow>>"):]
                            cls, title = payload.split(",", 1) if "," in payload else (payload, "")
                            if cls != current_class or title != current_title:
                                current_class, current_title = cls, title
                                pending_since = time.monotonic()
                        elif line.startswith("activewindowv2>>"):
                            current_addr = line[len("activewindowv2>>"):].strip().removeprefix("0x").lower()
                        elif line.startswith("windowtitlev2>>"):
                            payload = line[len("windowtitlev2>>"):]
                            addr, title = payload.split(",", 1) if "," in payload else (payload, "")
                            addr = addr.strip().removeprefix("0x").lower()
                            if addr and addr == current_addr and title != current_title:
                                current_title = title
                                browser_classes = [b.lower() for b in cfg.data.get("browser_classes", [])]
                                if current_class.lower() in browser_classes or bool(cfg.data.get("show_window_title", False)):
                                    pending_since = time.monotonic()
                        elif line.startswith("closewindow>>"):
                            if cfg.data.get("pause_when_game_running", True) and last_sent_key == "__CLEAR__":
                                pending_since = time.monotonic()
                except (OSError, ConnectionError):
                    try:
                        hypr_sock.close()
                    except OSError:
                        pass
                    hypr_sock = None
                    hypr_buf = ""

            ipc.drain_incoming()
            now = time.monotonic()

            # Periodically refresh browser MPRIS metadata (catches background-tab track changes / pause)
            browser_classes = [b.lower() for b in cfg.data.get("browser_classes", [])]
            if (
                pending_since is None
                and cfg.mpris_sites
                and current_class.lower() in browser_classes
                and (now - last_mpris_poll) >= 5.0
            ):
                last_mpris_poll = now
                pending_since = now - float(cfg.data.get("debounce_seconds", 1.5))

            if not args.dry_run:
                if not cfg.client_id:
                    if not warned_missing_id:
                        log(
                            f"No valid Discord Application ID configured. "
                            f"Put your ID into {CLIENT_ID_FILE} or {args.config}."
                        )
                        warned_missing_id = True
                    continue

                if not ipc.is_connected():
                    if now - last_reconnect_attempt >= 5.0:
                        last_reconnect_attempt = now
                        if ipc.connect(cfg.client_id):
                            last_sent_key = None
                            pending_since = now
                    continue

            debounce = float(cfg.data.get("debounce_seconds", 1.5))
            if pending_since is not None and (now - pending_since) >= debounce:
                pending_since = None
                last_mpris_poll = now
                action, activity = build_presence(current_class, current_title, cfg, desktop_names)

                if action == "keep":
                    log(f"Ignored (keeping previous status): class={current_class!r}", debug_only=True, debug=args.debug)
                    continue

                if action == "clear" or activity is None:
                    if last_sent_key != "__CLEAR__":
                        log(f"Clearing presence (class={current_class!r})", debug_only=True, debug=args.debug)
                        if args.dry_run:
                            print("DRY-RUN CLEAR", flush=True)
                            last_sent_key = "__CLEAR__"
                        elif ipc.set_activity(None):
                            last_sent_key = "__CLEAR__"
                    continue

                key = json.dumps(activity, sort_keys=True)
                if key != last_sent_key:
                    activity_start_ts = int(time.time())
                    payload_activity = dict(activity)
                    payload_activity["timestamps"] = {"start": activity_start_ts}
                    log(f"Setting presence: {payload_activity}", debug_only=True, debug=args.debug)
                    if args.dry_run:
                        print("DRY-RUN SET:", json.dumps(payload_activity, ensure_ascii=False), flush=True)
                        last_sent_key = key
                    elif ipc.set_activity(payload_activity):
                        last_sent_key = key
    finally:
        if hypr_sock is not None:
            try:
                hypr_sock.close()
            except OSError:
                pass
        if ipc.is_connected():
            ipc.set_activity(None)
            ipc.close()
        if lock is not None:
            try:
                lock.close()
            except OSError:
                pass

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
