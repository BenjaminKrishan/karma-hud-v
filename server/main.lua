-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - server side.
--
-- Stress lives on each player's client (see client/main.lua), so the server only
-- exposes the admin commands and forwards them to the target player's HUD:
--   /addstress <id> <percent>
--   /removestress [id]

local function isResourceRunning(resourceName)
    local state = GetResourceState(resourceName)
    return state == 'started' or state == 'starting'
end

local Framework = 'custom'
if Config.Framework and Config.Framework ~= 'auto' then
    Framework = Config.Framework
elseif isResourceRunning('qbx_core') or isResourceRunning('qb-core') then
    Framework = 'qb'
elseif isResourceRunning('es_extended') then
    Framework = 'esx'
end

-- Framework shared objects, fetched once. Every export call copies the whole
-- object across the resource boundary (QBCore's includes all shared items,
-- vehicles and players), and the chat command list runs this check each time
-- a player opens the chat. Cleared on error so a restarted core is re-fetched.
local qbCore, esxObject

-- QBCore/QBox and ESX keep their own permission tables; mirror the client-side
-- bridge so admins are detected without any extra setup.
local function hasFrameworkAdmin(src)
    if Framework == 'qb' then
        local ok, allowed = pcall(function()
            if isResourceRunning('qbx_core') then
                return exports.qbx_core:HasPermission(src, 'admin')
                    or exports.qbx_core:HasPermission(src, 'god')
            end
            qbCore = qbCore or exports['qb-core']:GetCoreObject()
            return qbCore.Functions.HasPermission(src, 'admin')
                or qbCore.Functions.HasPermission(src, 'god')
        end)
        if not ok then qbCore = nil end
        return ok and allowed == true
    end

    if Framework == 'esx' then
        local ok, allowed = pcall(function()
            esxObject = esxObject or exports.es_extended:getSharedObject()
            local player = esxObject.GetPlayerFromId(src)
            local group = player and player.getGroup and player.getGroup()
            return group == 'admin' or group == 'superadmin'
        end)
        if not ok then esxObject = nil end
        return ok and allowed == true
    end

    return false
end

local function hasPermission(src, commandName)
    -- The server console (src 0) is the host, so it is always allowed.
    if src == 0 then
        return true
    end
    local settings = Config.StressCommands or {}
    if settings.acePermission == false then
        return true
    end
    if type(settings.acePermission) == 'string' and settings.acePermission ~= '' then
        return IsPlayerAceAllowed(src, settings.acePermission)
    end
    if IsPlayerAceAllowed(src, 'group.admin') or IsPlayerAceAllowed(src, 'group.superadmin') then
        return true
    end
    -- Not 'command.<name>': these commands are registered unrestricted (so the
    -- framework check below gets to run), and FiveM grants 'command.<name>' to
    -- builtin.everyone for every unrestricted command, so that check let every
    -- player through. The bare 'command' ACE is the usual all-commands admin
    -- grant (add_ace group.admin command allow). To hand these to another
    -- group, set Config.StressCommands.acePermission instead.
    if IsPlayerAceAllowed(src, 'command') then
        return true
    end
    return hasFrameworkAdmin(src)
end

-- chat:addMessage is the standard event every chat resource listens to, so
-- in-game feedback still arrives when Config.Chat is off because another chat
-- resource is running. Only the console prints.
local function notify(src, message, color)
    if src == 0 then
        print(('[karma-hud-v] %s'):format(message))
        return
    end
    TriggerClientEvent('chat:addMessage', src, {
        color = color or { 255, 255, 255 },
        args = { '[HUD]', message }
    })
end

-- Commands listed here are gated by a custom rule instead of a plain
-- 'command.<name>' ACE. server/chat.lua consults this table so the chat command
-- list shows exactly what a player is allowed to run.
KarmaHudCommandAccess = KarmaHudCommandAccess or {}

local function registerStressCommands()
    local settings = Config.StressCommands or {}
    if settings.enabled == false then
        return
    end

    local addName = settings.add or 'addstress'
    local removeName = settings.remove or 'removestress'

    RegisterCommand(addName, function(src, args)
        if not hasPermission(src, addName) then
            notify(src, 'You do not have permission to use this command.', { 255, 80, 80 })
            return
        end

        local target = tonumber(args[1])
        local amount = tonumber(args[2])
        if not target or not amount then
            notify(src, ('Usage: /%s <id> <percent>'):format(addName), { 255, 200, 80 })
            return
        end

        local name = GetPlayerName(target)
        if not name then
            notify(src, ('Player %s is not connected.'):format(tostring(args[1])), { 255, 80, 80 })
            return
        end

        TriggerClientEvent('karma-hud-v:addStress', target, amount)
        notify(src, ('Added %s stress to %s.'):format(amount, name), { 120, 255, 120 })
    end, false)

    RegisterCommand(removeName, function(src, args)
        if not hasPermission(src, removeName) then
            notify(src, 'You do not have permission to use this command.', { 255, 80, 80 })
            return
        end

        -- No id given: default to the caller, but the console has no "self".
        local target = tonumber(args[1])
        if not target then
            if src == 0 then
                notify(src, ('Usage: /%s <id>'):format(removeName), { 255, 200, 80 })
                return
            end
            target = src
        end

        local name = GetPlayerName(target)
        if not name then
            notify(src, ('Player %s is not connected.'):format(target), { 255, 80, 80 })
            return
        end

        TriggerClientEvent('karma-hud-v:setStress', target, 0)
        notify(src, ('Cleared stress for %s.'):format(name), { 120, 255, 120 })
    end, false)

    -- Let the chat command list reuse the same permission rule as the commands.
    KarmaHudCommandAccess[addName] = function(src)
        return hasPermission(src, addName)
    end
    KarmaHudCommandAccess[removeName] = function(src)
        return hasPermission(src, removeName)
    end
end

registerStressCommands()