-- DMM-state hooks for TbodImmersiveHud ("Immersive HUD")
-- Provides HUD Zones + Adaptive Behavior settings and MCS_Preview_v1 opt-in.
local M = { contract = 1 }

local ZONE_MODES = {
    { value = 0, label = "Always Show" },
    { value = 1, label = "Always Hide" },
    { value = 2, label = "Adaptive" },
}

local WORLD_MARKER_MODES = {
    { value = 0, label = "Always Show" },
    { value = 1, label = "Hide Until Ping" },
}

local PING_DURATION_CHOICES = {
    { value = 2.0, label = "2.0 s" },
    { value = 4.0, label = "4.0 s" },
    { value = 6.0, label = "6.0 s" },
    { value = 8.0, label = "8.0 s" },
}

local SWITCH_CHOICES = {
    { value = 0, label = "Off" },
    { value = 1, label = "On" },
}

local function build_delay_choices()
    local list = {}
    for tenths = 10, 100, 5 do
        local v = tenths / 10.0
        list[#list + 1] = { value = v, label = string.format("%.1f s", v) }
    end
    return list
end

local function build_fade_out_choices()
    local list = {}
    for hundredths = 10, 150, 5 do
        local v = tonumber(string.format("%.2f", hundredths / 100.0))
        list[#list + 1] = { value = v, label = string.format("%.2f s", v) }
    end
    return list
end

local function build_fade_in_choices()
    local list = {}
    for hundredths = 10, 100, 5 do
        local v = tonumber(string.format("%.2f", hundredths / 100.0))
        list[#list + 1] = { value = v, label = string.format("%.2f s", v) }
        if hundredths == 20 then
            list[#list + 1] = { value = 0.22, label = "0.22 s" }
        end
    end
    return list
end

function M.menu(_context)
    return {
        storage = { file = "config.ini", section = "ImmersiveHUD" },
        preview = {},
        groups = {
            { id = "HudZones", label = "HUD Zones" },
            { id = "AdaptiveBehavior", label = "Adaptive Behavior" },
        },
        fields = {
            {
                id = "VitalsMode",
                group = "HudZones",
                label = "Vitals",
                widget = "cycler",
                default = 2,
                description = "Health, Stamina, Blood, and XP bars. Adaptive wakes on combat, weapon draw, Focus, damage, or blood feeding.",
                values = ZONE_MODES,
            },
            {
                id = "QuickslotsMode",
                group = "HudZones",
                label = "Quickslots",
                widget = "cycler",
                default = 2,
                description = "Item & active ability quickslots and buffs. Fades via opacity so D-pad shortcuts always remain responsive.",
                values = ZONE_MODES,
            },
            {
                id = "CompassMode",
                group = "HudZones",
                label = "Compass & Time",
                widget = "cycler",
                default = 2,
                description = "Top-center compass and day/night time bar. Boss bars remain 100% untouched.",
                values = ZONE_MODES,
            },
            {
                id = "QuestsMode",
                group = "HudZones",
                label = "Quests",
                widget = "cycler",
                default = 2,
                description = "Active objective tracker and its dark backdrop. Fades cleanly with zero lingering vignette.",
                values = ZONE_MODES,
            },
            {
                id = "WorldMarkers",
                group = "HudZones",
                label = "World Markers",
                widget = "cycler",
                default = 0,
                description = "3D world objective markers, 2D compass & time, and quests. Hide Until Ping keeps world markers hidden until you double-tap the DualSense touchpad (which wakes World Marker, Compass, Time & Quests).",
                values = WORLD_MARKER_MODES,
            },
            {
                id = "ObjectivePingDuration",
                group = "AdaptiveBehavior",
                label = "Objective Ping Duration",
                widget = "cycler",
                default = 4.0,
                description = "How long World Marker, Compass, Time & Quests stay visible after a DualSense touchpad double-tap.",
                values = PING_DURATION_CHOICES,
            },
            {
                id = "LinkCompassQuests",
                group = "AdaptiveBehavior",
                label = "Link Compass & Quests",
                widget = "switch",
                default = 1,
                description = "When enabled, quest updates also wake Compass & Time, and time-segment changes wake Quests.",
                values = SWITCH_CHOICES,
            },
            {
                id = "FadeOutDelay",
                group = "AdaptiveBehavior",
                label = "Fade-Out Delay",
                widget = "cycler",
                default = 4.0,
                description = "Seconds of calm exploration after an event before Adaptive HUD zones fade out.",
                values = build_delay_choices(),
            },
            {
                id = "HiddenOpacity",
                group = "AdaptiveBehavior",
                label = "Hidden Opacity",
                default = 0,
                description = "Minimum opacity kept by Always Hide and faded-out Adaptive zones (0% = fully invisible).",
                values = { min = 0, max = 50, step = 5, suffix = "%" },
            },
            {
                id = "FadeOutSpeed",
                group = "AdaptiveBehavior",
                label = "Fade-Out Speed",
                widget = "cycler",
                default = 0.45,
                description = "Duration of the smooth fade-out transition in seconds.",
                values = build_fade_out_choices(),
            },
            {
                id = "FadeInSpeed",
                group = "AdaptiveBehavior",
                label = "Fade-In Speed",
                widget = "cycler",
                default = 0.22,
                description = "Duration of the smooth fade-in transition in seconds.",
                values = build_fade_in_choices(),
            },
        },
    }
end

return M
