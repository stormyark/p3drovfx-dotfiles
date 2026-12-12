-- Personal window rules (loaded in addition to hyprland/rules.lua)

-- Allow tearing (immediate flips) for nested gamescope windows (requires general:allow_tearing = true)
hl.window_rule({ match = { class = "^(gamescope)$" }, immediate = true })
