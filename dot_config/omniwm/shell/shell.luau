return {
    profile = "default",
    profiles = {
        default = {
            leading = { "omniwm" },
            center = { "workspaces", "scratchpads" },
            trailing = { "system-stats" },
            workspaceBar = {
                hideInNativeFullscreen = true,
                position = "overlappingMenuBar",
                height = 28.0,
                fullWidth = false,
                reserveLayoutSpace = true,
                transparentBackground = true,
                backgroundOpacity = 0.0,
                showItemBackgrounds = true,
                showAccentHighlights = true,
                showLabels = true,
                solidBlackBackground = false,
                systemStatsButton = true,
                xOffset = 0.0,
                yOffset = 0.0,
            },
            widgets = {
                workspaces = {
                    indicator = "pills",
                    compact = false,
                    occupiedBackground = true,
                },
            },
        },
    },
}
