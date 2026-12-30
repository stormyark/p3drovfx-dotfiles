-- Upstream hyprland/execs.lua has already registered its hyprland.start hook
-- with EasyEffects filtered out via custom/env.lua. Restore the original hl.on
-- here before registering personal autostart entries.
if _G.__stormy_orig_hl_on then
    hl.on = _G.__stormy_orig_hl_on
    _G.__stormy_orig_hl_on = nil
end

-- Only personal autostart entries. hl.on is additive: this block runs
-- in addition to hyprland/execs.lua. Do NOT copy original upstream commands
-- here, otherwise services will start twice (e.g. duplicate quickshell instances,
-- multiple clipboard watchers, etc.).
hl.on("hyprland.start", function()
    hl.exec_cmd("[workspace 1] kitty")
    hl.exec_cmd("[workspace 2 silent] sleep 5 && zen-browser")
    hl.exec_cmd("sleep 6 && hyprvoice serve")
    hl.exec_cmd("sleep 8 && python3 $HOME/.config/scripts/hypr-discord-rpc.py")
end)

-- Optional machine-local autostart (kept outside dotfiles, e.g. monitor-specific commands)
local localExecs = (HOME or os.getenv("HOME") or "") .. "/.config/hypr/custom/local_execs.lua"
if is_file_exists and is_file_exists(localExecs) then
    local ok, err = pcall(dofile, localExecs)
    if not ok then
        hl.exec_cmd("notify-send 'Hyprland Lua Error' 'Failed to load custom/local_execs.lua: "
            .. tostring(err):gsub("'", "\\'") .. "' -u critical -a 'Hyprland'")
    end
end
