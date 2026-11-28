-- Client playback: start the announced track at its jukebox.

local N = JUKEBOX.Net

Networking.Receive("jukebox.play", function(msg)
    local id = msg.ReadUInt32()
    local announced = N.announced

    if announced ~= nil and announced.id == id then
        if File.Exists(N.cachePath(announced.vid)) then N.playTrack(announced.vid, announced.itemId) end
        N.announced = nil -- late downloads are cached but won't start out of sync
    end
end)
