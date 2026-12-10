-- =============================================================================
-- Custom Keybinds Loader (ii-p3drovfx)
-- =============================================================================
-- Upstream hyprland/keybinds.lua has already been loaded with only conflicting
-- bindings filtered out via custom/env.lua. Restore the original hl.bind here
-- and load personal overrides from custom/personal_keybinds.lua.
-- =============================================================================

if _G.__stormy_orig_hl_bind then
    hl.bind = _G.__stormy_orig_hl_bind
    _G.__stormy_orig_hl_bind = nil
end

require("hyprland.lib")
require("hyprland.variables")
if is_file_exists(HOME .. "/.config/hypr/custom/variables.lua") then
    require("custom.variables")
end

if is_file_exists(HOME .. "/.config/hypr/custom/personal_keybinds.lua") then
    require("custom.personal_keybinds")
end
