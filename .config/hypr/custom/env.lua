-- Only differences from hyprland/env.lua -- this file is loaded in ADDITION to,
-- not instead of, the original. Anything not specified here continues to be loaded
-- from hyprland/env.lua and remains automatically up to date.
--
-- Note: hyprland/general.lua sets input.kb_layout and is loaded afterwards;
-- the actual keyboard layout override lives in custom/input.lua.
hl.env("XKB_DEFAULT_LAYOUT", "de")

-- Selectively filter only the upstream ii-p3drovfx keybinds that are overridden
-- in custom/personal_keybinds.lua. Unlike `package.loaded["hyprland.keybinds"] = true`,
-- this keeps all new and future ii-p3drovfx keybinds (Settings, Notes, Clock, Health,
-- Tiling Assistant, Hyprland 0.57 Super-tap, qs-guard restart, etc.) automatically
-- intact while preventing double-triggers on overridden shortcuts.
if is_file_exists(HOME .. "/.config/hypr/custom/keybinds.lua") then
    local function norm_bind(k)
        return type(k) == "string" and k:upper():gsub("%s+", "") or ""
    end

    local blocked_upstream = {
        ["SUPER+Q"] = true,       -- Upstream: Close window -> Personal: Terminal
        ["SUPER+C"] = true,       -- Upstream: Code editor  -> Personal: Close window
        ["SUPER+D"] = true,       -- Upstream: Maximize     -> Personal: Next empty workspace
        ["SUPER+K"] = true,       -- Upstream: OSK          -> Personal: Cheatsheet
        ["SUPER+SLASH"] = true,   -- Upstream: Cheatsheet   -> Moved to SUPER+K
        ["SUPER+SHIFT+P"] = true, -- Upstream: Play/Pause   -> Personal: Color picker
        ["SUPER+SHIFT+C"] = true, -- Upstream: Color picker -> Moved to SUPER+SHIFT+P
        ["PRINT"] = true,         -- Upstream: Fullscreen   -> Personal: Region screenshot
        ["SUPER+S"] = true,       -- Upstream: Scratchpad   -> Keep CTRL+SUPER+S only
    }

    if not _G.__stormy_orig_hl_bind then
        _G.__stormy_orig_hl_bind = hl.bind
        hl.bind = function(keys, dispatcher, options)
            if blocked_upstream[norm_bind(keys)] then
                return
            end
            return _G.__stormy_orig_hl_bind(keys, dispatcher, options)
        end
    end
end
