-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

fx_version 'cerulean'
game 'gta5'

author 'Karma Developments'
description 'HUD V System'
version '1.4.0'

ui_page 'web/index.html'

shared_script 'config.lua'
server_script 'server/main.lua'
server_script 'server/chat.lua'

client_scripts {
    'bridge/framework.lua',
    'client/screen.lua',
    'client/settings.lua',
    'client/chat.lua',
    'client/main.lua',
    'client/minimap.lua'
}

files {
    'web/index.html',
    'web/style.css',
    'web/chat.css',
    'web/chat.js',
    'web/script.js',
    'web/layout-math.js',
    'web/hud-screen.js',
    'web/hud-preferences.js',
    'web/hud-layout.js',
    'web/hud-editor.js',
    'web/hud-settings.js',
    'web/hud-settings.css',
    'web/compass-frame.png',
    'assets/radar-mask.png',
    'web/fonts/BarlowCondensed-ExtraBoldItalic.ttf',
    'web/fonts/BarlowCondensed-Bold.ttf',
    'web/fonts/BarlowCondensed-OFL.txt',
    'stream/*.*',
    'stream/**/*.*'
}

lua54 'yes'

-- Kept editable in the escrowed release: server owners adapt these to their
-- own framework/settings without needing the escrowed source.
escrow_ignore {
    'config.lua',
    'bridge/framework.lua'
}

dependency '/assetpacks'