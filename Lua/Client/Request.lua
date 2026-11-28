-- Client request sending: asking the server to play a URL and for the audio of an announced track.

local function cachePath(vid)
    return JUKEBOX.Path .. "/cache/" .. vid .. ".ogg"
end

JUKEBOX.Net.cachePath = cachePath

-- the jukebox the player is using is JUKEBOX.CurrentJukebox (set by UI.lua while it is selected)
function JUKEBOX.Net.SendRequest(url)
    local itemId = 0
    pcall(function()
        if JUKEBOX.CurrentJukebox ~= nil then itemId = JUKEBOX.CurrentJukebox.ID end
    end)

    print("[jukebox] sending request: " .. url .. " (jukebox item #" .. tostring(itemId) .. ")")
    local msg = Networking.Start("jukebox.request")
    msg.WriteString(url)
    msg.WriteInt32(itemId)
    Networking.Send(msg)
end

function JUKEBOX.Net.requestTrack(id)
    local msg = Networking.Start("jukebox.need")
    msg.WriteUInt32(id)
    Networking.Send(msg)
end
