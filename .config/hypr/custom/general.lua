-- Only differences from hyprland/general.lua. hl.config merges nested tables
-- (e.g. hyprland/colors.lua sets only general.col.*, preserving the rest of general.lua),
-- so specifying only the modified keys is sufficient.
--
-- Touchpad gestures are managed natively by ii-p3drovfx (`hyprland/gestures.lua`
-- and Settings -> Touchpad gestures). Keyboard layout lives in `custom/input.lua`.

-- MONITOR CONFIG
-- Commented out by preference:
-- hl.monitor({
--     output = "",
--     mode = "3440x1440@100",
--     position = "3440x0",
--     scale = 1
-- })

hl.monitor({
    output = "",
    mode = "preferred",
    position = "auto",
    scale = 1
})

local homeDir = HOME or os.getenv("HOME") or ""
local shaderPath = homeDir .. "/.config/hypr/shaders/vibrance.frag"

local decorationConfig = {
    active_opacity = 0.975,
    inactive_opacity = 0.97,
    blur = {
        size = 2,
    },
    shadow = {
        render_power = 4,
    },
}

-- Hyprland's shader parser requires an absolute path rather than tilde '~'.
-- Check if the shader file exists before applying.
if is_file_exists and is_file_exists(shaderPath) then
    decorationConfig.screen_shader = shaderPath
else
    local f = io.open(shaderPath, "r")
    if f then
        io.close(f)
        decorationConfig.screen_shader = shaderPath
    end
end

hl.config({
    general = { gaps_in = 2 },
    decoration = decorationConfig,
})
