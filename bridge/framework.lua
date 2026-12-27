-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - framework bridge.
--
-- QBox/QBCore and ESX are wired up automatically below. For anything else
-- ('custom'):
--   * Config.GetHudPlayer (config.lua) supplies the character. The HUD stays
--     hidden until it returns one, and hides again if it returns nil.
--   * Feed hunger/thirst in yourself, from any client script:
--       TriggerEvent('hud:client:UpdateNeeds', hunger, thirst)
--     from the server:
--       TriggerClientEvent('hud:client:UpdateNeeds', source, hunger, thirst)
--     or through the export:
--       exports['karma-hud-v']:SetStatus({ hunger = 80, thirst = 65 })
--     Values are 0-100; pass nil for one you are not changing.

Bridge = {}

local function isResourceRunning(resourceName)
    local state = GetResourceState(resourceName)
    return state == 'started' or state == 'starting'
end

local function detectFramework()
    if Config.Framework and Config.Framework ~= 'auto' then
        return Config.Framework
    end

    if isResourceRunning('qbx_core') or isResourceRunning('qb-core') then
        return 'qb'
    end

    if isResourceRunning('es_extended') then
        return 'esx'
    end

    return 'custom'
end

Bridge.Framework = detectFramework()

-- Shared framework objects, fetched once. GetHudPlayer runs every second, and
-- each export call copies the whole object across the resource boundary
-- (QBCore's carries every shared item, vehicle and job). The functions on the
-- cached copy still call into the live core, so the data stays current.
local qbCore, esxObject

function Bridge.GetHudPlayer()
    local ok, player = pcall(function()
        if type(Config.GetHudPlayer) == 'function' then return Config.GetHudPlayer() end
        if Bridge.Framework == 'qb' then
            local data
            if isResourceRunning('qbx_core') then
                data = exports['qbx_core']:GetPlayerData()
            else
                qbCore = qbCore or exports['qb-core']:GetCoreObject()
                data = qbCore.Functions.GetPlayerData()
            end
            if not data or not data.citizenid then return nil end
            return { id = data.citizenid, cash = data.money and data.money.cash, bank = data.money and data.money.bank }
        elseif Bridge.Framework == 'esx' then
            esxObject = esxObject or exports['es_extended']:getSharedObject()
            local data = esxObject.GetPlayerData()
            if not data or not data.identifier then return nil end
            local cash, bank = data.money, nil
            for _, account in pairs(data.accounts or {}) do
                if account.name == 'money' then cash = account.money end
                if account.name == 'bank' then bank = account.money end
            end
            return { id = data.identifier, cash = cash, bank = bank }
        end
        return { id = 'local' }
    end)
    if not ok then
        -- A restarted core leaves the cached functions dead; fetch it again.
        qbCore, esxObject = nil, nil
    end
    if ok and type(player) == 'table' and type(player.id) == 'string' and player.id ~= '' then return player end
    return nil
end

local function isLocalPlayerBag(bagName)
    return bagName == ('player:%s'):format(GetPlayerServerId(PlayerId()))
end

-- QBCore/QBox: both sync hunger/thirst onto the player's state bag under
-- these exact names, so the same code path covers either core.
local function qbGetNeeds()
    local playerState = LocalPlayer.state
    return playerState.hunger or 100, playerState.thirst or 100
end

local function qbOnNeedsUpdate(callback)
    AddStateBagChangeHandler('hunger', nil, function(bagName, _, value)
        if not isLocalPlayerBag(bagName) then return end
        callback(value, nil)
    end)

    AddStateBagChangeHandler('thirst', nil, function(bagName, _, value)
        if not isLocalPlayerBag(bagName) then return end
        callback(nil, value)
    end)
end

-- ESX has no built-in hunger/thirst; the near-universal convention is the
-- esx_status resource. If your server uses a different status resource or a
-- fork with different field names, this is the block to edit.
local function esxGetStatus(name)
    local ok, status = pcall(function() return exports['esx_status']:getStatus(name) end)
    if ok and type(status) == 'table' and type(status.percent) == 'number' then
        return status.percent
    end
    return 100
end

local function esxGetNeeds()
    return esxGetStatus('hunger'), esxGetStatus('thirst')
end

local function esxOnNeedsUpdate(callback)
    AddEventHandler('esx_status:onTick', function(statuses)
        local hunger, thirst
        for _, status in ipairs(statuses or {}) do
            if status.name == 'hunger' then
                hunger = status.percent
            elseif status.name == 'thirst' then
                thirst = status.percent
            end
        end
        if hunger ~= nil or thirst ~= nil then
            callback(hunger, thirst)
        end
    end)
end

function Bridge.GetNeeds()
    if Bridge.Framework == 'qb' then
        return qbGetNeeds()
    end

    if Bridge.Framework == 'esx' then
        return esxGetNeeds()
    end

    return 100, 100
end

function Bridge.OnNeedsUpdate(callback)
    if Bridge.Framework == 'qb' then
        qbOnNeedsUpdate(callback)
    elseif Bridge.Framework == 'esx' then
        esxOnNeedsUpdate(callback)
    end
    -- 'custom': nothing to auto-wire, see the file header for how to feed
    -- needs in manually.
end
