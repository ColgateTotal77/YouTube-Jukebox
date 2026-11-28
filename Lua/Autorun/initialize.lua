local modPath = string.gsub(table.pack(...)[1], "\\", "/")

JUKEBOX = {
    Name = "YouTube Jukebox",
    Path = modPath,

    PricePerMinute = 100,
    ChunkSize = 900,
}

if CLIENT then
    dofile(modPath .. "/Lua/Client/Client.lua")
end
if SERVER then
    dofile(modPath .. "/Lua/Server/Server.lua")
end
