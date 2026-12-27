-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - main client logic.
--
-- Owns the HUD state, the native radar/minimap fitting, the compass, the
-- speedometer/vehicle telemetry, seatbelt + stress systems, and the public
-- exports other resources use to drive the HUD. Rendering itself lives in the
-- NUI (web/); this file only pushes state to it.

-- HUD state ---------------------------------------------------------------

local hudVisible = true          -- last value passed to /karmahud or SetVisible
local playerLoaded = Bridge.GetHudPlayer() ~= nil
local paused = false             -- true while the pause menu owns the screen
local navigationOverride = true  -- SetNavigationVisible / showCompass / hideCompass
local speedometerVisible = true  -- SetSpeedometerVisible
local seatbelt = false
local devMode = false

local lastStatusPayload = ""     -- last encoded status JSON, to skip identical frames
local lastVehiclePayload = ""    -- last vehicle telemetry signature
local lastCompassHeading = -1    -- quantised heading; -1 forces the next send
local minimapScaleform = nil     -- scaleform used to blank stock health/armour pips

local lastVehicle = 0            -- vehicle handle we last sent status for
local engineToggleCooldownUntil = 0
local hornCooldownUntil = 0
local hornHeld = false
local lastGear = nil             -- gear used to detect gear changes
local lastGearAnimTime = 0

local hunger, thirst = Bridge.GetNeeds()

local stress = 0
local lastStressGainTime = 0
local blurActive = false
local fadeActive = false
local electricVehicleCache = nil

-- Radar/minimap -------------------------------------------------------------

local BLIP_TYPE_WAYPOINT = 8
local MAX_BLIP_SPRITE = 900
local BLIP_DISPLAY_HIDDEN = 3
local BLIP_DISPLAY_NORMAL = 2

local blipCache = {}
local blipCacheTime = 0
local hiddenBlipDisplays = {}    -- blip -> { display, alpha } to restore

local TEXTURE_DICT = "circlemap"
local RADAR_MASK_FILE = "assets/radar-mask.png"
local RADAR_MASK_NAME = "round_mask"
local MINIMAP_LOAD_TIMEOUT = 5000

local minimapReady = false
local minimapLoading = false
local radarMaskTxd = nil
local radarLocked = false
local radarLayoutGeneration = 0
local screenChangeGeneration = 0
local bigmapRefreshRunning = false

-- Component layout GTA ships with, restored on stop.
local DEFAULT_MINIMAP_LAYOUT = {
    { name = "minimap", alignX = "L", alignY = "B", x = 0.0, y = -0.047, width = 0.14, height = 0.188 },
    { name = "minimap_mask", alignX = "L", alignY = "B", x = 0.0, y = 0.0, width = 0.125, height = 0.19 },
    { name = "minimap_blur", alignX = "L", alignY = "B", x = -0.008, y = -0.008, width = 0.162, height = 0.234 }
}

-- Shared numeric helpers ----------------------------------------------------

local function round(value)
    return math.floor(value + 0.5)
end

-- Clamps a value into range, coercing non-numbers (and NaN) to `min`. NaN
-- would otherwise pass both comparisons untouched, and json.encode throws on
-- it, which would kill the main update loop.
local function clamp(value, min, max)
    local number = tonumber(value) or min
    if number ~= number then
        return min
    end
    if min > number then
        return min
    end
    if max < number then
        return max
    end
    return number
end

local function clampPercent(value)
    return clamp(value, 0, 100)
end

-- Returns the player's remaining breath as a percentage plus whether the
-- oxygen meter should be shown at all.
local tankOxygenExportWarning = false
local function getOxygen(ped)
    local submerged = IsPedSwimmingUnderWater and IsPedSwimmingUnderWater(ped)
    if GetResourceState("lation_diving") == "started" then
        local ok, tankOxygen = pcall(function()
            return exports["lation_diving"]:getTankOxygen()
        end)
        if ok then
            if tankOxygen ~= nil then
                return clampPercent(tankOxygen), submerged
            end
        elseif not tankOxygenExportWarning then
            print("^3[karma-hud-v] lation_diving:getTankOxygen is unavailable; restart lation_diving to enable the scuba oxygen meter.^0")
            tankOxygenExportWarning = true
        end
    end

    local remaining = GetPlayerUnderwaterTimeRemaining and GetPlayerUnderwaterTimeRemaining(PlayerId()) or 10.0
    local visible = submerged or remaining < 9.8
    return clampPercent(remaining / 10.0 * 100.0), visible
end

-- Stress API ----------------------------------------------------------------

local function setStress(value)
    stress = clampPercent(value)
    SendNUIMessage({ action = "status", stress = stress })
end

local function addStress(amount)
    setStress(stress + (tonumber(amount) or 0))
end

local function decreaseStress(amount)
    setStress(stress - (tonumber(amount) or 0))
end

-- Vehicle helpers -----------------------------------------------------------

-- Spawn-name -> model hash set from Config.ElectricVehicles, built once.
local function getElectricVehicleModels()
    if electricVehicleCache then
        return electricVehicleCache
    end
    electricVehicleCache = {}
    for _, model in ipairs(Config.ElectricVehicles or {}) do
        local hash = joaat and joaat(model)
        if not hash then
            hash = GetHashKey(model)
        end
        electricVehicleCache[hash] = true
    end
    return electricVehicleCache
end

local function isElectricVehicle(vehicle)
    if vehicle == 0 then
        return false
    end
    if GetIsVehicleElectric and GetIsVehicleElectric(vehicle) then
        return true
    end
    return getElectricVehicleModels()[GetEntityModel(vehicle)] == true
end

local function getFuelLevel(vehicle)
    if vehicle == 0 then
        return 0.0
    end
    local state = Entity(vehicle).state
    if state and state.fuel ~= nil then
        return clamp(state.fuel, 0, 100)
    end
    return clamp(GetVehicleFuelLevel(vehicle), 0, 100)
end

-- Gear label ("R", "N" or the numeric gear as a string).
local function getGearLabel(vehicle)
    if vehicle == 0 then
        return "N"
    end
    local speedVector = GetEntitySpeedVector(vehicle, true)
    if speedVector.y < -0.2 then
        return "R"
    end
    local gear = GetVehicleCurrentGear(vehicle)
    if gear <= 0 then
        return "N"
    end
    return tostring(gear)
end

local function getStreetNames(coords)
    local streetHash, crossingHash = GetStreetNameAtCoord(coords.x, coords.y, coords.z)
    local street = (streetHash ~= 0 and GetStreetNameFromHashKey(streetHash)) or ""
    local crossing = (crossingHash ~= 0 and GetStreetNameFromHashKey(crossingHash)) or ""
    return street, crossing
end

local function getZoneName(coords)
    local name = GetLabelText(GetNameOfZone(coords.x, coords.y, coords.z))
    if name == "NULL" then
        return ""
    end
    return name
end

-- Waypoint state used by the compass/radar: active flag, distance, unit,
-- bearing and whether the native blip has left the clipped radar.
local function getWaypointInfo(coords)
    if not IsWaypointActive() then
        return false, 0, "mi", 0, false
    end

    local blip = GetFirstBlipInfoId(BLIP_TYPE_WAYPOINT)
    if not DoesBlipExist(blip) then
        return false, 0, "mi", 0, false
    end

    local blipCoords = GetBlipCoords(blip)
    local dx = coords.x - blipCoords.x
    local dy = coords.y - blipCoords.y
    local distance = math.sqrt(dx * dx + dy * dy)
    local bearing = math.floor((math.deg(math.atan(-dx, -dy)) + 360.0) % 360.0 * 2 + 0.5) / 2

    local range = tonumber(Config.MinimapBlipRange) or 0.0
    local offRadar = Config.ClipWaypointBlip == true and range > 0.0 and distance > range

    local useMetric = Config.UseMetricSpeed
    if ShouldUseMetricMeasurements then
        useMetric = ShouldUseMetricMeasurements()
    end

    if useMetric then
        return true, round(distance), "m", bearing, offRadar
    end
    return true, math.floor(distance / 1609.344 * 100 + 0.5) / 100, "mi", bearing, offRadar
end

-- Blip management -----------------------------------------------------------

local function forEachBlip(callback)
    for blipType = 0, MAX_BLIP_SPRITE do
        local blip = GetFirstBlipInfoId(blipType)
        while DoesBlipExist(blip) do
            callback(blip, blipType)
            blip = GetNextBlipInfoId(blipType)
        end
    end
end

-- Cached list of every blip, refreshed at most twice a second.
local function getAllBlips()
    local now = GetGameTimer()
    if now - blipCacheTime > 500 then
        blipCacheTime = now
        blipCache = {}
        forEachBlip(function(blip)
            blipCache[#blipCache + 1] = blip
        end)
    end
    return blipCache
end

local function hideNorthRadarBlip()
    local blip = GetNorthRadarBlip and GetNorthRadarBlip()
    if blip and DoesBlipExist(blip) then
        SetBlipAlpha(blip, 0)
        SetBlipDisplay(blip, 0)
    end
end

-- Restores non-waypoint blips that GTA had set to the "hidden" display.
local function restoreOneTimeBlipDisplay()
    forEachBlip(function(blip, blipType)
        if blipType ~= BLIP_TYPE_WAYPOINT and GetBlipInfoIdDisplay(blip) == BLIP_DISPLAY_HIDDEN then
            SetBlipDisplay(blip, BLIP_DISPLAY_NORMAL)
        end
    end)
end

local function hideNonWaypointBlips()
    forEachBlip(function(blip, blipType)
        if blipType ~= BLIP_TYPE_WAYPOINT then
            SetBlipDisplay(blip, BLIP_DISPLAY_HIDDEN)
        end
    end)
end

-- Hides blips beyond Config.MinimapBlipRange and restores them on return.
local function updateBlipVisibility(coords)
    local range = tonumber(Config.MinimapBlipRange) or 0.0
    if range <= 0.0 then
        return
    end
    local rangeSq = range * range

    local function checkBlip(blip)
        if not DoesBlipExist(blip) then
            return
        end
        local blipCoords = GetBlipCoords(blip)
        local dx = coords.x - blipCoords.x
        local dy = coords.y - blipCoords.y
        if dx * dx + dy * dy > rangeSq then
            if not hiddenBlipDisplays[blip] then
                -- Keep the owner's alpha too: restoring a flat 255 turned
                -- translucent radius/area blips solid and revealed blips
                -- other scripts keep at alpha 0.
                hiddenBlipDisplays[blip] = { display = GetBlipInfoIdDisplay(blip), alpha = GetBlipAlpha(blip) }
                SetBlipDisplay(blip, BLIP_DISPLAY_HIDDEN)
                SetBlipAlpha(blip, 0)
            end
        else
            local saved = hiddenBlipDisplays[blip]
            if saved then
                SetBlipDisplay(blip, saved.display)
                SetBlipAlpha(blip, saved.alpha)
                hiddenBlipDisplays[blip] = nil
            end
        end
    end

    if Config.HideMinimapBlips then
        if Config.ClipWaypointBlip then
            checkBlip(GetFirstBlipInfoId(BLIP_TYPE_WAYPOINT))
        end
        return
    end

    local northBlip = (GetNorthRadarBlip and GetNorthRadarBlip()) or 0
    local waypointBlip = (not Config.ClipWaypointBlip) and GetFirstBlipInfoId(BLIP_TYPE_WAYPOINT) or 0
    for _, blip in ipairs(getAllBlips()) do
        if blip ~= northBlip and blip ~= waypointBlip then
            checkBlip(blip)
        end
    end
end

local function pruneHiddenBlips()
    for blip in pairs(hiddenBlipDisplays) do
        if not DoesBlipExist(blip) then
            hiddenBlipDisplays[blip] = nil
        end
    end
end

local function restoreAllBlips()
    for blip, saved in pairs(hiddenBlipDisplays) do
        if DoesBlipExist(blip) then
            SetBlipDisplay(blip, saved.display)
            SetBlipAlpha(blip, saved.alpha)
        end
        hiddenBlipDisplays[blip] = nil
    end
end

-- Visibility state ----------------------------------------------------------

-- Whether the HUD should draw. The layout editor forces it on, and the pause
-- menu forces it off.
local function isHudVisible()
    if not playerLoaded then
        return false
    end
    if not (HudPreferences.IsEditing() or (hudVisible and HudPreferences.Option("hud", true))) then
        return false
    end
    return not paused
end

local function isPauseMenuOpen()
    if IsPauseMenuActive() then
        return true
    end
    if type(GetPauseMenuState) == "function" then
        return GetPauseMenuState() ~= 0
    end
    return false
end

-- Ends any blur/fade this resource started. `instant` skips the fade-out.
local function clearScreenEffects(instant)
    if blurActive then
        TriggerScreenblurFadeOut(instant and 0 or 1000.0)
        blurActive = false
    end
    if fadeActive then
        DoScreenFadeIn(instant and 0 or 200)
        fadeActive = false
    end
end

local function setHudVisible(value)
    KarmaChat.SetVisible(value == true)
    hudVisible = value == true
    SendNUIMessage({ action = "visible", visible = isHudVisible() })
end

-- Navigation (compass) section. The config switch is a hard gate; the runtime
-- override is what the exports toggle, and the editor always shows it.
local function showNavigation()
    return Config.ShowNavigation ~= false and (navigationOverride or HudPreferences.IsEditing())
end

-- The minimap only draws when navigation is on and the minimap option is set
-- (always on while editing).
local function showMinimap()
    if HudPreferences.IsEditing() then
        return true
    end
    if not showNavigation() then
        return false
    end
    return HudPreferences.Option("minimap", true)
end

-- Called by the pause-menu watcher; keeps the HUD hidden behind the menu.
local function setPaused(value)
    local state = value == true
    if paused == state then
        return
    end
    paused = state
    if not state then
        HudScreen.Refresh(true)
    end
    lastStatusPayload = ""
    lastCompassHeading = -1
    SendNUIMessage({ action = "visible", visible = isHudVisible() })
    DisplayRadar(isHudVisible() and showMinimap())
end

local function broadcastSections()
    SendNUIMessage({
        action = "sections",
        navigation = showNavigation(),
        speedometer = speedometerVisible
    })
end

local function setNavigationVisible(value)
    navigationOverride = value == true
    lastCompassHeading = -1
    broadcastSections()
    DisplayRadar(isHudVisible() and showMinimap())
end

local function setSpeedometerVisible(value)
    speedometerVisible = value == true
    lastVehiclePayload = ""
    broadcastSections()
end

-- Speed unit ----------------------------------------------------------------

local function setSpeedUnit(useMetric)
    Config.UseMetricSpeed = useMetric == true
    SetResourceKvp("karma-hud-v:useMetricSpeed", Config.UseMetricSpeed and "true" or "false")
    TriggerEvent("karma-hud-v:preferencesSpeedUnit", Config.UseMetricSpeed)
end

local function loadSpeedUnit()
    local stored = GetResourceKvpString("karma-hud-v:useMetricSpeed")
    if stored == "true" then
        Config.UseMetricSpeed = true
    elseif stored == "false" then
        Config.UseMetricSpeed = false
    end
end

loadSpeedUnit()

-- Animation helpers ---------------------------------------------------------

local function loadAnimDict(dict)
    if not dict or dict == "" then
        return false
    end
    RequestAnimDict(dict)
    local deadline = GetGameTimer() + 1000
    while not HasAnimDictLoaded(dict) do
        if deadline < GetGameTimer() then
            return false
        end
        Wait(0)
    end
    return true
end

-- Plays a one-shot animation on the current ped, then clears it after the
-- configured duration. `config` is any of the seatbelt/gear/horn tables.
local function playAnim(config)
    if not config then
        return
    end
    CreateThread(function()
        local ped = PlayerPedId()
        if not IsPedInAnyVehicle(ped, false) then
            return
        end

        local dict = config.dict
        if not loadAnimDict(dict) then
            return
        end

        local names = config.names
        if not names then
            names = { config.name }
        end
        local blendIn = config.blendIn or 8.0
        local blendOut = config.blendOut or -8.0
        local duration = config.duration or 850
        local flag = config.flag or 48

        for _, name in ipairs(names) do
            if name and name ~= "" then
                TaskPlayAnim(ped, dict, name, blendIn, blendOut, duration, flag, 0.0, false, false, false)
                Wait(60)
                if IsEntityPlayingAnim(ped, dict, name, 3) then
                    SetTimeout(duration, function()
                        if DoesEntityExist(ped) then
                            StopAnimTask(ped, dict, name, 1.0)
                        end
                    end)
                    return
                end
            end
        end
    end)
end

-- Seatbelt ------------------------------------------------------------------

local function playSeatbeltFeedback(buckled)
    local feedback = Config.SeatbeltFeedback or {}

    if feedback.sound ~= false then
        local sound = (buckled and feedback.buckleSound) or feedback.unbuckleSound or {}
        PlaySoundFrontend(-1, sound.name or "SELECT", sound.set or "HUD_FRONTEND_DEFAULT_SOUNDSET", true)
    end

    if feedback.animation ~= false then
        local animation = (buckled and feedback.buckle) or feedback.unbuckle
        if animation then
            playAnim({
                dict = animation.dict,
                names = animation.names,
                name = animation.name,
                blendIn = animation.blendIn or feedback.blendIn or 8.0,
                blendOut = animation.blendOut or feedback.blendOut or -8.0,
                duration = animation.duration or feedback.duration or 850,
                flag = animation.flag or feedback.flag or 48
            })
        end
    end
end

local function toggleSeatbelt()
    if not IsPedInAnyVehicle(PlayerPedId(), false) then
        return
    end
    seatbelt = not seatbelt
    playSeatbeltFeedback(seatbelt)
    SendNUIMessage({ action = "status", seatbelt = seatbelt })
end

local function setVehicleEngineState(vehicle, on)
    if vehicle == 0 or GetPedInVehicleSeat(vehicle, -1) ~= PlayerPedId() then
        return
    end
    SetVehicleEngineOn(vehicle, on, true, not on)
    SendNUIMessage({ action = "status", engine = on })
end

-- Minimap layout ------------------------------------------------------------

local function applyDefaultMinimapLayout()
    SetMinimapClipType(0)
    for _, component in ipairs(DEFAULT_MINIMAP_LAYOUT) do
        SetMinimapComponentPosition(component.name, component.alignX, component.alignY, component.x, component.y, component.width, component.height)
    end
end

local function unlockMinimap()
    if not radarLocked then
        return
    end
    UnlockMinimapAngle()
    UnlockMinimapPosition()
    radarLocked = false
end

-- Loads compass-frame.png as a runtime texture and swaps it in for GTA's round
-- masks. Falls back to the shipped texture dict; returns false if neither.
local function loadRadarMask()
    if not radarMaskTxd then
        if CreateRuntimeTxd and CreateRuntimeTextureFromImage then
            local txdName = GetCurrentResourceName() .. "_radar"
            local txd = CreateRuntimeTxd(txdName)
            local texture = txd and CreateRuntimeTextureFromImage(txd, RADAR_MASK_NAME, RADAR_MASK_FILE)
            if texture and texture ~= 0 then
                radarMaskTxd = txdName
            end
        end
    end

    if radarMaskTxd then
        AddReplaceTexture("platform:/textures/graphics", "radarmasksm", radarMaskTxd, RADAR_MASK_NAME)
        AddReplaceTexture("platform:/textures/graphics", "radarmask1g", radarMaskTxd, RADAR_MASK_NAME)
        return true
    end

    RequestStreamedTextureDict(TEXTURE_DICT, false)
    if HasStreamedTextureDictLoaded(TEXTURE_DICT) then
        AddReplaceTexture("platform:/textures/graphics", "radarmasksm", TEXTURE_DICT, "radarmasksm")
        AddReplaceTexture("platform:/textures/graphics", "radarmask1g", TEXTURE_DICT, "radarmasksm")
        return true
    end
    return false
end

-- Fits the native map components to the mask the NUI measured.
local function applyRadarLayout()
    SetMinimapClipType(1)

    local maskScale = Config.RadarMaskScale or 1.0
    local offsetX = Config.RadarMaskOffsetX or 0.0
    local offsetY = Config.RadarMaskOffsetY or 0.0

    local x, y, width, height = HudPreferences.MinimapRadarRect(maskScale, offsetX, offsetY)
    if Config.RadarClipRoute ~= false then
        local circleX, circleY, circleWidth, circleHeight = HudPreferences.MinimapCircleRect(maskScale, offsetX, offsetY)
        SetMinimapComponentPosition("minimap", "L", "T", circleX, circleY, circleWidth, circleHeight)
    else
        SetMinimapComponentPosition("minimap", "L", "T", x, y, width, height)
    end
    SetMinimapComponentPosition("minimap_mask", "L", "T", x, y, width, height)
    SetMinimapComponentPosition("minimap_blur", "L", "T", x, y, width, height)
end

-- Briefly opens the big map to force GTA to rebuild the minimap textures, which
-- makes the freshly fitted mask/route take effect.
local function refreshMinimapBigmap()
    if bigmapRefreshRunning or IsPauseMenuActive() then
        return
    end
    bigmapRefreshRunning = true
    applyRadarLayout()
    DisplayRadar(false)
    SetRadarBigmapEnabled(true, false)
    Wait(50)
    SetRadarBigmapEnabled(false, false)
    applyRadarLayout()
    DisplayRadar(isHudVisible() and showMinimap())
    bigmapRefreshRunning = false
end

-- Reacts to a screen geometry change (resolution, HUD scale, safe zone).
AddEventHandler("karma-hud-v:screenChanged", function()
    screenChangeGeneration = screenChangeGeneration + 1
    local generation = screenChangeGeneration
    CreateThread(function()
        while true do
            if generation ~= screenChangeGeneration then
                break
            end
            if not IsPauseMenuActive() and minimapReady then
                break
            end
            Wait(100)
        end
        if generation ~= screenChangeGeneration then
            return
        end
        Wait(350)
        for i = 1, 6 do
            if generation == screenChangeGeneration and not IsPauseMenuActive() then
                if loadRadarMask() then
                    applyRadarLayout()
                    if i == 1 or i == 6 then
                        refreshMinimapBigmap()
                    end
                end
            else
                return
            end
            Wait(350)
        end
    end)
end)

AddEventHandler("karma-hud-v:applyMinimapLayout", function()
    if not minimapReady then
        return
    end
    applyRadarLayout()
    radarLayoutGeneration = radarLayoutGeneration + 1
    local generation = radarLayoutGeneration
    CreateThread(function()
        Wait(250)
        while true do
            if generation ~= radarLayoutGeneration then
                break
            end
            if not IsPauseMenuActive() then
                break
            end
            Wait(100)
        end
        if generation == radarLayoutGeneration and minimapReady then
            refreshMinimapBigmap()
        end
    end)
end)

-- Blocking setup: loads the mask and the minimap scaleform, then marks the
-- radar ready. Runs once per session.
local maskTimeoutWarned = false  -- the caller retries forever; say it once
local function setupMinimap()
    if minimapReady or minimapLoading then
        return
    end
    minimapLoading = true

    local deadline = GetGameTimer() + MINIMAP_LOAD_TIMEOUT
    while not loadRadarMask() do
        if deadline < GetGameTimer() then
            if not maskTimeoutWarned then
                maskTimeoutWarned = true
                print(("[karma-hud-v] Timed out loading \"%s\" and the \"%s\" texture dict; keeping the default square minimap and retrying in the background.")
                    :format(RADAR_MASK_FILE, TEXTURE_DICT))
            end
            minimapLoading = false
            return
        end
        Wait(50)
    end

    applyRadarLayout()
    DisplayRadar(false)
    SetRadarBigmapEnabled(true, false)
    Wait(50)
    SetRadarBigmapEnabled(false, false)
    SetMinimapClipType(1)
    DisplayRadar(isHudVisible() and showMinimap())

    local scaleform = RequestScaleformMovie("minimap")
    minimapScaleform = scaleform
    local scaleformDeadline = GetGameTimer() + MINIMAP_LOAD_TIMEOUT
    while not HasScaleformMovieLoaded(minimapScaleform) do
        if scaleformDeadline < GetGameTimer() then
            -- Only the pip suppression needs it, so carry on without it. A
            -- return here left the radar never ready and re-ran the whole
            -- setup (and its bigmap flicker) every few seconds.
            print("[karma-hud-v] Timed out loading the minimap scaleform; stock health/armour pips may still show on the map.")
            minimapScaleform = nil
            break
        end
        Wait(0)
    end

    minimapLoading = false
    minimapReady = true
end

AddEventHandler("onResourceStop", function(resource)
    if resource ~= GetCurrentResourceName() then
        return
    end
    clearScreenEffects(true)
    restoreAllBlips()
    RemoveReplaceTexture("platform:/textures/graphics", "radarmasksm")
    RemoveReplaceTexture("platform:/textures/graphics", "radarmask1g")
    unlockMinimap()
    if minimapScaleform then
        SetScaleformMovieAsNoLongerNeeded(minimapScaleform)
        minimapScaleform = nil
    end
    if minimapReady then
        applyDefaultMinimapLayout()
    end
end)

-- Keeps the round mask from being drawn over by stock blips, and hides blips
-- that fall outside the radar range.
CreateThread(function()
    local tick = 0
    if not Config.HideMinimapBlips then
        Wait(2000)
        pcall(restoreOneTimeBlipDisplay)
    end
    while true do
        Wait(100)
        tick = tick + 1
        if tick % 5 == 0 then
            pcall(hideNorthRadarBlip)
            if Config.HideMinimapBlips then
                pcall(hideNonWaypointBlips)
            end
        end
        pruneHiddenBlips()
        if isHudVisible() then
            if showNavigation() then
                pcall(updateBlipVisibility, GetEntityCoords(PlayerPedId()))
            end
        else
            if next(hiddenBlipDisplays) then
                restoreAllBlips()
            end
        end
    end
end)

-- Waypoint watcher ----------------------------------------------------------

-- A compact signature for "which waypoint is set", used to detect changes.
local function getWaypointState()
    if not IsWaypointActive() then
        return "off"
    end
    local blip = GetFirstBlipInfoId(BLIP_TYPE_WAYPOINT)
    if not DoesBlipExist(blip) then
        return "missing"
    end
    local coords = GetBlipCoords(blip)
    return ("on:%d:%d"):format(math.floor(coords.x + 0.5), math.floor(coords.y + 0.5))
end

CreateThread(function()
    local lastState = "off"
    local lastRefresh = 0
    while true do
        Wait(100)
        if minimapReady then
            local state = getWaypointState()
            if state ~= lastState then
                lastState = state
                Wait(150)
                if minimapReady then
                    refreshMinimapBigmap()
                    for _ = 1, 12 do
                        applyRadarLayout()
                        Wait(50)
                    end
                end
            elseif state ~= "off" and state ~= "missing" then
                if GetGameTimer() - lastRefresh > 250 then
                    lastRefresh = GetGameTimer()
                    applyRadarLayout()
                    SetMinimapClipType(1)
                end
            end
        end
    end
end)

-- Locks the radar to the player and re-fits it whenever the world changes.
CreateThread(function()
    local nextLayoutAt = 0
    while true do
        Wait(0)
        if minimapReady then
            if isHudVisible() and showMinimap() and not isPauseMenuOpen() then
                if Config.RadarLockToPlayer ~= false then
                    local coords = GetEntityCoords(PlayerPedId())
                    local now = GetGameTimer()
                    if nextLayoutAt <= now then
                        applyRadarLayout()
                        SetMinimapClipType(1)
                        nextLayoutAt = now + 500
                    end
                    SetRadarAsExteriorThisFrame()
                    if Config.RadarZoomDistance then
                        SetRadarZoomToDistance(Config.RadarZoomDistance)
                    end
                    LockMinimapPosition(coords.x, coords.y)
                    LockMinimapAngle(math.floor(GetGameplayCamRot(2).z + 0.5) % 360)
                    radarLocked = true
                end
            end
        else
            nextLayoutAt = 0
            unlockMinimap()
        end
    end
end)

CreateThread(function()
    while true do
        Wait(0)
        setPaused(isPauseMenuOpen())
    end
end)

-- Session / spawn bootstrap ------------------------------------------------

local function waitForPlayerReady()
    while not NetworkIsPlayerActive(PlayerId()) do
        Wait(100)
    end
    while GetIsLoadingScreenActive() do
        Wait(100)
    end
    while not IsScreenFadedIn() do
        Wait(100)
    end
    while not DoesEntityExist(PlayerPedId()) do
        Wait(100)
    end
    Wait(1500)
end

local function postSpawnMinimapRefresh()
    if not minimapReady then
        return
    end
    for _ = 1, 30 do
        applyRadarLayout()
        Wait(100)
    end
    refreshMinimapBigmap()
end

CreateThread(function()
    waitForPlayerReady()
    while not minimapReady do
        setupMinimap()
        if not minimapReady then
            Wait(1000)
        end
    end
    postSpawnMinimapRefresh()
end)

local function refreshAfterSpawn()
    CreateThread(function()
        Wait(1500)
        postSpawnMinimapRefresh()
    end)
end

local function onPlayerLoaded()
    playerLoaded = true
    lastStatusPayload = ""
    SendNUIMessage({ action = "visible", visible = isHudVisible() })
    DisplayRadar(isHudVisible() and showMinimap())
    refreshAfterSpawn()
end

local function onPlayerUnload()
    playerLoaded = false
    lastStatusPayload = ""
    SendNUIMessage({ action = "visible", visible = false })
    DisplayRadar(false)
end

AddEventHandler("playerSpawned", refreshAfterSpawn)
RegisterNetEvent("QBCore:Client:OnPlayerLoaded", onPlayerLoaded)
RegisterNetEvent("esx:playerLoaded", onPlayerLoaded)
RegisterNetEvent("QBCore:Client:OnPlayerUnload", onPlayerUnload)
RegisterNetEvent("esx:onPlayerLogout", onPlayerUnload)

-- Custom frameworks fire none of the events above, so a Config.GetHudPlayer
-- that returned nil when this script loaded (no character picked yet) used to
-- leave the HUD hidden for the whole session. Follow it instead.
if type(Config.GetHudPlayer) == "function" and Bridge.Framework ~= "qb" and Bridge.Framework ~= "esx" then
    CreateThread(function()
        while true do
            Wait(1000)
            local hasCharacter = Bridge.GetHudPlayer() ~= nil
            if hasCharacter and not playerLoaded then
                onPlayerLoaded()
            elseif not hasCharacter and playerLoaded then
                onPlayerUnload()
            end
        end
    end)
end

-- Main HUD update loop ------------------------------------------------------

CreateThread(function()
    while true do
        Wait(Config.UpdateInterval)

        local ped = PlayerPedId()
        local coords = GetEntityCoords(ped)

        local maxHealth = math.max(1, GetEntityMaxHealth(ped) - 100)
        local health = clamp((GetEntityHealth(ped) - 100) / maxHealth * 100, 0, 100)

        local maxArmour = (GetPlayerMaxArmour and GetPlayerMaxArmour(PlayerId())) or 100
        local armour = clamp(GetPedArmour(ped) / math.max(1, maxArmour) * 100, 0, 100)

        local oxygen, oxygenVisible = getOxygen(ped)

        local inVehicle = IsPedInAnyVehicle(ped, false)
        local vehicle = inVehicle and GetVehiclePedIsIn(ped, false) or 0

        if vehicle ~= lastVehicle then
            lastVehicle = vehicle
            seatbelt = false
            lastGear = nil
            lastGearAnimTime = 0
            SendNUIMessage({ action = "status", seatbelt = false })
        end

        local fuel = 0.0
        local electric = false
        local lights = 0
        local locked = false
        local engineOn = false
        if vehicle ~= 0 then
            fuel = getFuelLevel(vehicle)
            electric = isElectricVehicle(vehicle)

            local _, lightsOn, highBeamsOn = GetVehicleLightsState(vehicle)
            if highBeamsOn == 1 then
                lights = 2
            elseif lightsOn == 1 then
                lights = 1
            else
                lights = 0
            end

            locked = GetVehicleDoorLockStatus(vehicle) > 1
            engineOn = GetIsVehicleEngineRunning(vehicle)
        end

        local talking = KarmaChat.IsTalking()
        local stamina = clamp(100 - math.floor(GetPlayerSprintStaminaRemaining(PlayerId())), 0, 100)
        local street, crossing = getStreetNames(coords)
        local zone = getZoneName(coords)
        local waypointActive, waypointDistance, waypointUnit, waypointBearing, waypointOffRadar = getWaypointInfo(coords)

        local payload = {
            action = "update",
            visible = isHudVisible(),
            navigation = showNavigation(),
            speedometer = speedometerVisible,
            navBackdrop = HudPreferences.Option("navBackdrop", Config.NavigationTextBackdrop == true),
            controlsTimeout = Config.VehicleControlsTimeout or 0,
            controls = Config.VehicleControls,
            health = health,
            armor = armour,
            hunger = clampPercent(hunger),
            thirst = clampPercent(thirst),
            stamina = stamina,
            oxygen = oxygen,
            oxygenVisible = oxygenVisible,
            talking = talking,
            inVehicle = inVehicle,
            seatbelt = seatbelt,
            stress = stress,
            dev = devMode,
            fuel = fuel,
            electric = electric,
            fuelType = electric and "electric" or "gasoline",
            speedUnit = Config.UseMetricSpeed and "KMH" or "MPH",
            lights = lights,
            locked = locked,
            engine = engineOn,
            zone = zone,
            street = street,
            crossing = crossing,
            waypoint = waypointActive,
            waypointDistance = waypointDistance,
            waypointUnit = waypointUnit,
            waypointBearing = waypointBearing,
            waypointOffRadar = waypointOffRadar
        }

        local encoded = json.encode(payload)
        if encoded ~= lastStatusPayload then
            SendNUIMessage(json.decode(encoded))
            lastStatusPayload = encoded
        end

        DisplayRadar(isHudVisible() and showMinimap())
    end
end)

-- Stress gain ---------------------------------------------------------------

CreateThread(function()
    while true do
        Wait(250)
        local now = GetGameTimer()
        if now - lastStressGainTime >= (Config.StressGainCooldown or 5000) then
            local ped = PlayerPedId()
            if IsPedShooting(ped) then
                addStress(Config.StressGainShooting or 2)
                lastStressGainTime = now
            else
                local vehicle = GetVehiclePedIsIn(ped, false)
                if vehicle ~= 0 and GetPedInVehicleSeat(vehicle, -1) == ped then
                    if GetEntitySpeed(vehicle) * 3.6 >= (Config.StressSpeedThresholdKmh or 140.0) then
                        addStress(Config.StressGainDriving or 1)
                        lastStressGainTime = now
                    end
                end
            end
        end
    end
end)

-- Stress screen effects -----------------------------------------------------

-- Finds the first configured band containing `value`.
local function findBand(bands, value)
    if type(bands) ~= "table" then
        return nil
    end
    for _, band in ipairs(bands) do
        if value >= (band.min or 0) and value <= (band.max or 100) then
            return band
        end
    end
    return nil
end

local function getBlurDuration(config)
    local band = findBand(config.blurIntensity, stress)
    return tonumber(band and band.intensity or stress) or 1500
end

local function getEffectInterval(config)
    local band = findBand(config.effectInterval, stress)
    if not band then
        return 60000
    end
    local min = tonumber(band.timeoutMin) or 60000
    local max = tonumber(band.timeoutMax) or min
    if min >= max then
        return min
    end
    return math.random(min, max)
end

local function stressEffectsActive()
    local effects = Config.StressEffects or {}
    if effects.enabled == false then
        return false
    end
    if not isHudVisible() then
        return false
    end
    if isPauseMenuOpen() or IsNuiFocused() then
        return false
    end
    return not IsEntityDead(PlayerPedId())
end

local function blurOnce(duration)
    TriggerScreenblurFadeIn(1000.0)
    blurActive = true
    Wait(duration)
    TriggerScreenblurFadeOut(1000.0)
    blurActive = false
end

local function runStressEffects(config)
    if stress < 100 then
        blurOnce(getBlurDuration(config))
        return
    end

    local blurDuration = getBlurDuration(config)
    local cycles = math.random(2, 4)
    local shakeDuration = cycles * 1750
    local fadeOutMs = tonumber(config.fadeOutMs) or 200
    local fadeInMs = tonumber(config.fadeInMs) or 200

    blurOnce(blurDuration)

    local ped = PlayerPedId()
    if config.ragdoll ~= false and not IsPedRagdoll(ped) and IsPedOnFoot(ped) and not IsPedSwimming(ped) then
        local forward = GetEntityForwardVector(ped)
        SetPedToRagdollWithFall(ped, shakeDuration, shakeDuration, 1, forward.x, forward.y, forward.z, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
    end

    Wait(1000)
    for _ = 1, cycles do
        if not (stressEffectsActive() and stress >= 100) then
            return
        end
        Wait(750)
        DoScreenFadeOut(fadeOutMs)
        fadeActive = true
        Wait(1000)
        DoScreenFadeIn(fadeInMs)
        fadeActive = false
        blurOnce(blurDuration)
    end
end

CreateThread(function()
    while true do
        local effects = Config.StressEffects or {}
        local minForShaking = tonumber(effects.minForShaking) or 50
        if stressEffectsActive() and stress >= minForShaking then
            runStressEffects(effects)
            Wait(getEffectInterval(effects))
        else
            Wait(1000)
        end
    end
end)

CreateThread(function()
    local wasDead = false
    while true do
        Wait(250)
        local dead = IsEntityDead(PlayerPedId())
        if dead and not wasDead then
            clearScreenEffects(true)
        end
        wasDead = dead
    end
end)

-- Compass -------------------------------------------------------------------

CreateThread(function()
    while true do
        Wait(0)
        if isHudVisible() and showNavigation() then
            local heading = GetGameplayCamRot(2).z
            heading = (heading % 360.0 + 360.0) % 360.0
            heading = (360.0 - heading) % 360.0

            local snapped = math.floor(heading * 4 + 0.5) / 4
            if snapped >= 360.0 then
                snapped = 0.0
            end

            local delta
            if lastCompassHeading < 0 then
                delta = 1
            else
                delta = math.abs((snapped - lastCompassHeading + 540.0) % 360.0 - 180.0)
            end

            if delta >= 0.25 then
                SendNUIMessage({ action = "compass", heading = snapped })
                lastCompassHeading = snapped
            end
        else
            lastCompassHeading = -1
        end
    end
end)

-- Vehicle telemetry ---------------------------------------------------------

CreateThread(function()
    while true do
        Wait(0)
        local ped = PlayerPedId()
        local vehicle = GetVehiclePedIsIn(ped, false)

        if isHudVisible() and vehicle ~= 0 then
            local rpm = math.floor(math.max(0.0, math.min(1.0, GetVehicleCurrentRpm(vehicle))) * 1000 + 0.5) / 1000
            local speed = math.floor(GetEntitySpeed(vehicle) * (Config.UseMetricSpeed and 3.6 or 2.236936) * 10 + 0.5) / 10
            local gear = getGearLabel(vehicle)
            local electric = isElectricVehicle(vehicle)

            local gearAnim = Config.GearChangeAnimation or {}
            if gearAnim.enabled ~= false and GetPedInVehicleSeat(vehicle, -1) == ped then
                if lastGear ~= nil and gear ~= lastGear then
                    local now = GetGameTimer()
                    if (gearAnim.minSpeed or 1.0) <= GetEntitySpeed(vehicle)
                        and now - lastGearAnimTime >= (gearAnim.cooldown or 450) then
                        playAnim({
                            dict = gearAnim.dict,
                            names = gearAnim.names,
                            name = gearAnim.name,
                            blendIn = gearAnim.blendIn or 8.0,
                            blendOut = gearAnim.blendOut or -8.0,
                            duration = gearAnim.duration or 650,
                            flag = gearAnim.flag or 48
                        })
                        lastGearAnimTime = now
                    end
                end
                lastGear = gear
            end

            local signature = ("%.3f|%.1f|%s|%s"):format(rpm, speed, gear, electric and "1" or "0")
            if signature ~= lastVehiclePayload then
                SendNUIMessage({
                    action = "vehicle",
                    inVehicle = true,
                    rpm = rpm,
                    speed = speed,
                    gear = gear,
                    electric = electric,
                    fuelType = electric and "electric" or "gasoline",
                    speedUnit = Config.UseMetricSpeed and "KMH" or "MPH"
                })
                lastVehiclePayload = signature
            end
        else
            if lastVehiclePayload ~= "" then
                SendNUIMessage({
                    action = "vehicle",
                    inVehicle = false,
                    rpm = 0.0,
                    speed = 0,
                    gear = "N",
                    electric = false,
                    fuelType = "gasoline",
                    speedUnit = Config.UseMetricSpeed and "KMH" or "MPH"
                })
                lastVehiclePayload = ""
                lastGear = nil
            end
        end
    end
end)

-- Vehicle interactions (engine toggle, horn animation) ----------------------

local ENGINE_TOGGLE_CONTROL = 14
local HORN_CONTROL = 86

CreateThread(function()
    while true do
        local wait = 250
        local ped = PlayerPedId()
        local vehicle = GetVehiclePedIsIn(ped, false)

        if not HudPreferences.IsOpen() and isHudVisible() and vehicle ~= 0
            and GetPedInVehicleSeat(vehicle, -1) == ped then
            wait = 0

            if IsControlJustReleased(0, ENGINE_TOGGLE_CONTROL) then
                local now = GetGameTimer()
                if now > engineToggleCooldownUntil then
                    setVehicleEngineState(vehicle, not GetIsVehicleEngineRunning(vehicle))
                    engineToggleCooldownUntil = now + 450
                end
            end

            local hornAnim = Config.HornAnimation or {}
            local hornActive = (IsHornActive and IsHornActive(vehicle))
                or IsControlPressed(0, HORN_CONTROL)
                or IsDisabledControlPressed(0, HORN_CONTROL)

            if hornAnim.enabled ~= false and hornActive then
                if not hornHeld then
                    local now = GetGameTimer()
                    if now > hornCooldownUntil then
                        playAnim({
                            dict = hornAnim.dict,
                            names = hornAnim.names,
                            name = hornAnim.name,
                            blendIn = hornAnim.blendIn or 8.0,
                            blendOut = hornAnim.blendOut or -8.0,
                            duration = hornAnim.duration or 1000,
                            flag = hornAnim.flag or 49
                        })
                        hornCooldownUntil = now + (hornAnim.cooldown or 900)
                    end
                end
            end
            hornHeld = hornActive
        else
            hornHeld = false
        end

        Wait(wait)
    end
end)

-- Suppress the stock health/armour pips on the map and default HUD widgets ---

CreateThread(function()
    while true do
        Wait(0)
        if minimapScaleform then
            BeginScaleformMovieMethod(minimapScaleform, "SETUP_HEALTH_ARMOUR")
            ScaleformMovieMethodAddParamInt(3)
            EndScaleformMovieMethod()
        end
    end
end)

CreateThread(function()
    while true do
        Wait(0)
        if Config.HideDefaultHud then
            HideHudComponentThisFrame(6)
            HideHudComponentThisFrame(7)
            HideHudComponentThisFrame(8)
            HideHudComponentThisFrame(9)
        end
        if isHudVisible() and Config.ShowDefaultAmmo then
            DisplayHud(true)
            DisplayAmmoThisFrame(true)
            ShowHudComponentThisFrame(2)
            ShowHudComponentThisFrame(20)
            ShowHudComponentThisFrame(22)
        end
    end
end)

-- Commands / events / exports ----------------------------------------------

RegisterCommand("seatbelt", toggleSeatbelt, false)
RegisterKeyMapping("seatbelt", "Toggle seatbelt", "keyboard", "B")

local function applyNeeds(hungerValue, thirstValue)
    if hungerValue ~= nil then
        hunger = clampPercent(hungerValue)
    end
    if thirstValue ~= nil then
        thirst = clampPercent(thirstValue)
    end
end

RegisterNetEvent("hud:client:UpdateNeeds", applyNeeds)
Bridge.OnNeedsUpdate(applyNeeds)

RegisterCommand("karmahud", function()
    hudVisible = not hudVisible
    setHudVisible(hudVisible)
end, false)

RegisterCommand("dev", function()
    devMode = not devMode
    SendNUIMessage({ action = "status", dev = devMode })
end, false)

RegisterCommand("speedunit", function(_, args)
    local unit = args[1]
    if unit then
        unit = string.lower(unit)
    end
    if unit == "kmh" then
        setSpeedUnit(true)
    elseif unit == "mph" then
        setSpeedUnit(false)
    else
        setSpeedUnit(not Config.UseMetricSpeed)
    end
end, false)
RegisterKeyMapping("speedunit", "Toggle speed unit (MPH/KMH)", "keyboard", "")

RegisterNetEvent("karma-hud-v:setVisible", setHudVisible)
RegisterNetEvent("karma-hud-v:setNavigationVisible", setNavigationVisible)
RegisterNetEvent("karma-hud-v:setSpeedometerVisible", setSpeedometerVisible)

RegisterNetEvent("karma-hud-v:updateStatus", function(status)
    if type(status) ~= "table" then
        return
    end
    -- Fold values this file owns into its own state. Otherwise the next
    -- "update" frame carries the old number and puts it straight back, so
    -- SetStatus({ hunger = 40 }) only flickered.
    if status.stress ~= nil then
        stress = clampPercent(status.stress)
        status.stress = stress
    end
    if status.hunger ~= nil or status.thirst ~= nil then
        applyNeeds(status.hunger, status.thirst)
        status.hunger, status.thirst = hunger, thirst
    end
    if type(status.seatbelt) == "boolean" then
        seatbelt = status.seatbelt
    end
    status.action = "status"
    SendNUIMessage(status)
end)

RegisterNetEvent("karma-hud-v:setStress", setStress)
RegisterNetEvent("karma-hud-v:addStress", addStress)

-- Clear stress automatically on revive.
if Config.ClearStressOnRevive ~= false then
    local registered = {}
    for _, eventName in ipairs(Config.ReviveEvents or {}) do
        if type(eventName) == "string" and eventName ~= "" and not registered[eventName] then
            registered[eventName] = true
            pcall(RegisterNetEvent, eventName)
            AddEventHandler(eventName, function()
                setStress(0)
            end)
        end
    end
end

exports("SetVisible", setHudVisible)
exports("showHUD", function()
    setHudVisible(true)
end)
exports("hideHUD", function()
    setHudVisible(false)
end)
exports("SetStatus", function(status)
    TriggerEvent("karma-hud-v:updateStatus", status)
end)
exports("SetSpeedUnit", setSpeedUnit)
exports("SetStress", setStress)
exports("AddStress", addStress)
exports("DecreaseStress", decreaseStress)
exports("RemoveStress", function()
    setStress(0)
end)
exports("GetStress", function()
    return stress
end)
exports("ResetStress", function()
    setStress(0)
end)
exports("SetNavigationVisible", setNavigationVisible)
exports("showCompass", function()
    setNavigationVisible(true)
end)
exports("hideCompass", function()
    setNavigationVisible(false)
end)
exports("SetSpeedometerVisible", setSpeedometerVisible)
exports("showSpeedometer", function()
    setSpeedometerVisible(true)
end)
exports("hideSpeedometer", function()
    setSpeedometerVisible(false)
end)