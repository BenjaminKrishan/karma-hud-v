-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - integrated chat.
--
-- Replaces the native text chat with the NUI panel. Set Config.Chat.enabled to
-- false in config.lua to leave another chat resource alone; in that case only a
-- no-op API is exposed.

KarmaChat = {}

local chatConfig = Config.Chat or {}

if chatConfig.enabled == false then
    function KarmaChat.IsTalking()
        local playerId = PlayerId()
        if NetworkIsPlayerTalking(playerId) then
            return true
        end
        if type(MumbleIsPlayerTalking) == 'function' then
            return MumbleIsPlayerTalking(playerId)
        end
        return false
    end

    function KarmaChat.Close() end

    function KarmaChat.SetVisible(_) end

    return
end

local isOpen = false
local nuiReady = false
local visible = true
local lastActivity = 0
local pendingMessages = {}

SetTextChatEnabled(false)

-- Forwards a message to the NUI, queueing it until the page reports ready.
local function send(payload)
    if nuiReady then
        SendNUIMessage(payload)
    else
        pendingMessages[#pendingMessages + 1] = payload
        if #pendingMessages > 200 then
            table.remove(pendingMessages, 1)
        end
    end
end

-- Accepts either a bare string or a { args = {...}, color = {...} } table.
local function pushMessage(message)
    if type(message) == 'string' then
        message = { args = { message } }
    end
    if type(message) == 'table' then
        send({ action = 'chatMessage', message = message })
    end
end

function KarmaChat.IsTalking()
    local playerId = PlayerId()
    if NetworkIsPlayerTalking(playerId) then
        return true
    end
    if type(MumbleIsPlayerTalking) == 'function' then
        return MumbleIsPlayerTalking(playerId)
    end
    return false
end

function KarmaChat.Close()
    if not isOpen then
        return
    end
    isOpen = false
    SetNuiFocus(false, false)
    SetNuiFocusKeepInput(false)
    SendNUIMessage({ action = 'chatClose' })
end

function KarmaChat.SetVisible(value)
    visible = value
    if not value then
        KarmaChat.Close()
    end
end

exports('addMessage', pushMessage)
RegisterNetEvent('chat:addMessage', pushMessage)

RegisterNetEvent('chatMessage', function(author, color, message)
    pushMessage({
        args = (author and author ~= '') and { author, message } or { message },
        color = color
    })
end)

RegisterNetEvent('__cfx_internal:serverPrint', function(message)
    pushMessage({ args = { message } })
end)

local function addSuggestion(name, help, params)
    if type(name) ~= 'string' or name == '' then
        return
    end
    if type(params) ~= 'table' then
        params = {}
    end
    send({
        action = 'chatSuggestion',
        suggestion = { name = name, help = help or '', params = params }
    })
end

exports('addSuggestion', addSuggestion)
RegisterNetEvent('chat:addSuggestion', addSuggestion)

RegisterNetEvent('chat:addSuggestions', function(suggestions)
    if type(suggestions) ~= 'table' then
        return
    end
    for _, suggestion in ipairs(suggestions) do
        if type(suggestion) == 'table' then
            addSuggestion(suggestion.name, suggestion.help, suggestion.params)
        end
    end
end)

RegisterNetEvent('chat:removeSuggestion', function(name)
    send({ action = 'chatRemoveSuggestion', name = name })
end)

RegisterNetEvent('chat:clear', function()
    send({ action = 'chatClear' })
end)

RegisterNetEvent('karma-hud-v:chat:commands', function(commands)
    send({ action = 'chatServerCommands', commands = commands })
end)

-- Lists local commands the player is allowed to use, then asks the server for
-- its own list (the reply arrives on the event above).
local function refreshCommands()
    local commands = {}
    for _, command in ipairs(GetRegisteredCommands()) do
        local name = command and command.name
        if type(name) == 'string' and name ~= '' and name:sub(1, 1) ~= '+' and name:sub(1, 1) ~= '-' then
            if IsAceAllowed('command.' .. name) then
                commands[#commands + 1] = { name = '/' .. name }
            end
        end
    end
    send({ action = 'chatCommands', commands = commands })
    TriggerServerEvent('karma-hud-v:chat:commands')
end

RegisterCommand('+karmaChat', function() end, false)

RegisterCommand('-karmaChat', function()
    if not (nuiReady and not isOpen and visible) then
        return
    end
    if IsPauseMenuActive() or IsScreenFadedOut() or IsNuiFocused() or HudPreferences.IsOpen() then
        return
    end
    if not (HudPreferences.Option('hud', true) and HudPreferences.Option('playerStatus', true)) then
        return
    end

    isOpen = true
    lastActivity = GetGameTimer()
    refreshCommands()
    SetNuiFocus(true, false)
    SetNuiFocusKeepInput(false)
    SendNUIMessage({ action = 'chatOpen' })
end, false)

RegisterKeyMapping('+karmaChat', 'Karma HUD: open chat', 'keyboard', chatConfig.key or 'T')

RegisterNUICallback('karmaChatReady', function(_, cb)
    nuiReady = true
    send({
        action = 'chatConfig',
        config = {
            maxLength = chatConfig.maxLength or 300,
            maxMessages = chatConfig.maxMessages or 60,
            messageLifetime = chatConfig.messageLifetime or 8000
        }
    })
    for _, message in ipairs(pendingMessages) do
        SendNUIMessage(message)
    end
    pendingMessages = {}
    refreshCommands()
    TriggerServerEvent('chat:init')
    cb({ ok = true })
end)

RegisterNUICallback('karmaChatSubmit', function(data, cb)
    if not isOpen then
        cb({ ok = false })
        return
    end

    local message = type(data.message) == 'string' and data.message or ''
    local maxLength = math.max(1, math.min(1000, chatConfig.maxLength or 300))
    if #message > maxLength * 4 then
        cb({ ok = false })
        return
    end

    message = message:gsub('[%z\001-\031\127]', ''):match('^%s*(.-)%s*$')
    KarmaChat.Close()
    cb({ ok = true })

    if message == '' then
        return
    end

    if message:sub(1, 1) == '/' then
        ExecuteCommand(message:sub(2))
    else
        TriggerServerEvent('karma-hud-v:chat:send', message)
    end
end)

RegisterNUICallback('karmaChatClose', function(_, cb)
    KarmaChat.Close()
    cb({ ok = true })
end)

RegisterNUICallback('karmaChatHeartbeat', function(_, cb)
    if isOpen then
        lastActivity = GetGameTimer()
    end
    cb({ ok = true })
end)

RegisterNetEvent('QBCore:Client:OnPlayerUnload', KarmaChat.Close)
RegisterNetEvent('esx:onPlayerLogout', KarmaChat.Close)

AddEventHandler('onClientResourceStop', function(resource)
    if resource == GetCurrentResourceName() then
        KarmaChat.Close()
        SetTextChatEnabled(true)
    end
end)

-- Reports voice-activity changes to the NUI, and auto-closes the chat after a
-- period of inactivity (or whenever something else takes focus).
CreateThread(function()
    local lastTalking
    while true do
        Wait(60)

        local talking = KarmaChat.IsTalking()
        if talking ~= lastTalking then
            lastTalking = talking
            SendNUIMessage({ action = 'status', talking = talking })
        end

        if isOpen and visible
            and not IsPauseMenuActive() and not IsScreenFadedOut() and not HudPreferences.IsOpen()
            and HudPreferences.Option('hud', true) and HudPreferences.Option('playerStatus', true)
            and GetGameTimer() - lastActivity > 8000 then
            KarmaChat.Close()
        end
    end
end)

-- The NUI owns chat input while open, so keep GTA from reacting to the keys.
CreateThread(function()
    while true do
        SetTextChatEnabled(false)
        DisableControlAction(0, 245, true)
        DisableControlAction(0, 246, true)
        DisableControlAction(0, 247, true)
        DisableControlAction(0, 248, true)
        Wait(0)
    end
end)