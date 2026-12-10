-- =============================================================================
-- Personal Custom Keybinds & Overrides (ii-p3drovfx)
-- =============================================================================
-- All personal keybind customizations live here.
-- Loaded automatically by ~/.config/hypr/custom/keybinds.lua after upstream
-- hyprland/keybinds.lua (conflicting upstream binds are filtered in custom/env.lua).
-- =============================================================================

local qsIsAlive = "qs -c $qsConfig ipc call TEST_ALIVE"

-- -----------------------------------------------------------------------------
-- Window Management & Application Launchers
-- -----------------------------------------------------------------------------
-- Close active window (changed from SUPER+Q to SUPER+C)
hl.bind("SUPER + C", hl.dsp.window.close(), { description = "Window: Close" })

-- Reminder when accidentally pressing Alt+F4
hl.bind("ALT + F4",
    function()
        hl.exec_cmd("notify-send \"Wrong close keybind\" \"Super+C to close. Use Alt+F4 for Windows VMs\" -a Hyprland")
    end,
    { non_consuming = true })

-- Terminal (SUPER+Q in addition to SUPER+Return, SUPER+T, and CTRL+ALT+T)
hl.bind("SUPER + Q", hl.dsp.exec_cmd(terminal), { description = "App: Terminal" })

-- Hyprvoice toggle (requires hyprvoice-bin + `hyprvoice serve` in custom/execs.lua)
hl.bind("ALT + SPACE", hl.dsp.exec_cmd("hyprvoice toggle"), { description = "App: Toggle hyprvoice" })

-- Maximize window
hl.bind("ALT + RETURN", hl.dsp.window.fullscreen({ mode = "maximized", action = "toggle" }),
    { description = "Window: Maximize" })

-- -----------------------------------------------------------------------------
-- Workspaces
-- -----------------------------------------------------------------------------
-- Cycle occupied workspaces (disable ii-p3drovfx WindowSwitcher in Settings -> Windows
-- / config.json `windowSwitcher.enable = false` to avoid runtime Alt+Tab conflict)
hl.bind("ALT + Tab", hl.dsp.exec_cmd("$HOME/.config/hypr/scripts/cycle-workspaces.sh"),
    { description = "Workspace: Cycle occupied workspaces" })

-- Switch to next empty workspace
hl.bind("SUPER + D", hl.dsp.focus({ workspace = "empty" }), { description = "Workspace: Next empty workspace" })

-- Send active window to workspace with SUPER + SHIFT + Number (in addition to upstream SUPER+ALT+Number)
for i = 1, 10 do
    local numberkey = { 10, 11, 12, 13, 14, 15, 16, 17, 18, 19 }
    hl.bind("SUPER + SHIFT + code:" .. numberkey[i], function()
        hl.dispatch(hl.dsp.window.move({ workspace = workspace_in_group(i), follow = false }))
    end)
end
for i = 1, 10 do
    local numpadkey = { 87, 88, 89, 83, 84, 85, 79, 80, 81, 90 }
    hl.bind("SUPER + SHIFT + code:" .. numpadkey[i], function()
        hl.dispatch(hl.dsp.window.move({ workspace = workspace_in_group(i), follow = false }))
    end)
end

-- -----------------------------------------------------------------------------
-- Shell Utilities & Quick Toggles
-- -----------------------------------------------------------------------------
-- Cheatsheet (changed from SUPER+Slash to SUPER+K)
hl.bind("SUPER + K", hl.dsp.global("quickshell:cheatsheetToggle"), { description = "Shell: Toggle cheatsheet" })

-- Color picker (changed from SUPER+SHIFT+C to SUPER+SHIFT+P; uses ii-p3drovfx M3 picker with hyprpicker fallback)
hl.bind("SUPER + SHIFT + P", hl.dsp.global("quickshell:colorPickerLaunch"),
    { description = "Utilities: Pick color #RRGGBB >> clipboard" })
hl.bind("SUPER + SHIFT + P", hl.dsp.exec_cmd(qsIsAlive .. " || hyprpicker -a"))

-- Region screenshot (Screen snip on Print, with hyprshot fallback)
hl.bind("Print", hl.dsp.global("quickshell:regionScreenshot"), { description = "Utilities: Screen snip" })
hl.bind("Print", hl.dsp.exec_cmd(qsIsAlive .. " || pidof slurp || hyprshot --clipboard-only --mode region --silent"))

-- -----------------------------------------------------------------------------
-- Scratchpad
-- -----------------------------------------------------------------------------
-- Provided natively by ii-p3drovfx hyprland/keybinds.lua (not duplicated here to avoid double-toggle):
--   SUPER + ALT + S  -> Smart toggle active window in/out of special:special scratchpad
--   CTRL + SUPER + S -> Toggle scratchpad visibility
