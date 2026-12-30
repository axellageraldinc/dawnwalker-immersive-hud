-- TbodImmersiveHud: Crash-safe, event-driven ModCore-native Immersive HUD
-- Zero LoopAsync touching UObjects, zero FindFirstOf/FindAllOf polling.

local MOD_NAME = "[TbodImmersiveHud]"

local function resolve_mod_dir()
    local ok, src = pcall(function() return debug.getinfo(1, "S").source end)
    if ok and type(src) == "string" then
        local path = src:gsub("^@", "")
        local dir = path:match("^(.*)[/\\]Scripts[/\\][^/\\]+$")
        if dir and #dir > 0 then
            return dir .. "/"
        end
    end
    return "ue4ss/Mods/TbodImmersiveHud/"
end

local MOD_DIR = resolve_mod_dir()
local INI_CONFIG_PATH = MOD_DIR .. "config.ini"
local ASSETS_DIR = MOD_DIR .. "assets/"
local TP_COMMANDS_PATH = (MOD_DIR:gsub("TbodImmersiveHud[/\\]?$", "")) .. "TbodDsConfigurer/tp_commands.log"
local SCRIPTS_DIR = (function()
    local ok, src = pcall(function() return debug.getinfo(1, "S").source end)
    if ok and type(src) == "string" then
        return src:gsub("^@", ""):match("^(.*)[/\\][^/\\]+$")
    end
    return nil
end)()

if SCRIPTS_DIR then
    package.path = SCRIPTS_DIR .. "/vendor/?.lua;" .. package.path
end

-- ============================================================================
-- Configuration (DMM owns config.ini exclusively; main.lua only reads on boot)
-- ============================================================================

local MODE_ALWAYS_SHOW = 0
local MODE_ALWAYS_HIDE = 1
local MODE_ADAPTIVE    = 2

local WORLD_MARKERS_SHOW = 0
local WORLD_MARKERS_PING = 1

local cfg = {
    VitalsMode            = MODE_ADAPTIVE,
    QuickslotsMode        = MODE_ADAPTIVE,
    CompassMode           = MODE_ADAPTIVE,
    QuestsMode            = MODE_ADAPTIVE,
    WorldMarkers          = WORLD_MARKERS_SHOW,
    LinkCompassQuests     = 1,
    FadeOutDelay          = 4.0,
    ObjectivePingDuration = 4.0,
    HiddenOpacity         = 0,
    FadeOutSpeed          = 0.45,
    FadeInSpeed           = 0.22,
}

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function apply_config_table(values)
    if type(values) ~= "table" then return end
    if values.VitalsMode ~= nil then cfg.VitalsMode = math.floor(clamp(tonumber(values.VitalsMode) or 2, 0, 2)) end
    if values.QuickslotsMode ~= nil then cfg.QuickslotsMode = math.floor(clamp(tonumber(values.QuickslotsMode) or 2, 0, 2)) end
    if values.CompassMode ~= nil then cfg.CompassMode = math.floor(clamp(tonumber(values.CompassMode) or 2, 0, 2)) end
    if values.QuestsMode ~= nil then cfg.QuestsMode = math.floor(clamp(tonumber(values.QuestsMode) or 2, 0, 2)) end
    if values.WorldMarkers ~= nil then cfg.WorldMarkers = math.floor(clamp(tonumber(values.WorldMarkers) or 0, 0, 1)) end
    if values.LinkCompassQuests ~= nil then
        cfg.LinkCompassQuests = (tonumber(values.LinkCompassQuests) or 1) ~= 0 and 1 or 0
    end
    if values.FadeOutDelay ~= nil then cfg.FadeOutDelay = clamp(tonumber(values.FadeOutDelay) or 4.0, 1.0, 10.0) end
    if values.ObjectivePingDuration ~= nil then cfg.ObjectivePingDuration = clamp(tonumber(values.ObjectivePingDuration) or 4.0, 2.0, 8.0) end
    if values.HiddenOpacity ~= nil then cfg.HiddenOpacity = clamp(tonumber(values.HiddenOpacity) or 0, 0, 50) end
    if values.FadeOutSpeed ~= nil then cfg.FadeOutSpeed = clamp(tonumber(values.FadeOutSpeed) or 0.45, 0.1, 1.5) end
    if values.FadeInSpeed ~= nil then cfg.FadeInSpeed = clamp(tonumber(values.FadeInSpeed) or 0.22, 0.1, 1.0) end
end

local function read_config_ini()
    local f = io.open(INI_CONFIG_PATH, "r")
    if not f then return end
    local values = {}
    local in_section = false
    for line in f:lines() do
        local sec = line:match("^%s*%[([^%]]+)%]%s*$")
        if sec then
            in_section = (sec == "ImmersiveHUD")
        elseif in_section then
            local k, v = line:match("^%s*([%w_]+)%s*=%s*([^;%r%n]+)")
            if k and v then
                v = v:match("^%s*(.-)%s*$")
                values[k] = tonumber(v) or v
            end
        end
    end
    f:close()
    apply_config_table(values)
end

pcall(read_config_ini)

-- ============================================================================
-- Weak Handle Helpers (UE4SSLuaEventBridge.lifetimes.weak)
-- ============================================================================

local function get_lifetimes()
    local bridge = rawget(_G, "UE4SSLuaEventBridge")
    if type(bridge) == "table" and type(bridge.lifetimes) == "table"
        and type(bridge.lifetimes.weak) == "function" then
        return bridge.lifetimes
    end
    return nil
end

local function make_weak(obj)
    if obj == nil then return nil end
    local lt = get_lifetimes()
    if lt then
        local ok, handle = pcall(lt.weak, obj)
        if ok and handle then return handle end
        return nil
    end
    -- Fallback only if EventBridge is absent in local test harness
    local ok, valid = pcall(function() return obj:IsValid() end)
    if ok and valid then
        return {
            get = function()
                local ok2, v2 = pcall(function() return obj:IsValid() end)
                return (ok2 and v2) and obj or nil
            end,
            release = function() end,
        }
    end
    return nil
end

local function weak_get(handle)
    if not handle then return nil end
    local ok, obj = pcall(function() return handle:get() end)
    if ok then return obj end
    return nil
end

local function weak_release(handle)
    if not handle then return end
    pcall(function() handle:release() end)
end

local function unwrap_param(p)
    if p == nil then return nil end
    local ok, val = pcall(function() return p:get() end)
    if ok and val ~= nil then return val end
    return p
end

-- ============================================================================
-- ModCore Menu Contributions & Live Settings Subscription
-- ============================================================================

local evaluate_all_zones -- forward declaration

pcall(function()
    local Settings = require("settings_api")
    Settings.subscribe("TbodImmersiveHud", function(event)
        local values = event and event.values
        if type(values) ~= "table" then return end
        apply_config_table(values)
        if evaluate_all_zones then
            pcall(ExecuteInGameThread, function() evaluate_all_zones(true) end)
        end
    end)
    print(MOD_NAME .. " Subscribed to ModCore Settings (TbodImmersiveHud)\n")
end)

local pub_ok, pub_err = pcall(function()
    local mod_ref = rawget(_G, "ModRef")
    if not mod_ref then
        print(MOD_NAME .. " ModRef unavailable; skipping menu_contributions publish\n")
        return
    end
    local mod_root = MOD_DIR:gsub("[/\\]+$", "")
    local cache_dir = mod_root .. "/cache"
    pcall(function() os.execute('mkdir -p "' .. cache_dir .. '"') end)

    local hooks_path = (SCRIPTS_DIR and (SCRIPTS_DIR:gsub("[/\\]+$", "") .. "/dmm_hooks.lua"))
        or (mod_root .. "/Scripts/dmm_hooks.lua")

    local Menu = require("menu_contributions")
    local pages = Menu.publisher(mod_ref, { id = "TbodImmersiveHud", directory = cache_dir })
    pages:publish({
        pages = {
            {
                id = "TbodImmersiveHud",
                name = "Immersive HUD",
                attach = "TbodImmersiveHud",
                configDirectory = mod_root,
                hooks = hooks_path,
            },
        },
    })
    print(MOD_NAME .. " Published menu_contributions hooks page: " .. hooks_path .. "\n")
end)
if not pub_ok then
    print(MOD_NAME .. " menu_contributions ERROR: " .. tostring(pub_err) .. "\n")
end

-- ============================================================================
-- Live Right-Panel Preview (MCS_Preview_v1 — Image-Only, Zero TextBlocks)
-- ============================================================================

local preview = {
    hostWeak = nil,
    bgWeak = nil,
    rootBoxes = {},   -- zone -> weak SizeBox
    zoneImages = {},  -- zone -> weak Image
    textures = {},    -- zone -> weak UTexture2D
    openPage = nil,
    lastStateRev = -1,
    lastValuesRev = -1,
    values = {},
    focus = "",
}

local PREVIEW_SPECS = {
    {
        zone = "vitals",
        fieldId = "VitalsMode",
        file = "preview_vitals.png",
        w = 440, h = 192,
        hAlign = 1, vAlign = 3, -- Left, Bottom
        padding = { Left = 28, Top = 0, Right = 0, Bottom = 24 },
    },
    {
        zone = "quickslots",
        fieldId = "QuickslotsMode",
        file = "preview_quickslots.png",
        w = 440, h = 224,
        hAlign = 3, vAlign = 3, -- Right, Bottom
        padding = { Left = 0, Top = 0, Right = 24, Bottom = 20 },
    },
    {
        zone = "compass",
        fieldId = "CompassMode",
        file = "preview_compass.png",
        w = 760, h = 120,
        hAlign = 2, vAlign = 1, -- Center, Top
        padding = { Left = 0, Top = 18, Right = 0, Bottom = 0 },
    },
    {
        zone = "quests",
        fieldId = "QuestsMode",
        file = "preview_quests.png",
        w = 360, h = 122,
        hAlign = 3, vAlign = 1, -- Right, Top
        padding = { Left = 0, Top = 22, Right = 20, Bottom = 0 },
    },
}

local function parse_preview_values(text)
    local out = {}
    if type(text) ~= "string" then return out end
    local first_nl = text:find("\n", 1, true)
    local body = first_nl and text:sub(first_nl + 1) or text
    for line in body:gmatch("[^\n]+") do
        local k, v = line:match("^([^=]+)=(.*)$")
        if k then
            out[k] = tonumber(v) or v
        end
    end
    return out
end

local function clear_preview_widgets()
    for _, boxWeak in pairs(preview.rootBoxes) do
        local box = weak_get(boxWeak)
        if box then pcall(function() box:RemoveFromParent() end) end
        weak_release(boxWeak)
    end
    for _, imgWeak in pairs(preview.zoneImages) do
        weak_release(imgWeak)
    end
    local bg = weak_get(preview.bgWeak)
    if bg then pcall(function() bg:RemoveFromParent() end) end
    weak_release(preview.bgWeak)
    weak_release(preview.hostWeak)

    preview.rootBoxes = {}
    preview.zoneImages = {}
    preview.bgWeak = nil
    preview.hostWeak = nil
end

local pcWeak = nil

local function resolve_preview_context(host)
    local pc = weak_get(pcWeak)
    if pc then return pc end
    local ok, found = pcall(FindFirstOf, "PlayerController")
    if ok and found and found:IsValid() then
        pcWeak = make_weak(found)
        return found
    end
    return host
end

local function load_preview_texture(zone, filename, contextObj)
    local cached = weak_get(preview.textures[zone])
    if cached then return cached end

    local okLib, lib = pcall(StaticFindObject, "/Script/Engine.Default__KismetRenderingLibrary")
    if not (okLib and lib and lib:IsValid()) then return nil end

    local ctx = resolve_preview_context(contextObj)
    local normAssets = (ASSETS_DIR .. filename):gsub("\\", "/")
    local candidates = {
        normAssets,
        ASSETS_DIR .. filename,
        "ue4ss/Mods/TbodImmersiveHud/assets/" .. filename,
        "Mods/TbodImmersiveHud/assets/" .. filename,
    }
    for _, path in ipairs(candidates) do
        local ok, tex = pcall(function() return lib:ImportFileAsTexture2D(ctx, path) end)
        if ok and tex and tex:IsValid() then
            preview.textures[zone] = make_weak(tex)
            return tex
        end
    end
    return nil
end

local function update_preview_opacities()
    local vals = preview.values
    local hiddenPct = tonumber(vals.HiddenOpacity)
    if hiddenPct == nil then hiddenPct = cfg.HiddenOpacity end
    local hiddenAlpha = clamp(hiddenPct / 100.0, 0.0, 0.5)
    local focus = preview.focus or ""

    for _, spec in ipairs(PREVIEW_SPECS) do
        local img = weak_get(preview.zoneImages[spec.zone])
        if img then
            local mode = tonumber(vals[spec.fieldId])
            if mode == nil then mode = cfg[spec.fieldId] or MODE_ADAPTIVE end
            local alpha
            if mode == MODE_ALWAYS_HIDE then
                alpha = 0.0
            elseif mode == MODE_ALWAYS_SHOW then
                alpha = 1.0
            else
                -- Adaptive: shown at 100% on preview (or previews HiddenOpacity when that slider is focused)
                if focus == "HiddenOpacity" then
                    alpha = hiddenAlpha
                else
                    alpha = 1.0
                end
            end
            pcall(function() img:SetRenderOpacity(alpha) end)
        end
    end
end

local function same_uobj(a, b)
    if not (a and b) then return false end
    local okA, validA = pcall(function() return a:IsValid() == true end)
    local okB, validB = pcall(function() return b:IsValid() == true end)
    if not (okA and validA and okB and validB) then return false end
    local okAddrA, addrA = pcall(function() return a:GetAddress() end)
    local okAddrB, addrB = pcall(function() return b:GetAddress() end)
    if okAddrA and okAddrB and addrA and addrB and addrA ~= 0 then
        return addrA == addrB
    end
    return a == b
end

local function hide_preview_chrome(host)
    if not host then return end
    pcall(function()
        if not host:IsValid() then return end
        local screen = host:GetParent()
        local scale = screen and screen:IsValid() and screen:GetParent() or nil
        local frame = scale and scale:IsValid() and scale:GetParent() or nil
        local previewBox = frame and frame:IsValid() and frame:GetParent() or nil
        local stack = previewBox and previewBox:IsValid() and previewBox:GetParent() or nil

        -- Keep preview area plain pure black (collapse screenFill/background/blur on frame, NEVER scale!)
        if frame and frame:IsValid() and scale and scale:IsValid() then
            local count = frame:GetChildrenCount()
            for i = 0, count - 1 do
                local child = frame:GetChildAt(i)
                if child and child:IsValid() and not same_uobj(child, scale) then
                    pcall(function() child:SetVisibility(1) end)
                end
            end
        end

        -- Hide Background and Sound footer button SizeBoxes on stack (NEVER previewBox!)
        if stack and stack:IsValid() and previewBox and previewBox:IsValid() then
            local count = stack:GetChildrenCount()
            for i = 0, count - 1 do
                local child = stack:GetChildAt(i)
                if child and child:IsValid() and not same_uobj(child, previewBox) then
                    local okName, clsName = pcall(function() return child:GetClass():GetFName():ToString() end)
                    if okName and clsName == "SizeBox" then
                        pcall(function() child:SetVisibility(1) end)
                    end
                end
            end
        end
    end)
end

local function build_preview_widgets(host)
    clear_preview_widgets()
    preview.hostWeak = make_weak(host)
    if not preview.hostWeak then return end

    hide_preview_chrome(host)

    local outer = nil
    pcall(function() outer = host:GetOuter() end)
    if not outer then return end

    local okImgCls, imgCls = pcall(StaticFindObject, "/Script/UMG.Image")
    local okBoxCls, boxCls = pcall(StaticFindObject, "/Script/UMG.SizeBox")
    if not (okImgCls and imgCls and imgCls:IsValid() and okBoxCls and boxCls and boxCls:IsValid()) then
        return
    end

    -- 1. Pure black #000000 background fill (Image only, zero TextBlocks)
    local okBg, bg = pcall(StaticConstructObject, imgCls, outer)
    if okBg and bg and bg:IsValid() then
        pcall(function()
            bg:SetColorAndOpacity({ R = 0.0, G = 0.0, B = 0.0, A = 1.0 })
            local slot = host:AddChildToOverlay(bg)
            if slot then
                slot:SetHorizontalAlignment(0)
                slot:SetVerticalAlignment(0)
            end
        end)
        preview.bgWeak = make_weak(bg)
    end

    -- 2. Four real HUD crop Images at their real screen positions
    local loadedTex = 0
    for _, spec in ipairs(PREVIEW_SPECS) do
        local okBox, sizeBox = pcall(StaticConstructObject, boxCls, outer)
        local okIm, img = pcall(StaticConstructObject, imgCls, outer)
        if okBox and sizeBox and sizeBox:IsValid() and okIm and img and img:IsValid() then
            pcall(function()
                sizeBox:SetWidthOverride(spec.w)
                sizeBox:SetHeightOverride(spec.h)
                sizeBox:SetContent(img)
                local tex = load_preview_texture(spec.zone, spec.file, host)
                if tex then
                    loadedTex = loadedTex + 1
                    img:SetBrushFromTexture(tex, false)
                else
                    img:SetColorAndOpacity({ R = 0.0, G = 0.0, B = 0.0, A = 0.0 })
                end
                local slot = host:AddChildToOverlay(sizeBox)
                if slot then
                    slot:SetHorizontalAlignment(spec.hAlign)
                    slot:SetVerticalAlignment(spec.vAlign)
                    slot:SetPadding(spec.padding)
                end
            end)
            preview.rootBoxes[spec.zone] = make_weak(sizeBox)
            preview.zoneImages[spec.zone] = make_weak(img)
        end
    end

    print(MOD_NAME .. " Preview mounted: textures=" .. tostring(loadedTex) .. "/4\n")
    update_preview_opacities()
end

local function sync_preview()
    local mod_ref = rawget(_G, "ModRef")
    if not mod_ref then return end

    pcall(function()
        local stateStr = mod_ref:GetSharedVariable("MCS.Preview.v1.state") or ""
        local rev, state, pageId = stateStr:match("^(%d+)%s+(%S+)%s+(%S+)$")
        rev = tonumber(rev) or 0

        if pageId ~= "TbodImmersiveHud" then
            if preview.openPage == "TbodImmersiveHud" then
                preview.openPage = nil
                clear_preview_widgets()
            end
            return
        end

        if state == "closed" then
            if preview.openPage == "TbodImmersiveHud" then
                preview.openPage = nil
                clear_preview_widgets()
            end
            return
        end

        local focus = mod_ref:GetSharedVariable("MCS.Preview.v1.focus") or ""
        local focusChanged = (focus ~= preview.focus)
        preview.focus = focus

        local valuesStr = mod_ref:GetSharedVariable("MCS.Preview.v1.values") or ""
        local vRev = tonumber(valuesStr:match("^(%d+)\n")) or 0
        local valuesChanged = (vRev ~= preview.lastValuesRev)
        if valuesChanged then
            preview.lastValuesRev = vRev
            preview.values = parse_preview_values(valuesStr)
        end

        if state == "open" then
            local host = mod_ref:GetSharedVariable("MCS.Preview.v1.host")
            local okHost, hostValid = pcall(function() return host ~= nil and host:IsValid() == true end)
            if not (okHost and hostValid) then return end
            local currentHost = weak_get(preview.hostWeak)
            if preview.openPage ~= "TbodImmersiveHud" or not currentHost or not same_uobj(currentHost, host) then
                preview.openPage = "TbodImmersiveHud"
                preview.lastStateRev = rev
                build_preview_widgets(host)
            elseif focusChanged or valuesChanged or rev ~= preview.lastStateRev then
                preview.lastStateRev = rev
                hide_preview_chrome(currentHost)
                update_preview_opacities()
            end
        end
    end)
end

-- Preview state is polled every 120ms by start_lightweight_monitor() while paused or in menus,
-- avoiding cross-state RegisterConsoleCommandHandler("MCS_Preview_v1") re-entrancy inside ProcessConsoleExec.

-- ============================================================================
-- Crash-Safe Event-Driven HUD Engine
-- ============================================================================

local hudEpoch = 0
local hudWeak = nil
local hudTimerWeak = nil
local statBarWeak = nil

local inGameplayPawn = false
local isGamePaused = false
local inCombat = false
local weaponDrawn = false
local inFocusMode = false
local hardLockOn = false

local lastTimerSeg = nil
local lastTimerDay = nil
local lastTimerProg = nil
local lastStatProg = nil

local zones = {
    vitals     = { widgets = {}, alpha = 1.0, target = 1.0, wakeUntil = 0 },
    quickslots = { widgets = {}, alpha = 1.0, target = 1.0, wakeUntil = 0 },
    compass    = { widgets = {}, alpha = 1.0, target = 1.0, wakeUntil = 0 },
    quests     = { widgets = {}, alpha = 1.0, target = 1.0, wakeUntil = 0 },
}

local spatial = {
    methodHostWeak = nil,
    methodHostLabel = nil,
    containerWeak = nil,
    compassContainerWeak = nil,
    compassWidgetWeak = nil,
    ancestorWeaks = {},
    extraWidgets = {},
    alpha = 1.0,
    target = 1.0,
    pingUntil = 0,
    lastAppliedShown = nil,
    loggedEnableResult = false,
    loggedDisableResult = false,
    loggedPingDiag = false,
    resolvedDesc = "none",
}

local tpLogState = {
    initialized = false,
    offset = 0,
    loggedOpen = false,
}

local fadeRunning = false
local wakeTimerEpoch = 0
local monitorRunning = false

local function clear_hud_refs()
    hudEpoch = hudEpoch + 1
    for _, z in pairs(zones) do
        for _, w in ipairs(z.widgets) do
            weak_release(w)
        end
        z.widgets = {}
        if z.promptWidgets then
            for _, pw in ipairs(z.promptWidgets) do
                weak_release(pw)
            end
            z.promptWidgets = {}
        end
    end
    weak_release(hudTimerWeak); hudTimerWeak = nil
    weak_release(statBarWeak);  statBarWeak = nil
    weak_release(hudWeak);      hudWeak = nil
    weak_release(spatial.methodHostWeak); spatial.methodHostWeak = nil
    spatial.methodHostLabel = nil
    weak_release(spatial.containerWeak);  spatial.containerWeak = nil
    weak_release(spatial.compassContainerWeak); spatial.compassContainerWeak = nil
    weak_release(spatial.compassWidgetWeak);    spatial.compassWidgetWeak = nil
    for _, aw in ipairs(spatial.ancestorWeaks) do
        weak_release(aw)
    end
    spatial.ancestorWeaks = {}
    for _, sw in ipairs(spatial.extraWidgets) do
        weak_release(sw)
    end
    spatial.extraWidgets = {}
    spatial.lastAppliedShown = nil
    spatial.loggedEnableResult = false
    spatial.loggedDisableResult = false
    spatial.loggedPingDiag = false
    spatial.resolvedDesc = "none"
    spatial.pingUntil = 0
    lastTimerSeg, lastTimerDay, lastTimerProg, lastStatProg = nil, nil, nil, nil
    fadeRunning = false
    wakeTimerEpoch = wakeTimerEpoch + 1
end

local function add_zone_widget(zoneName, obj)
    if not obj then return end
    local ok, valid = pcall(function() return obj:IsValid() end)
    if not (ok and valid) then return end
    local w = make_weak(obj)
    if w then
        local list = zones[zoneName].widgets
        list[#list + 1] = w
    end
end

local function apply_zone_alpha(zoneName, alpha)
    local z = zones[zoneName]
    z.alpha = alpha
    local hideScale = (zoneName == "quickslots" and cfg.QuickslotsMode == MODE_ALWAYS_HIDE and inGameplayPawn and not isGamePaused)
    for _, wHandle in ipairs(z.widgets) do
        local widget = weak_get(wHandle)
        if widget then
            pcall(function() widget:SetRenderOpacity(alpha) end)
        end
    end
    if zoneName == "quickslots" and z.promptWidgets then
        local sc = hideScale and { X = 0.0, Y = 0.0 } or { X = 1.0, Y = 1.0 }
        for _, pHandle in ipairs(z.promptWidgets) do
            local pw = weak_get(pHandle)
            if pw then
                pcall(function() pw:SetRenderScale(sc) end)
            end
        end
    end
end

local function get_zone_mode(zoneName)
    if zoneName == "vitals" then return cfg.VitalsMode
    elseif zoneName == "quickslots" then return cfg.QuickslotsMode
    elseif zoneName == "compass" then return cfg.CompassMode
    elseif zoneName == "quests" then return cfg.QuestsMode
    end
    return MODE_ADAPTIVE
end

local function is_zone_held(zoneName)
    local activeCombatOrFocus = inCombat or weaponDrawn or inFocusMode or hardLockOn
    if not activeCombatOrFocus then return false end
    return zoneName == "vitals" or zoneName == "quickslots" or zoneName == "compass" or zoneName == "quests"
end

local function compute_zone_target(zoneName, now)
    if not inGameplayPawn or isGamePaused then
        return 1.0
    end
    local mode = get_zone_mode(zoneName)
    if mode == MODE_ALWAYS_SHOW then
        return 1.0
    elseif mode == MODE_ALWAYS_HIDE then
        return 0.0
    end
    -- Adaptive
    if is_zone_held(zoneName) or now < zones[zoneName].wakeUntil then
        return 1.0
    end
    if (zoneName == "compass" or zoneName == "quests") and cfg.WorldMarkers == WORLD_MARKERS_PING and now < spatial.pingUntil then
        return 1.0
    end
    return clamp(cfg.HiddenOpacity / 100.0, 0.0, 0.5)
end

local VIS_VISIBLE = 0
local VIS_COLLAPSED = 1
local VIS_HIDDEN = 2
local VIS_SELF_HIT_TEST_INVISIBLE = 4

local function read_widget_visibility(widget)
    local ok, val = pcall(function() return widget:GetVisibility() end)
    if ok and type(val) == "number" then return val end
    local ok2, val2 = pcall(function() return widget.Visibility end)
    if ok2 and type(val2) == "number" then return val2 end
    return nil
end

local function ensure_widget_visible(widget)
    if not widget then return end
    local vis = read_widget_visibility(widget)
    if vis == VIS_COLLAPSED or vis == VIS_HIDDEN then
        pcall(function() widget:SetVisibility(VIS_SELF_HIT_TEST_INVISIBLE) end)
    end
end

local function compute_spatial_target(now)
    if not inGameplayPawn or isGamePaused then
        return 1.0
    end
    if cfg.WorldMarkers ~= WORLD_MARKERS_PING then
        return 1.0
    end
    if inFocusMode or now < spatial.pingUntil then
        return 1.0
    end
    return 0.0
end

local function apply_spatial_alpha(alpha, forceMethod)
    spatial.alpha = alpha
    local hasWidget = false
    local wantShown = (alpha > 0.005) or (spatial.target > 0.5)
    local hideViaPing = (cfg.WorldMarkers == WORLD_MARKERS_PING and inGameplayPawn and not isGamePaused and not wantShown and alpha <= 0.005)

    local container = weak_get(spatial.containerWeak)
    if container then
        hasWidget = true
        pcall(function() container:SetRenderOpacity(alpha) end)
        if alpha > 0.005 then
            ensure_widget_visible(container)
            pcall(function()
                if container.GetChildrenCount and container.GetChildAt then
                    local n = container:GetChildrenCount()
                    for i = 0, n - 1 do
                        local child = container:GetChildAt(i)
                        if child and child:IsValid() then
                            ensure_widget_visible(child)
                            pcall(function() child:SetRenderOpacity(1.0) end)
                        end
                    end
                end
            end)
        elseif hideViaPing then
            pcall(function() container:SetVisibility(VIS_COLLAPSED) end)
        end
    end

    if alpha > 0.005 then
        for _, awHandle in ipairs(spatial.ancestorWeaks) do
            local aw = weak_get(awHandle)
            if aw then
                ensure_widget_visible(aw)
                pcall(function() aw:SetRenderOpacity(1.0) end)
            end
        end
    end

    for _, swHandle in ipairs(spatial.extraWidgets) do
        local sw = weak_get(swHandle)
        if sw then
            hasWidget = true
            pcall(function() sw:SetRenderOpacity(alpha) end)
            if alpha > 0.005 then
                ensure_widget_visible(sw)
            end
        end
    end

    local host = weak_get(spatial.methodHostWeak)
    if host then
        local methodShown = hasWidget and (alpha > 0.005) or (spatial.target > 0.5)
        if forceMethod or spatial.lastAppliedShown ~= methodShown then
            spatial.lastAppliedShown = methodShown
            if methodShown then
                local ok, err = pcall(function() host:EnableSpatialMappins() end)
                if not spatial.loggedEnableResult or not ok then
                    spatial.loggedEnableResult = true
                    print(string.format("%s SpatialMappins EnableSpatialMappins() on %s -> ok=%s err=%s\n",
                        MOD_NAME, tostring(spatial.methodHostLabel), tostring(ok), tostring(err)))
                end
            else
                local ok, err = pcall(function() host:DisableSpatialMappins() end)
                if not spatial.loggedDisableResult or not ok then
                    spatial.loggedDisableResult = true
                    print(string.format("%s SpatialMappins DisableSpatialMappins() on %s -> ok=%s err=%s\n",
                        MOD_NAME, tostring(spatial.methodHostLabel), tostring(ok), tostring(err)))
                end
            end
        end
    end
end

local function read_widget_opacity(widget)
    local ok, val = pcall(function() return widget:GetRenderOpacity() end)
    if ok and type(val) == "number" then return val end
    local ok2, val2 = pcall(function() return widget.RenderOpacity end)
    if ok2 and type(val2) == "number" then return val2 end
    return nil
end

local function enforce_always_hide()
    if not weak_get(hudWeak) then return end
    if not inGameplayPawn or isGamePaused then return end
    local now = os.clock()
    for zoneName, z in pairs(zones) do
        if get_zone_mode(zoneName) == MODE_ALWAYS_HIDE then
            local tgt = compute_zone_target(zoneName, now)
            z.target = tgt
            z.alpha = tgt
            for _, wHandle in ipairs(z.widgets) do
                local widget = weak_get(wHandle)
                if widget then
                    local live = read_widget_opacity(widget)
                    if live == nil or math.abs(live - tgt) > 0.005 then
                        pcall(function() widget:SetRenderOpacity(tgt) end)
                    end
                end
            end
            if zoneName == "quickslots" and z.promptWidgets then
                for _, pHandle in ipairs(z.promptWidgets) do
                    local pw = weak_get(pHandle)
                    if pw then
                        pcall(function() pw:SetRenderScale({ X = 0.0, Y = 0.0 }) end)
                    end
                end
            end
        end
    end
end

local function schedule_always_hide_reassert()
    local myEpoch = hudEpoch
    local function reassert()
        if myEpoch ~= hudEpoch then return end
        enforce_always_hide()
        if cfg.WorldMarkers == WORLD_MARKERS_PING and not fadeRunning then
            local spTgt = compute_spatial_target(os.clock())
            if math.abs(spatial.alpha - spTgt) <= 0.005 then
                apply_spatial_alpha(spTgt, true)
            end
        end
    end
    ExecuteInGameThreadWithDelay(30, reassert)
    ExecuteInGameThreadWithDelay(200, reassert)
end

local function schedule_next_wake_check(now)
    local soonest = nil
    for zoneName, z in pairs(zones) do
        if get_zone_mode(zoneName) == MODE_ADAPTIVE and not is_zone_held(zoneName) and z.wakeUntil > now then
            if not soonest or z.wakeUntil < soonest then
                soonest = z.wakeUntil
            end
        end
    end
    if cfg.WorldMarkers == WORLD_MARKERS_PING and spatial.pingUntil > now then
        if not soonest or spatial.pingUntil < soonest then
            soonest = spatial.pingUntil
        end
    end
    if not soonest then return end
    wakeTimerEpoch = wakeTimerEpoch + 1
    local myWakeEpoch = wakeTimerEpoch
    local myHudEpoch = hudEpoch
    local delayMs = math.max(50, math.floor((soonest - now) * 1000) + 25)
    ExecuteInGameThreadWithDelay(delayMs, function()
        if myHudEpoch ~= hudEpoch or myWakeEpoch ~= wakeTimerEpoch then return end
        evaluate_all_zones(false)
    end)
end

local function step_fade_driver(myEpoch, prevClock)
    if myEpoch ~= hudEpoch then
        fadeRunning = false
        return
    end
    local now = os.clock()
    local dt = clamp(now - prevClock, 0.001, 0.1)
    local anyMoving = false

    for zoneName, z in pairs(zones) do
        local tgt = compute_zone_target(zoneName, now)
        z.target = tgt
        local diff = tgt - z.alpha
        if math.abs(diff) <= 0.005 then
            if z.alpha ~= tgt then
                apply_zone_alpha(zoneName, tgt)
            end
        else
            anyMoving = true
            local dur = (diff > 0) and cfg.FadeInSpeed or cfg.FadeOutSpeed
            local step = dt / math.max(0.05, dur)
            local nextAlpha
            if diff > 0 then
                nextAlpha = math.min(tgt, z.alpha + step)
            else
                nextAlpha = math.max(tgt, z.alpha - step)
            end
            apply_zone_alpha(zoneName, nextAlpha)
        end
    end

    local spTgt = compute_spatial_target(now)
    spatial.target = spTgt
    local spDiff = spTgt - spatial.alpha
    if math.abs(spDiff) <= 0.005 then
        if spatial.alpha ~= spTgt then
            apply_spatial_alpha(spTgt, false)
        end
    else
        anyMoving = true
        local dur = (spDiff > 0) and cfg.FadeInSpeed or cfg.FadeOutSpeed
        local step = dt / math.max(0.05, dur)
        local nextAlpha = (spDiff > 0) and math.min(spTgt, spatial.alpha + step) or math.max(spTgt, spatial.alpha - step)
        apply_spatial_alpha(nextAlpha, false)
    end

    if anyMoving then
        ExecuteInGameThreadWithDelay(16, function()
            step_fade_driver(myEpoch, now)
        end)
    else
        fadeRunning = false
        schedule_next_wake_check(now)
    end
end

evaluate_all_zones = function(immediate)
    if not weak_get(hudWeak) then return end
    local now = os.clock()
    local anyNeedsFade = false
    for zoneName, z in pairs(zones) do
        local tgt = compute_zone_target(zoneName, now)
        z.target = tgt
        if immediate then
            apply_zone_alpha(zoneName, tgt)
        elseif math.abs(tgt - z.alpha) > 0.005 then
            anyNeedsFade = true
        end
    end

    local spTgt = compute_spatial_target(now)
    spatial.target = spTgt
    if immediate then
        apply_spatial_alpha(spTgt, true)
    elseif math.abs(spTgt - spatial.alpha) > 0.005 then
        anyNeedsFade = true
    end

    if immediate then
        fadeRunning = false
        schedule_next_wake_check(now)
        return
    end

    if anyNeedsFade and not fadeRunning then
        fadeRunning = true
        local myEpoch = hudEpoch
        ExecuteInGameThreadWithDelay(16, function()
            step_fade_driver(myEpoch, now)
        end)
    elseif not anyNeedsFade then
        schedule_next_wake_check(now)
    end
end

local function wake_zone(zoneName, durationSec)
    if not weak_get(hudWeak) then return end
    if get_zone_mode(zoneName) ~= MODE_ADAPTIVE then return end
    local now = os.clock()
    local dur = durationSec or cfg.FadeOutDelay
    local newUntil = now + dur
    if newUntil > zones[zoneName].wakeUntil then
        zones[zoneName].wakeUntil = newUntil
    end
    evaluate_all_zones(false)
end

local function wake_zones(list, durationSec)
    for _, name in ipairs(list) do
        wake_zone(name, durationSec)
    end
end

local function trigger_objective_ping()
    if not weak_get(hudWeak) then return end
    if not inGameplayPawn or isGamePaused then return end
    if cfg.WorldMarkers ~= WORLD_MARKERS_PING then return end
    spatial.pingUntil = os.clock() + cfg.ObjectivePingDuration
    -- Wake Exploration set (compass/time + quests) without waking vitals or quickslots
    wake_zones({ "compass", "quests" }, cfg.ObjectivePingDuration)
    print(string.format("%s Objective ping triggered (duration=%.1fs)\n", MOD_NAME, cfg.ObjectivePingDuration))
    if not spatial.loggedPingDiag then
        spatial.loggedPingDiag = true
        local sp = weak_get(spatial.containerWeak)
        local cw = weak_get(spatial.compassWidgetWeak)
        local cc = weak_get(spatial.compassContainerWeak)
        local spVis, spOp, spCnt, c0Vis, c0Op = "nil", "nil", -1, "nil", "nil"
        if sp then
            spVis = tostring(read_widget_visibility(sp))
            local o = read_widget_opacity(sp); spOp = o and string.format("%.2f", o) or "nil"
            pcall(function()
                if sp.GetChildrenCount then
                    spCnt = sp:GetChildrenCount()
                    if spCnt > 0 and sp.GetChildAt then
                        local c0 = sp:GetChildAt(0)
                        if c0 and c0:IsValid() then
                            c0Vis = tostring(read_widget_visibility(c0))
                            local co = read_widget_opacity(c0); c0Op = co and string.format("%.2f", co) or "nil"
                        end
                    end
                end
            end)
        end
        local cwVis = cw and tostring(read_widget_visibility(cw)) or "nil"
        local cwOpVal = cw and read_widget_opacity(cw) or nil
        local cwOp = cwOpVal and string.format("%.2f", cwOpVal) or "nil"
        local ccVis = cc and tostring(read_widget_visibility(cc)) or "nil"
        local ccOpVal = cc and read_widget_opacity(cc) or nil
        local ccOp = ccOpVal and string.format("%.2f", ccOpVal) or "nil"
        print(string.format("%s SpatialPing diag: sp(vis=%s,op=%s,children=%d,c0Vis=%s,c0Op=%s) WBP_Compass(vis=%s,op=%s) CompassContainer(vis=%s,op=%s)\n",
            MOD_NAME, spVis, spOp, spCnt, c0Vis, c0Op, cwVis, cwOp, ccVis, ccOp))
    end
    evaluate_all_zones(false)
end

-- ============================================================================
-- Widget Tree Resolution (Runs once per WBP_GameHUD_C creation)
-- ============================================================================

local function get_short_name(obj)
    local ok, n = pcall(function() return obj:GetFName():ToString() end)
    return (ok and type(n) == "string") and n or ""
end

local function has_ancestor_named(widget, targetName)
    local cur = widget
    for _ = 1, 8 do
        local ok, p = pcall(function() return cur:GetParent() end)
        if not ok or not p or not p:IsValid() then return false end
        if get_short_name(p) == targetName then return true end
        cur = p
    end
    return false
end

local function resolve_open_focus_target(openFocusWidget)
    if not (openFocusWidget and openFocusWidget:IsValid()) then return nil end
    local target = nil
    pcall(function()
        local b = openFocusWidget.Border_676
        if b and b:IsValid() then target = b end
    end)
    if target then return target end
    pcall(function()
        local wt = openFocusWidget.WidgetTree
        if wt and wt:IsValid() then
            local all = wt.AllWidgets
            if all then
                all:ForEach(function(_, elem)
                    if target then return end
                    local cw = elem and elem:get()
                    if cw and cw:IsValid() and get_short_name(cw) == "Border_676" then
                        target = cw
                    end
                end)
            end
            if not target then
                local rw = wt.RootWidget
                if rw and rw:IsValid() and not same_uobj(rw, openFocusWidget) then
                    target = rw
                end
            end
        end
    end)
    if target then return target end
    pcall(function()
        local c = openFocusWidget:GetChildAt(0)
        if c and c:IsValid() then target = c end
    end)
    return target or openFocusWidget
end

local function find_descendant_by_name(rootWidget, targetName)
    if not (rootWidget and rootWidget:IsValid()) then return nil end
    local foundWidget = nil
    pcall(function()
        local direct = rootWidget[targetName]
        if direct and direct:IsValid() then foundWidget = direct end
    end)
    if foundWidget then return foundWidget end
    pcall(function()
        local wt = rootWidget.WidgetTree
        if wt and wt:IsValid() and wt.AllWidgets then
            wt.AllWidgets:ForEach(function(_, elem)
                if foundWidget then return end
                local cw = elem and elem:get()
                if cw and cw:IsValid() and get_short_name(cw) == targetName then
                    foundWidget = cw
                end
            end)
        end
    end)
    return foundWidget
end

local function contains_uobj(list, target)
    for _, item in ipairs(list) do
        if same_uobj(item, target) then return true end
    end
    return false
end

local function collect_non_ancestor_siblings(ancestors, outList)
    -- Skip index 1 (the protected target itself) so its own children are never faded.
    for i = 2, #ancestors do
        local panel = ancestors[i]
        pcall(function()
            if panel and panel:IsValid() and panel.GetChildrenCount and panel.GetChildAt then
                local count = panel:GetChildrenCount()
                for idx = 0, count - 1 do
                    local child = panel:GetChildAt(idx)
                    if child and child:IsValid() and not contains_uobj(ancestors, child) then
                        outList[#outList + 1] = child
                    end
                end
            end
        end)
    end
end

local function collect_compass_strip_and_spatial(hud, compassContainer, compassWidget)
    local spContainer = nil
    local spSource = nil

    if compassWidget then
        for _, propName in ipairs({ "SpatialPinContainer", "MappinContainer", "SpatialMappins", "SpatialMappinContainer" }) do
            pcall(function()
                local prop = compassWidget[propName]
                if prop and prop:IsValid() then
                    spContainer = prop
                    spSource = "WBP_Compass." .. propName
                end
            end)
            if spContainer then break end
        end
        if not spContainer then
            local foundSp = find_descendant_by_name(compassWidget, "SpatialPinContainer")
            if foundSp then
                spContainer = foundSp
                spSource = "WBP_Compass.WidgetTree:SpatialPinContainer"
            end
        end
    end

    if not spContainer and hud then
        for _, propName in ipairs({ "SpatialPinContainer", "MappinContainer", "SpatialMappins", "SpatialMappinContainer", "WorldMappinContainer" }) do
            pcall(function()
                local prop = hud[propName]
                if prop and prop:IsValid() then
                    spContainer = prop
                    spSource = "WBP_GameHUD." .. propName
                end
            end)
            if spContainer then break end
        end
    end

    if not spContainer then
        return nil, nil, {}
    end

    -- Collect siblings along the ancestor chain inside WBP_Compass so CompassContainer
    -- and WBP_Compass can stay at opacity 1.0 while the compass strip fades to 0.
    local stripWidgets = {}
    local spAncestors = { spContainer }
    local cur = spContainer
    for _ = 1, 10 do
        local okP, p = pcall(function() return cur:GetParent() end)
        if not okP or not p or not p:IsValid() then break end
        spAncestors[#spAncestors + 1] = p
        if compassWidget and same_uobj(p, compassWidget) then break end
        cur = p
    end
    collect_non_ancestor_siblings(spAncestors, stripWidgets)

    if compassWidget and compassContainer and not same_uobj(compassWidget, compassContainer) then
        local hudAncestors = { compassWidget }
        local hcur = compassWidget
        for _ = 1, 8 do
            local okP, p = pcall(function() return hcur:GetParent() end)
            if not okP or not p or not p:IsValid() then break end
            hudAncestors[#hudAncestors + 1] = p
            if same_uobj(p, compassContainer) then break end
            hcur = p
        end
        collect_non_ancestor_siblings(hudAncestors, stripWidgets)
    end

    return spContainer, spSource, stripWidgets
end

local function resolve_hud_widgets(hud)
    local okHud, validHud = pcall(function() return hud ~= nil and hud:IsValid() == true end)
    if not (okHud and validHud) then return end
    clear_hud_refs()
    hudWeak = make_weak(hud)
    local myEpoch = hudEpoch

    local found = {
        vitals = {},
        quickslots = {},
        compass = {},
        quests = {},
    }

    local vitalsNames = {
        HumanStats = true,
        VampireStats = true,
        XPBar = true,
        WBP_ControlsLegend = true,
        FocusChargeSlotContainer = true,
    }
    local quickslotNames = {
        QuickslotContainer = true,
        WBP_HUD_Quickslots = true,
        WBP_AA_Quickslots = true,
        WBP_BuffContainer = true,
        WBP_HUD_AbilityCooldownsContainer = true,
        WBP_HUD_SpecialAttackCooldown = true,
    }
    local compassNames = {
        TimeContainer = true,
    }
    local compassContainer = nil
    local compassWidget = nil
    local changePromptFallback = nil
    local openFocusWidget = nil
    local questContainer = nil
    local spatialCandidates = {}
    local allWidgetNames = {}

    -- 1. Direct property lookup on WBP_GameHUD_C
    for name in pairs(vitalsNames) do
        pcall(function()
            local w = hud[name]
            if w and w:IsValid() then found.vitals[name] = w end
        end)
    end
    for name in pairs(quickslotNames) do
        pcall(function()
            local w = hud[name]
            if w and w:IsValid() then found.quickslots[name] = w end
        end)
    end
    for name in pairs(compassNames) do
        pcall(function()
            local w = hud[name]
            if w and w:IsValid() then found.compass[name] = w end
        end)
    end
    pcall(function()
        local w = hud.CompassContainer
        if w and w:IsValid() then compassContainer = w end
    end)
    pcall(function()
        local w = hud.WBP_Compass
        if w and w:IsValid() then compassWidget = w end
    end)
    pcall(function()
        local w = hud.WBP_HUD_Quickslots_ChangePrompt
        if w and w:IsValid() then changePromptFallback = w end
    end)
    pcall(function()
        local w = hud.WBP_OpenFocusPrompt
        if w and w:IsValid() then openFocusWidget = w end
    end)
    pcall(function()
        local w = hud.QuestContainer
        if w and w:IsValid() then questContainer = w end
    end)
    pcall(function()
        local w = hud.WBP_HUD_QuestInfo
        if w and w:IsValid() then found.quests.WBP_HUD_QuestInfo = w end
    end)
    pcall(function()
        local w = hud.WBP_HudTimer
        if w and w:IsValid() then hudTimerWeak = make_weak(w) end
    end)

    -- 2. Single-pass scan of hud.WidgetTree.AllWidgets (zero GUObjectArray scan)
    pcall(function()
        local tree = hud.WidgetTree
        if not (tree and tree:IsValid()) then return end
        local all = tree.AllWidgets
        if not all then return end
        all:ForEach(function(_, elem)
            local w = elem and elem:get()
            if not (w and w:IsValid()) then return end
            local sname = get_short_name(w)
            if vitalsNames[sname] and not found.vitals[sname] then
                found.vitals[sname] = w
            elseif quickslotNames[sname] and not found.quickslots[sname] then
                found.quickslots[sname] = w
            elseif sname == "CommonVisualAttachment_0" and has_ancestor_named(w, "Overlay_2") and has_ancestor_named(w, "QuickslotContainer") then
                found.quickslots.ChangePromptWrapper = w
            elseif sname == "WBP_HUD_Quickslots_ChangePrompt" and not changePromptFallback then
                changePromptFallback = w
            elseif sname == "WBP_OpenFocusPrompt" and not openFocusWidget then
                openFocusWidget = w
            elseif sname == "CompassContainer" and not compassContainer then
                compassContainer = w
            elseif sname == "WBP_Compass" and not compassWidget then
                compassWidget = w
            elseif compassNames[sname] and not found.compass[sname] then
                found.compass[sname] = w
            elseif sname == "QuestContainer" and not questContainer then
                questContainer = w
            elseif sname == "WBP_HUD_QuestInfo" and not found.quests.WBP_HUD_QuestInfo then
                found.quests.WBP_HUD_QuestInfo = w
            elseif sname == "SizeBox_0" and has_ancestor_named(w, "QuestContainer") then
                -- QuestContainer/Overlay_1/SizeBox_0 dark backdrop
                found.quests.SizeBox_0 = w
            elseif sname == "WBP_HudTimer" and not hudTimerWeak then
                hudTimerWeak = make_weak(w)
            elseif sname == "MainProgressBar" and not statBarWeak then
                if has_ancestor_named(w, "HumanStats") or has_ancestor_named(w, "VampireStats") then
                    statBarWeak = make_weak(w)
                end
            end

            -- Spatial mappin / world marker widget detection (exclude compass pins)
            local lname = string.lower(sname)
            local okCls, clsObj = pcall(function() return w:GetClass() end)
            local clsName = (okCls and clsObj and clsObj:IsValid()) and get_short_name(clsObj) or ""
            local lcls = string.lower(clsName)
            if (lname:find("mappin", 1, true) or lcls:find("mappin", 1, true)
                or lname:find("spatial", 1, true) or lcls:find("spatial", 1, true))
                and not lname:find("compass", 1, true)
                and not lcls:find("compass", 1, true)
                and not has_ancestor_named(w, "CompassContainer") then
                spatialCandidates[#spatialCandidates + 1] = { w = w, name = sname, cls = clsName }
            end
            if sname ~= "" and not sname:match("^Overlay_") and not sname:match("^Border_")
                and not sname:match("^SizeBox_") and not sname:match("^CanvasPanel_")
                and not sname:match("^Image_") and not sname:match("^TextBlock_") then
                if #allWidgetNames < 40 then
                    allWidgetNames[#allWidgetNames + 1] = sname
                end
            end
        end)
    end)

    -- Unanimated wrapper/child targets for animated prompts
    if not found.quickslots.ChangePromptWrapper and changePromptFallback then
        found.quickslots.WBP_HUD_Quickslots_ChangePrompt = changePromptFallback
    end
    if openFocusWidget then
        found.quickslots.WBP_OpenFocusPromptTarget = resolve_open_focus_target(openFocusWidget)
    end

    -- Quests: prefer QuestContainer directly so SizeBox_0/Border_174 backdrop fades cleanly
    if questContainer then
        found.quests = { QuestContainer = questContainer }
    end

    -- Sub-tree resolution for WBP_HudTimer and MainProgressBar (UserWidgets own their own WidgetTree)
    if not hudTimerWeak and found.compass.TimeContainer then
        local t = find_descendant_by_name(found.compass.TimeContainer, "WBP_HudTimer")
        if t then hudTimerWeak = make_weak(t) end
    end
    if not statBarWeak then
        local statRoot = found.vitals.HumanStats or found.vitals.VampireStats
        if statRoot then
            local bar = nil
            pcall(function()
                if statRoot.HPBar and statRoot.HPBar:IsValid() and statRoot.HPBar.MainProgressBar and statRoot.HPBar.MainProgressBar:IsValid() then
                    bar = statRoot.HPBar.MainProgressBar
                end
            end)
            if not bar then
                bar = find_descendant_by_name(statRoot, "MainProgressBar")
            end
            if bar then statBarWeak = make_weak(bar) end
        end
    end

    -- Track pure visual prompts for zero-flash 0x0 scale under Always Hide
    zones.quickslots.promptWidgets = {}
    if changePromptFallback and changePromptFallback:IsValid() then
        local wh = make_weak(changePromptFallback)
        if wh then zones.quickslots.promptWidgets[#zones.quickslots.promptWidgets + 1] = wh end
    end
    if openFocusWidget and openFocusWidget:IsValid() then
        local wh = make_weak(openFocusWidget)
        if wh then zones.quickslots.promptWidgets[#zones.quickslots.promptWidgets + 1] = wh end
    end

    -- Isolate SpatialPinContainer from CompassContainer/WBP_Compass opacity multiplication
    if compassContainer and compassContainer:IsValid() then
        spatial.compassContainerWeak = make_weak(compassContainer)
    end
    if compassWidget and compassWidget:IsValid() then
        spatial.compassWidgetWeak = make_weak(compassWidget)
    end
    local spContainer, spSource, stripWidgets = collect_compass_strip_and_spatial(hud, compassContainer, compassWidget)
    if spContainer then
        -- Track intermediate parents between SpatialPinContainer and CompassContainer/WBP_Compass
        local cur = spContainer
        for _ = 1, 10 do
            local okP, p = pcall(function() return cur:GetParent() end)
            if not okP or not p or not p:IsValid() then break end
            if (compassWidget and same_uobj(p, compassWidget)) or (compassContainer and same_uobj(p, compassContainer)) then
                local wh = make_weak(p)
                if wh then spatial.ancestorWeaks[#spatial.ancestorWeaks + 1] = wh end
                if compassContainer and same_uobj(p, compassContainer) then break end
            else
                local wh = make_weak(p)
                if wh then spatial.ancestorWeaks[#spatial.ancestorWeaks + 1] = wh end
            end
            cur = p
        end
    end
    if spContainer and #stripWidgets > 0 then
        for i, sw in ipairs(stripWidgets) do
            found.compass["CompassStrip_" .. tostring(i)] = sw
        end
    elseif compassContainer then
        found.compass.CompassContainer = compassContainer
    elseif compassWidget then
        found.compass.WBP_Compass = compassWidget
    end

    for _, w in pairs(found.vitals) do add_zone_widget("vitals", w) end
    for _, w in pairs(found.quickslots) do add_zone_widget("quickslots", w) end
    for _, w in pairs(found.compass) do add_zone_widget("compass", w) end
    for _, w in pairs(found.quests) do add_zone_widget("quests", w) end

    -- Spatial Mappins (3D world objective markers) resolution + one-time diagnostic log
    local resolvedParts = {}
    local pc = weak_get(pcWeak)
    local myHud = nil
    if pc then
        pcall(function()
            if pc.MyHUD and pc.MyHUD:IsValid() then myHud = pc.MyHUD end
        end)
    end

    local methodHosts = {
        { label = "WBP_Compass", obj = compassWidget },
        { label = "WBP_GameHUD", obj = hud },
        { label = "PlayerController", obj = pc },
        { label = "MyHUD", obj = myHud },
    }
    for _, cand in ipairs(methodHosts) do
        if cand.obj and not spatial.methodHostWeak then
            local hasEnable, hasDisable = false, false
            pcall(function()
                hasEnable = (cand.obj.EnableSpatialMappins ~= nil)
                hasDisable = (cand.obj.DisableSpatialMappins ~= nil)
            end)
            if hasEnable and hasDisable then
                spatial.methodHostWeak = make_weak(cand.obj)
                spatial.methodHostLabel = cand.label
                resolvedParts[#resolvedParts + 1] = cand.label .. ":Enable/DisableSpatialMappins"
            end
        end
        if cand.obj and not spatial.containerWeak then
            pcall(function()
                if cand.obj.GetMappinContainer ~= nil then
                    local mc = cand.obj:GetMappinContainer()
                    if mc and mc:IsValid() then
                        spatial.containerWeak = make_weak(mc)
                        resolvedParts[#resolvedParts + 1] = cand.label .. ":GetMappinContainer()"
                    end
                end
            end)
        end
    end

    if spContainer then
        weak_release(spatial.containerWeak)
        spatial.containerWeak = make_weak(spContainer)
        local spName = get_short_name(spContainer)
        local spCls = ""
        pcall(function()
            local c = spContainer:GetClass()
            if c and c:IsValid() then spCls = get_short_name(c) end
        end)
        resolvedParts[#resolvedParts + 1] = string.format("%s(name=%s,class=%s,strip=%d)",
            tostring(spSource), spName, spCls, #stripWidgets)
    end

    for _, sc in ipairs(spatialCandidates) do
        local wh = make_weak(sc.w)
        if wh then
            spatial.extraWidgets[#spatial.extraWidgets + 1] = wh
            resolvedParts[#resolvedParts + 1] = "widget:" .. sc.name .. "(" .. sc.cls .. ")"
        end
    end

    spatial.resolvedDesc = (#resolvedParts > 0) and table.concat(resolvedParts, ", ") or "none"

    print(string.format("%s Resolved HUD (epoch=%d): vitals=%d quickslots=%d compass=%d quests=%d timer=%s statBar=%s spatial=[%s]\n",
        MOD_NAME, myEpoch, #zones.vitals.widgets, #zones.quickslots.widgets,
        #zones.compass.widgets, #zones.quests.widgets,
        tostring(hudTimerWeak ~= nil), tostring(statBarWeak ~= nil), spatial.resolvedDesc))

    if #resolvedParts == 0 then
        print(string.format("%s SpatialMappins diagnostic (WBP_GameHUD_C named children): %s\n",
            MOD_NAME, table.concat(allWidgetNames, ", ")))
    end

    -- Wake all adaptive zones briefly on HUD birth, then fade out after FadeOutDelay
    local now = os.clock()
    for _, z in pairs(zones) do
        z.wakeUntil = now + cfg.FadeOutDelay
    end
    evaluate_all_zones(true)
end

-- ============================================================================
-- Lightweight 500ms State-Delta Check (Game-Thread Only, Weak Refs Only)
-- ============================================================================

local function poll_tp_commands()
    local f = io.open(TP_COMMANDS_PATH, "r")
    if not f then return end
    if not tpLogState.loggedOpen then
        tpLogState.loggedOpen = true
        print(string.format("%s Watching tp_commands.log at %s\n", MOD_NAME, TP_COMMANDS_PATH))
    end
    local size = f:seek("end") or 0
    if not tpLogState.initialized then
        tpLogState.offset = size
        tpLogState.initialized = true
        f:close()
        return
    end
    if size < tpLogState.offset then
        tpLogState.offset = 0
    end
    if size > tpLogState.offset then
        f:seek("set", tpLogState.offset)
        local chunk = f:read("*a")
        tpLogState.offset = size
        f:close()
        if type(chunk) == "string" then
            for line in chunk:gmatch("[^\r\n]+") do
                if line:find("tp_ping_objective", 1, true) then
                    trigger_objective_ping()
                end
            end
        end
    else
        f:close()
    end
end

local function start_lightweight_monitor()
    if monitorRunning then return end
    monitorRunning = true

    local function tick()
        sync_preview()
        local hud = weak_get(hudWeak)
        if hud and inGameplayPawn and not isGamePaused then
            poll_tp_commands()
            enforce_always_hide()
            if cfg.WorldMarkers == WORLD_MARKERS_PING and os.clock() < spatial.pingUntil and not fadeRunning and spatial.alpha >= 0.995 then
                apply_spatial_alpha(1.0, false)
            end
            -- 1. Check fresh pc.Pawn for combat/weapon/focus state
            local pc = weak_get(pcWeak)
            if pc then
                pcall(function()
                    local pawn = pc.Pawn
                    if pawn and pawn:IsValid() then
                        local focusVal = (pawn.bIsInFocusMode == true)
                        local comp = pawn.CombatComponent
                        local modeVal = 0
                        local lockVal = false
                        if comp and comp:IsValid() then
                            modeVal = tonumber(comp.CurrentCombatMode) or 0
                            lockVal = (comp.bHardLockOnTarget == true)
                        end
                        local nextWeapon = (modeVal ~= 0)
                        if focusVal ~= inFocusMode or nextWeapon ~= weaponDrawn or lockVal ~= hardLockOn then
                            inFocusMode = focusVal
                            weaponDrawn = nextWeapon
                            hardLockOn = lockVal
                            if focusVal or nextWeapon or lockVal then
                                wake_zones({ "vitals", "quickslots", "compass", "quests" })
                            else
                                wake_zones({ "vitals", "quickslots", "compass", "quests" })
                            end
                        end
                    end
                end)
            end

            -- 2. Check cached weak WBP_HudTimer_C for time-segment / day deltas
            local timer = weak_get(hudTimerWeak)
            if timer then
                pcall(function()
                    local seg = timer["Segment Time"]
                    local isDay = timer.IsDay
                    local prog = nil
                    local pb = timer.MainProgressBar
                    if pb and pb:IsValid() then prog = tonumber(pb.Progress) end
                    local changed = false
                    if lastTimerSeg ~= nil and seg ~= lastTimerSeg then changed = true end
                    if lastTimerDay ~= nil and isDay ~= lastTimerDay then changed = true end
                    if lastTimerProg ~= nil and prog ~= nil and math.abs(prog - lastTimerProg) > 0.02 then changed = true end
                    lastTimerSeg, lastTimerDay, lastTimerProg = seg, isDay, prog
                    if changed then
                        if cfg.LinkCompassQuests == 1 then
                            wake_zones({ "compass", "quests" })
                        else
                            wake_zone("compass")
                        end
                    end
                end)
            end

            -- 3. Check cached weak MainProgressBar for HP/Stamina deltas
            local sbar = weak_get(statBarWeak)
            if sbar then
                pcall(function()
                    local prog = tonumber(sbar.Progress)
                    if prog ~= nil then
                        if lastStatProg ~= nil and math.abs(prog - lastStatProg) > 0.005 then
                            wake_zone("vitals")
                        end
                        lastStatProg = prog
                    end
                end)
            end
        end

        local nextDelay = (preview.openPage == "TbodImmersiveHud" or isGamePaused or not inGameplayPawn or cfg.WorldMarkers == WORLD_MARKERS_PING) and 120 or 500
        ExecuteInGameThreadWithDelay(nextDelay, tick)
    end

    ExecuteInGameThreadWithDelay(500, tick)
end

-- ============================================================================
-- Event-Driven Hook Registration (Game Thread)
-- ============================================================================

local hooked_paths = {}

local function register_safe_hook(func_path, callback)
    if hooked_paths[func_path] then return end
    local ok, err = pcall(function()
        RegisterHook(func_path, function(...)
            pcall(callback, ...)
        end)
    end)
    if ok then
        hooked_paths[func_path] = true
    else
        print(string.format("%s Hook optional/skipped %s: %s\n", MOD_NAME, func_path, tostring(err)))
    end
end

ExecuteInGameThreadWithDelay(500, function()
    -- Acquire WBP_GameHUD_C via NotifyOnNewObject (ignore Default__ CDOs)
    pcall(function()
        NotifyOnNewObject("/Game/_Dawnwalker/UI/_Unified/HUD/WBP_GameHUD.WBP_GameHUD_C", function(obj)
            local ok, isCDO = pcall(function()
                return string.find(obj:GetFullName(), "Default__", 1, true) ~= nil
            end)
            if ok and isCDO then return end
            ExecuteInGameThreadWithDelay(60, function()
                local okValid, isValid = pcall(function() return obj ~= nil and obj:IsValid() == true end)
                if okValid and isValid then
                    resolve_hud_widgets(obj)
                end
            end)
        end)
        print(MOD_NAME .. " Registered NotifyOnNewObject for WBP_GameHUD_C\n")
    end)

    -- Level Load / HUD Rebuild / Gameplay Pawn Check
    register_safe_hook("/Script/Engine.PlayerController:ClientRestart", function(self_pc, NewPawn)
        local pc = unwrap_param(self_pc)
        if pc and pc:IsValid() then
            weak_release(pcWeak)
            pcWeak = make_weak(pc)
        end
        local pawn = unwrap_param(NewPawn)
        local gameplay = false
        pcall(function()
            if pawn and pawn:IsValid() then
                local full = string.lower(pawn:GetFullName())
                if not string.find(full, "menu", 1, true) then
                    gameplay = true
                end
            end
        end)
        inGameplayPawn = gameplay
        inCombat = false
        weaponDrawn = false
        inFocusMode = false
        hardLockOn = false
        if not gameplay then
            clear_hud_refs()
        else
            evaluate_all_zones(false)
        end
    end)

    -- Pause State
    register_safe_hook("/Script/Engine.GameplayStatics:SetGamePaused", function(_self, _worldCtx, bPaused)
        local paused = unwrap_param(bPaused)
        if paused ~= nil then
            isGamePaused = (paused == true)
            evaluate_all_zones(true)
        end
    end)

    -- HUD Preset Transitions (re-apply our opacities after game preset changes)
    register_safe_hook("/Script/DogwoodUI.HUDManagerSubsystem:PushHUDPreset", function()
        schedule_always_hide_reassert()
    end)
    register_safe_hook("/Script/DogwoodUI.HUDManagerSubsystem:PopHUDPreset", function()
        schedule_always_hide_reassert()
    end)

    -- Combat & Weapon Drawn
    register_safe_hook("/Script/DogwoodCombat.PlayerCombatComponent:OnCombatStarted", function()
        inCombat = true
        wake_zones({ "vitals", "quickslots", "compass", "quests" })
    end)
    register_safe_hook("/Script/DogwoodCombat.PlayerCombatComponent:OnCombatEnded", function()
        inCombat = false
        wake_zones({ "vitals", "quickslots", "compass", "quests" })
    end)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:OnCombatModeChanged", function(_self, bInCombat)
        local active = unwrap_param(bInCombat)
        if active ~= nil then
            weaponDrawn = (active == true)
        end
        wake_zones({ "vitals", "quickslots", "compass", "quests" })
        schedule_always_hide_reassert()
    end)

    -- Focus Mode (L2) & Shadowstep
    local function on_focus_enter()
        inFocusMode = true
        wake_zones({ "vitals", "quickslots", "compass", "quests" })
        schedule_always_hide_reassert()
    end
    local function on_focus_exit()
        inFocusMode = false
        wake_zones({ "vitals", "quickslots", "compass", "quests" })
        schedule_always_hide_reassert()
    end
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:CallOnFocusModeStarted", on_focus_enter)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:CallOnFocusModeEnded", on_focus_exit)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:EndFocusMode", on_focus_exit)
    register_safe_hook("/Script/DogwoodCombat.CombatFocusComponent:OnFocusModeEntered", on_focus_enter)
    register_safe_hook("/Script/DogwoodCombat.CombatFocusComponent:OnFocusModeExited", on_focus_exit)
    register_safe_hook("/Script/Dawnwalker.DWCharacterShadowstepComponent:StartShadowstep", function()
        wake_zones({ "vitals", "quickslots", "compass", "quests" })
    end)

    -- Damage / Dodge / Blood Feeding
    register_safe_hook("/Script/DogwoodCombat.CombatComponentBase:ReactToHit", function()
        wake_zone("vitals")
    end)
    register_safe_hook("/Script/DogwoodCombat.PlayerCombatComponent:OnDodge", function()
        wake_zone("vitals")
    end)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:DealFallDamage", function()
        wake_zone("vitals")
    end)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:OnDrinkBloodSubsystemBloodDrinkingStarted", function()
        wake_zone("vitals")
    end)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerPlayerCharacter:OnDrinkBloodSubsystemBloodDrinkingStopped", function()
        wake_zone("vitals")
    end)
    register_safe_hook("/Script/Dawnwalker.VampireHungerSubsystem:OnBloodValueChanged", function()
        wake_zone("vitals")
    end)

    -- Quickslot Press / Toggle
    register_safe_hook("/Script/DogwoodUI.GameHUDWidget:Set AA Quickslots Showed", function()
        wake_zone("quickslots")
    end)

    -- Quest / Objective Updates
    local function on_quest_event()
        if cfg.LinkCompassQuests == 1 then
            wake_zones({ "quests", "compass" })
        else
            wake_zone("quests")
        end
    end
    register_safe_hook("/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestAdded", on_quest_event)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestUpdated", on_quest_event)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestObjectiveUpdated", on_quest_event)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestTracked", on_quest_event)
    register_safe_hook("/Script/Dawnwalker.DawnwalkerGameStateBase:OnQuestEnded", on_quest_event)

    start_lightweight_monitor()
    print(MOD_NAME .. " Event-driven HUD engine initialized\n")
end)
