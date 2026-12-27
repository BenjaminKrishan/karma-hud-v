-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - preferences / layout editor.
--
-- Settings are stored per character in KVP under a key that includes the server
-- endpoint, so the same client on different servers keeps separate profiles.

HudPreferences = {}

local settings = { version = 1, options = {}, layout = {} }  -- active profile
local profileId = nil        -- character id the profile belongs to
local settingsKey = nil      -- KVP key the profile is saved under
local isOpen = false
local isEditing = false
local nuiReady = false
local lastActivity = 0
local defaultOptions = nil   -- cached result of getDefaults()
local lastMoneyPayload = nil -- last money JSON, used to skip identical updates

-- Allowed per-element scale range, keyed by element name.
local SCALE_BOUNDS = {
    minimap = { 0.75, 1.35 },
    playerStatus = { 0.5, 1.75 },
    stamina = { 0.5, 1.75 },
    speedometer = { 0.5, 1.75 },
    location = { 0.5, 1.75 },
    money = { 0.5, 1.75 },
    vehicleControls = { 0.5, 1.75 }
}

local function getDefaults()
    if not defaultOptions then
        defaultOptions = {
            hud = true,
            playerStatus = true,
            stamina = true,
            speedometer = true,
            minimap = true,
            compass = true,
            heading = true,
            location = true,
            money = false,
            waypoint = true,
            vehicleControls = true,
            navBackdrop = Config.NavigationTextBackdrop == true,
            -- Was `not Config.HudSettings`, which is always false because
            -- HudSettings is a table, so snapToGrid was never honoured.
            snap = (Config.HudSettings or {}).snapToGrid ~= false,
            safeArea = 0,
            speedUnit = Config.UseMetricSpeed and 'KMH' or 'MPH'
        }
    end
    return defaultOptions
end

-- Clamps a finite number into range; returns nil for anything else.
local function clampNumber(value, min, max)
    if type(value) ~= 'number' or value ~= value or value == math.huge or value == -math.huge then
        return nil
    end
    return math.max(min, math.min(max, value))
end

-- Normalizes an arbitrary settings table into the shape the NUI expects,
-- dropping unknown values and clamping everything else.
local function sanitize(raw)
    if type(raw) ~= 'table' or not raw then
        raw = {}
    end

    local out = { version = 1, options = {}, layout = {} }
    local optionsIn = (type(raw.options) == 'table' and raw.options) or {}

    for key, default in pairs(getDefaults()) do
        if type(default) == 'boolean' then
            -- Not `cond and value or default`: when value is false that idiom
            -- falls through to the default, so every option a player switched
            -- off came back on as soon as it was saved or previewed.
            local value = optionsIn[key]
            if type(value) == 'boolean' then
                out.options[key] = value
            else
                out.options[key] = default
            end
        end
    end

    local speedUnit = optionsIn.speedUnit
    if speedUnit ~= 'MPH' and speedUnit ~= 'KMH' then
        speedUnit = getDefaults().speedUnit
    end
    out.options.speedUnit = speedUnit

    out.options.safeArea = clampNumber(optionsIn.safeArea, 0, 10) or 0

    if type(raw.layout) == 'table' then
        for element, bounds in pairs(SCALE_BOUNDS) do
            local entry = raw.layout[element]
            if type(entry) == 'table' then
                local x = clampNumber(entry.x, 0, 1)
                local y = clampNumber(entry.y, 0, 1)
                local scale = clampNumber(entry.scale, bounds[1], bounds[2])
                if x and y and scale then
                    out.layout[element] = { x = x, y = y, scale = scale }
                end
            end
        end
    end

    return out
end

function HudPreferences.Option(key, default)
    local value = settings.options[key]
    if value == nil then
        return default
    end
    return value
end

function HudPreferences.IsEditing()
    return isEditing
end

function HudPreferences.IsOpen()
    return isOpen
end

local function applySpeedUnit()
    Config.UseMetricSpeed = settings.options.speedUnit == 'KMH'
end

local function buildSettingsPayload()
    return {
        ok = true,
        action = 'hudSettingsLoad',
        profile = profileId,
        settings = settings,
        defaults = getDefaults()
    }
end

local function close()
    isEditing = false
    isOpen = false
    SetNuiFocus(false, false)
    SetNuiFocusKeepInput(false)
    SendNUIMessage({ action = 'hudSettingsClose' })
end

HudPreferences.Close = close

-- Loads (or reloads) the profile whenever the active character changes.
-- Returns the framework player so callers can reuse it.
local function loadProfile()
    local player = Bridge.GetHudPlayer()
    local characterId = player and player.id and player.id:sub(1, 128) or nil

    if characterId ~= profileId then
        if isOpen then
            close()
        end

        profileId = characterId
        local key
        if profileId then
            key = ('karma-hud-v:settings:%s:%s'):format(GetCurrentServerEndpoint() or 'local', profileId)
        end
        settingsKey = key

        local encoded = settingsKey and GetResourceKvpString(settingsKey)
        local ok, decoded = false, nil
        if encoded and #encoded <= 16000 then
            ok, decoded = pcall(json.decode, encoded)
        end

        settings = sanitize((ok and decoded) or {})
        applySpeedUnit()
        TriggerEvent('karma-hud-v:applyMinimapLayout')

        if nuiReady then
            SendNUIMessage(buildSettingsPayload())
        end
    end

    return player
end

-- True once both the character and the framework player are available.
local function characterReady()
    return profileId ~= nil and Bridge.GetHudPlayer() ~= nil
end

RegisterNUICallback('hudSettingsReady', function(_, cb)
    if isOpen then
        close()
    end
    nuiReady = true
    lastMoneyPayload = nil
    loadProfile()
    cb(buildSettingsPayload())
end)

RegisterNUICallback('hudSaveSettings', function(data, cb)
    if not characterReady() then
        cb({ ok = false, error = 'Character changed; reopen HUD settings.' })
        return
    end

    settings = sanitize(data.settings)
    applySpeedUnit()
    SetResourceKvp(settingsKey, json.encode(settings))
    cb({ ok = true })
end)

RegisterNUICallback('hudPreviewSettings', function(data, cb)
    if not characterReady() then
        cb({ ok = false, error = 'Character is not ready.' })
        return
    end

    settings.options = sanitize({ options = data.options }).options
    applySpeedUnit()
    cb({ ok = true })
end)

HudPreferences.MinimapRect = HudScreen.MinimapRect
HudPreferences.MinimapRadarRect = HudScreen.MinimapRadarRect
HudPreferences.MinimapCircleRect = HudScreen.MinimapCircleRect

RegisterNUICallback('hudEditorMode', function(data, cb)
    -- The NUI sends { editing = true } on open and { editing = false } on DONE;
    -- both are tables, so the flag itself has to be read.
    isEditing = isOpen and type(data) == 'table' and data.editing == true
    cb({ ok = true })
end)

RegisterNUICallback('hudCloseSettings', function(_, cb)
    close()
    cb({ ok = true })
end)

RegisterNUICallback('hudSettingsHeartbeat', function(_, cb)
    lastActivity = GetGameTimer()
    cb({ ok = true })
end)

local function open()
    if not (nuiReady and profileId and not IsPauseMenuActive()) then
        return
    end
    if isOpen then
        close()
        return
    end
    if KarmaChat then
        KarmaChat.Close()
    end

    isOpen = true
    lastActivity = GetGameTimer()
    SendNUIMessage(buildSettingsPayload())
    SendNUIMessage({ action = 'hudSettingsOpen' })
    SetNuiFocus(true, true)
    SetNuiFocusKeepInput(false)
end

local hudSettingsConfig = Config.HudSettings or {}
RegisterCommand(hudSettingsConfig.command or 'hudsettings', open, false)
RegisterKeyMapping(hudSettingsConfig.command or 'hudsettings', 'HUD settings and layout', 'keyboard', hudSettingsConfig.key or 'F7')

RegisterNetEvent('karma-hud-v:openSettings', open)
RegisterNetEvent('QBCore:Client:OnPlayerUnload', close)
RegisterNetEvent('esx:onPlayerLogout', close)

exports('OpenSettings', open)

AddEventHandler('karma-hud-v:preferencesSpeedUnit', function(useMetric)
    settings.options.speedUnit = useMetric and 'KMH' or 'MPH'
    if settingsKey then
        SetResourceKvp(settingsKey, json.encode(settings))
    end
    SendNUIMessage({ action = 'hudSettingsSpeedUnit', speedUnit = settings.options.speedUnit })
end)

AddEventHandler('onResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        close()
    end
end)

-- While the editor is open the game must not receive any input; it also
-- auto-closes if the player goes idle for 15 seconds.
CreateThread(function()
    while true do
        if isOpen then
            DisableAllControlActions(0)
            DisableAllControlActions(1)
            DisableAllControlActions(2)
            if not IsPauseMenuActive() and GetGameTimer() - lastActivity > 15000 then
                close()
            end
            Wait(0)
        else
            Wait(200)
        end
    end
end)

-- Pushes cash/bank to the NUI once a second while they change.
CreateThread(function()
    while true do
        local player = loadProfile()
        local payload = {
            action = 'hudMoney',
            available = player ~= nil,
            cash = player and clampNumber(player.cash, 0, 1e15) or 0,
            bank = player and clampNumber(player.bank, 0, 1e15) or 0
        }
        local encoded = json.encode(payload)
        if nuiReady and encoded ~= lastMoneyPayload then
            lastMoneyPayload = encoded
            SendNUIMessage(payload)
        end
        Wait(1000)
    end
end)