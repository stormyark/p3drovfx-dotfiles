-- Personal window rules (loaded in addition to hyprland/rules.lua)

-- Allow tearing (immediate flips) for nested gamescope windows (requires general:allow_tearing = true)
hl.window_rule({ match = { class = "^(gamescope)$" }, immediate = true })

-- Keep Steam desktop notification toasts floating across all workspaces without stealing focus
hl.window_rule({
    match = { class = "^(steam)$", title = "^(notificationtoasts_.*_desktop)$" },
    float = true,
    pin = true,
    no_initial_focus = true,
    no_anim = true,
})
