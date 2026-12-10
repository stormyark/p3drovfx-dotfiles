# My Dotfiles (p3drovfx-dotfiles)

This directory contains the personal dotfiles and overrides for my Arch Linux / CachyOS & [P3DROVFX/ii-p3drovfx](https://github.com/P3DROVFX/ii-p3drovfx) setup.

## Requirements

Ensure you have the following installed on your system (after installing `ii-p3drovfx`):

```bash
sudo pacman -S --needed git stow jq
```

*(Optional for voice toggle `ALT + SPACE`: install `hyprvoice-bin` via `yay -S hyprvoice-bin`.)*

## Installation

Clone the repo and run `./install.sh --quick` (after `ii-p3drovfx` is already installed):
```bash
git clone https://github.com/stormyark/p3drovfx-dotfiles.git ~/dotfiles
cd ~/dotfiles
./install.sh --quick
```

---

## Keybinds & Custom Config Architecture

### Selective `hl.bind` Filter (instead of freezing upstream `keybinds.lua`)
In `ii-p3drovfx`, `~/.config/hypr/custom/` is **never** touched by updates (`HYPR_EXCLUDE_DIRS=("custom")`).

Because Hyprland's Lua `hl.bind` is additive (there is no `hl.unbind`), binding a personal shortcut on top of an upstream bind would trigger both actions. Instead of disabling upstream `hyprland/keybinds.lua` entirely (which would lose all new `ii-p3drovfx` features and updates):

- **`~/.config/hypr/custom/env.lua`** runs before `hyprland/keybinds.lua` and temporarily wraps `hl.bind` to skip **only** the exact upstream shortcuts overridden in `personal_keybinds.lua` (`SUPER+Q`, `SUPER+C`, `SUPER+D`, `SUPER+K`, `SUPER+Slash`, `SUPER+SHIFT+P`, `SUPER+SHIFT+C`, `Print`, `SUPER+S`).
- **`~/.config/hypr/custom/keybinds.lua`** restores the original `hl.bind` and loads **`~/.config/hypr/custom/personal_keybinds.lua`**.
- **`ALT + Tab`** (`cycle-workspaces.sh`): `restore-dotfiles.sh` automatically sets `windowSwitcher.enable = false` in `~/.config/illogical-impulse/config.json` so `ii-p3drovfx`'s runtime Alt+Tab switcher does not conflict.
- **`~/.config/hypr/custom/input.lua`**: Holds `input.kb_layout = "de"` (natively sourced by `ii-p3drovfx`'s `hyprland.lua`).
- **Touchpad gestures**: Configured natively via `Settings -> Touchpad gestures` (`hyprland/gestures.lua`).

---

## Workflow & Maintenance

### 1. Regular System Updates
Update system packages, AUR, clean caches, and perform maintenance:
```bash
# Via alias:
update

# Or directly:
bash ~/.config/scripts/sysmaintenance.sh
```

### 2. Update & Restore Dotfiles
#### Option A: Full Update & Restore (Default)
Updates upstream `ii-p3drovfx` via `ii-p3drovfx update --hypr --keep-config` AND pulls/restores your GitHub modifications in one command:
```bash
restore-dots
# Or: update-dots
# Or: bash ~/.config/scripts/restore-dotfiles.sh
```

#### Option B: Quick Restore Only (Skip Upstream Update)
Pulls and links only your custom modifications from GitHub:
```bash
quick-dots
# Or: bash ~/.config/scripts/restore-dotfiles.sh --no-upstream
```

---

## Helpful Commands
| Command | Action |
|---|---|
| `update` | Run system maintenance (`sysmaintenance.sh`) |
| `restore-dots` / `update-dots` | Full update: update `ii-p3drovfx` upstream + pull & restore custom mods |
| `quick-dots` | Fast restore: pull & restore custom mods only (`--no-upstream`) |
| `clean-dots` | Force clean reset of local dotfiles repo to GitHub `master` (`--clean`) |
| `ii-p3drovfx doctor` | Inspect active `ii-p3drovfx` paths, helpers, and dependencies |
| `ii-p3drovfx quickshell rebuild` | Rebuild patched `quickshell-ii-git` after a Qt system upgrade |
| `fixgpu` | Kill hung LM Studio process (`killall -9 lmstudio`) |
