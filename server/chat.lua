-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - server side chat.
--
-- The NUI chat runs on the client; this file relays player messages and answers
-- the command-list request the client makes when the chat is opened.

local chatConfig = Config and Config.Chat or {}
if chatConfig.enabled == false then
    return
end

local lastMessage = {}

-- A command is listable when either a resource-specific rule allows it (see
-- KarmaHudCommandAccess in server/main.lua, used by the stress commands) or the
-- plain 'command.<name>' ACE does, so the list matches what players can run.
local function isCommandAllowed(src, name)
    local rule = KarmaHudCommandAccess and KarmaHudCommandAccess[name]
    if rule then
        return rule(src) == true
    end
    return IsPlayerAceAllowed(src, 'command.' .. name)
end

-- Only expose commands the player is actually allowed to run, matching the
-- client-side filter in client/chat.lua.
local function sendCommands(src)
    local commands = {}
    for _, command in ipairs(GetRegisteredCommands()) do
        local name = command and command.name
        if type(name) == 'string' and name ~= '' and name:sub(1, 1) ~= '+' and name:sub(1, 1) ~= '-' then
            if isCommandAllowed(src, name) then
                commands[#commands + 1] = { name = '/' .. name }
            end
        end
    end
    TriggerClientEvent('karma-hud-v:chat:commands', src, commands)
end

RegisterNetEvent('chat:init', function()
    sendCommands(source)
end)

RegisterNetEvent('karma-hud-v:chat:commands', function()
    sendCommands(source)
end)

RegisterNetEvent('karma-hud-v:chat:send', function(message)
    local src = source
    if type(message) ~= 'string' then
        return
    end

    local text = message:gsub('[%z\001-\031\127]', ''):match('^%s*(.-)%s*$')
    if not text or text == '' then
        return
    end

    -- Count characters, not bytes: `#text > maxLength * 4` let a modified
    -- client send four times Config.Chat.maxLength in plain ASCII. A real
    -- client never exceeds the limit (the input box enforces it), and invalid
    -- UTF-8 (utf8.len returns nil) never comes from one either.
    local maxLength = math.max(1, math.min(1000, tonumber(chatConfig.maxLength) or 300))
    local length = utf8.len(text)
    if not length or length > maxLength then
        return
    end

    local cooldown = tonumber(chatConfig.cooldown) or 800
    local now = GetGameTimer()
    if lastMessage[src] and now - lastMessage[src] < cooldown then
        return
    end
    lastMessage[src] = now

    TriggerClientEvent('chat:addMessage', -1, {
        color = { 255, 255, 255 },
        multiline = true,
        args = { GetPlayerName(src) or ('Player %d'):format(src), text }
    })
end)

AddEventHandler('playerDropped', function()
    lastMessage[source] = nil
end)