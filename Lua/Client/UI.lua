-- Client jukebox UI: request window (URL input + Pay/Cancel)

JUKEBOX.UI = {}
JUKEBOX.UI.Frame = nil

local function L(tag)
    return TextManager.Get(tag).Value
end

function JUKEBOX.UI.Open(item)
    if JUKEBOX.UI.Frame ~= nil then return end

    local frame = GUI.Frame(GUI.RectTransform(Vector2(0.25, 0.3), nil, GUI.Anchor.Center))
    local list = GUI.ListBox(GUI.RectTransform(Vector2(1, 0.8), frame.RectTransform, GUI.Anchor.TopCenter))
    list.Padding = Vector4(10, 15, 10, 10)

    GUI.TextBlock(GUI.RectTransform(Vector2(1, 0.2), list.Content.RectTransform), L("youtubeJukebox.ui.title"))

    local textBox = GUI.TextBox(GUI.RectTransform(Vector2(1, 0.15), list.Content.RectTransform), "")

    local buttons = GUI.LayoutGroup(GUI.RectTransform(Vector2(1, 0.2), list.Content.RectTransform), true, GUI.Anchor.CenterLeft)
    buttons.AbsoluteSpacing = 5

    local payButton = GUI.Button(
        GUI.RectTransform(Vector2(0.48, 1), buttons.RectTransform),
        L("youtubeJukebox.ui.pay"),
        GUI.Alignment.Center,
        "GUIButton"
    )
    payButton.OnClicked = function()
        local songUrl = textBox.Text
        if songUrl ~= "" then
            JUKEBOX.Net.SendRequest(songUrl)
        end
        JUKEBOX.UI.Close()
    end

    local cancelButton = GUI.Button(
        GUI.RectTransform(Vector2(0.48, 1), buttons.RectTransform),
        L("youtubeJukebox.ui.cancel"),
        GUI.Alignment.Center,
        "GUIButton"
    )
    cancelButton.OnClicked = function()
        JUKEBOX.UI.Close()
    end

    frame.Visible = true
    JUKEBOX.UI.Frame = frame
end

function JUKEBOX.UI.Close()
    if JUKEBOX.UI.Frame == nil then return end
    JUKEBOX.UI.Frame.RectTransform.Parent = nil
    JUKEBOX.UI.Frame = nil
end

local wasJukeboxSelected = false

Hook.Add("think", "jukeboxSelection", function()
    local character = Character.Controlled
    local item = character and character.SelectedItem or nil
    local isJukebox = item ~= nil and tostring(item.Prefab.Identifier) == "op_clownjukebox"

    if isJukebox and not wasJukeboxSelected then
        JUKEBOX.UI.Open(item)
    elseif not isJukebox and JUKEBOX.UI.Frame ~= nil then
        JUKEBOX.UI.Close()
    end

    wasJukeboxSelected = isJukebox
    JUKEBOX.CurrentJukebox = isJukebox and item or JUKEBOX.CurrentJukebox

    if JUKEBOX.UI.Frame ~= nil then
        JUKEBOX.UI.Frame.AddToGUIUpdateList()
    end
end)
