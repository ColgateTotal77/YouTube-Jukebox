-- Server helpers: chat messages, pricing, gateway response parsing,
-- wallet/refund helpers and jukebox item lookup.

local S = JUKEBOX.Server

function S.getSongPrice(duration)
    local pricePerMinute = JUKEBOX.PricePerMinute or 100
    local minutes = math.max(1, math.ceil(duration / 60))
    return math.floor(pricePerMinute * minutes)
end

-- parse "OK\t<vid>\t<title>\t<duration>" from the gateway
function S.parseGatewayResponse(result)
    if type(result) ~= "string" then return nil end
    return result:match("^(OK)\t([%w_%-]+)\t([^\t]*)\t([^\t]*)$")
end

function S.gatewayError(result)
    if type(result) ~= "string" then return "gateway unreachable" end
    return result:match("^ERR\t(.*)$") or result
end

function S.sendServerMessage(text)
    local ok = pcall(function()
        Game.SendChatMessage("[Jukebox] " .. text, ChatMessageType.Server)
    end)
    if not ok then
        pcall(function()
            Game.SendMessage("[Jukebox] " .. text, ChatMessageType.Server)
        end)
    end
end

function S.refund(wallet, amount)
    if wallet == nil or amount <= 0 then return end
    pcall(function() wallet.Give(amount) end)
end

function S.deleteIfExists(path)
    pcall(function()
        if File.Exists(path) then File.Delete(path) end
    end)
end

-- finds an item by its entity ID (nil if there is none)
function S.findItemById(id)
    if type(id) ~= "number" or id <= 0 then return nil end

    local found = nil
    pcall(function() found = Entity.FindEntityByID(id) end)
    if found ~= nil then return found end

    -- fallback: scan the item list
    pcall(function()
        for item in Item.ItemList do
            if item.ID == id then
                found = item
                break
            end
        end
    end)
    return found
end

-- true if the item is a (not removed) jukebox
function S.isJukeboxItem(item)
    if item == nil then return false end

    local isJukebox = false
    pcall(function()
        isJukebox = tostring(item.Prefab.Identifier) == S.JUKEBOX_ID
    end)
    if not isJukebox then return false end

    local removed = false
    pcall(function() removed = item.Removed == true end)
    return not removed
end

JUKEBOX.IsPlaying = function()
    return S.state.pending or os.time() < S.state.songEndsAt
end
