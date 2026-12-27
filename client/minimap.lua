-- This script was leaked inside at TCHub and KR Dev X Website so check that out https://tchub.st/dashboard, https://www.krdevx.site/. Send regards to these sites here --

-- Karma HUD V - radar/minimap zoom tuning.
--
-- The HUD uses the native circular minimap; these overrides only change the
-- per-zoom-level textures so the map circle lines up with compass-frame.png.

-- Kept as a flag because an exterior-radar mode existed behind it; disabled in
-- the shipped build (the block below is dead code that never runs).
local exteriorRadar = false

CreateThread(function()
    SetMapZoomDataLevel(0, 2.75, 0.9, 0.08, 0.0, 0.0)
    SetMapZoomDataLevel(1, 2.8, 0.9, 0.08, 0.0, 0.0)
    SetMapZoomDataLevel(2, 8.0, 0.9, 0.08, 0.0, 0.0)
    SetMapZoomDataLevel(3, 20.0, 0.9, 0.08, 0.0, 0.0)
    SetMapZoomDataLevel(4, 35.0, 0.9, 0.08, 0.0, 0.0)
    SetMapZoomDataLevel(5, 55.0, 0.0, 0.1, 2.0, 1.0)
    SetMapZoomDataLevel(6, 450.0, 0.0, 0.1, 1.0, 1.0)
    SetMapZoomDataLevel(7, 4.5, 0.0, 0.0, 0.0, 0.0)
    SetMapZoomDataLevel(8, 11.0, 0.0, 0.0, 2.0, 3.0)
end)

-- Legacy fallback zoom, only relevant when the radar is not locked to the
-- player (see Config.RadarLockToPlayer / Config.RadarZoom in config.lua).
CreateThread(function()
    while true do
        Wait(80)
        if Config.RadarLockToPlayer == false then
            SetRadarZoom(math.floor(tonumber(Config.RadarZoom) or 1200))
        end
    end
end)

if exteriorRadar then
    CreateThread(function()
        while true do
            SetRadarAsExteriorThisFrame()
            local coords = vec(4700.0, -5145.0)
            SetRadarAsInteriorThisFrame(-1062664944, coords.x, coords.y, 0, 0)
            Wait(0)
        end
    end)
end