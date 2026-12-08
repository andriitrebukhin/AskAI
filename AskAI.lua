-- Ask AI: the chat tab, the /ai command and the inbound half of the bridge.
--
-- Outbound: see Beacon.lua. Inbound: when the companion has an answer it presses
-- HOTKEY. We then focus a hidden edit box and confirm with a "ready" beacon, and
-- the companion pastes the answer into that box.
local ADDON, ns = ...

local Codec, Beacon, Context = ns.Codec, ns.Beacon, ns.Context

local TAB_NAME = "Ask AI"
local HOTKEY = "ALT-CTRL-SHIFT-F9" -- must match the companion (key code 101 + ctrl/option/shift)
local AI_NAME = "Claude"
local HISTORY_LIMIT = 60
local REPLY_HINT_AFTER = 75
local RECEIVE_WINDOW = 5

local COLOR_YOU = { 1.0, 0.82, 0.0 }
local COLOR_AI = { 0.62, 0.87, 1.0 }
local COLOR_NOTE = { 0.6, 0.6, 0.6 }

local db
local askFrame
local pending = {}       -- [id] = time asked
local knownLinks = {}    -- [name] = clickable link, for names the AI repeats
local receiveBox, receiveButton
local receiving = false
local receiveToken = 0
local combatNoteShown = false

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

local function Output()
    return askFrame or DEFAULT_CHAT_FRAME
end

local function Note(text)
    Output():AddMessage(text, COLOR_NOTE[1], COLOR_NOTE[2], COLOR_NOTE[3])
end

local function Remember(role, text)
    local history = db.history
    history[#history + 1] = { role = role, text = text }
    while #history > HISTORY_LIMIT do
        table.remove(history, 1)
    end
end

local function ShowQuestion(text)
    Output():AddMessage("|cffffffffYou:|r " .. text, COLOR_YOU[1], COLOR_YOU[2], COLOR_YOU[3])
end

local function ShowAnswer(text)
    local first = true
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if line:match("%S") then
            if first then
                line = "|cffffffff" .. AI_NAME .. ":|r " .. line
                first = false
            end
            Output():AddMessage(line, COLOR_AI[1], COLOR_AI[2], COLOR_AI[3])
        end
    end
end

-- Makes AI text safe for a chat frame and turns [names] we know back into links.
local function FormatAnswer(text)
    text = text:gsub("|", "||"):gsub("\r", "")
    return (text:gsub("%[([^%[%]]+)%]", function(name)
        return knownLinks[name]
    end))
end

---------------------------------------------------------------------------
-- Chat tab
---------------------------------------------------------------------------

local function FindTab()
    if not GetChatWindowInfo then return nil end
    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local name = GetChatWindowInfo(i)
        if name == TAB_NAME then
            return _G["ChatFrame" .. i]
        end
    end
end

local function CreateTab()
    if not FCF_OpenNewWindow then return nil end
    local ok, frame = pcall(FCF_OpenNewWindow, TAB_NAME, true)
    if not ok then return nil end
    frame = (type(frame) == "table" and frame) or FindTab()
    if frame then
        -- This tab only shows the AI conversation.
        if ChatFrame_RemoveAllMessageGroups then
            pcall(ChatFrame_RemoveAllMessageGroups, frame)
        elseif frame.RemoveAllMessageGroups then
            pcall(frame.RemoveAllMessageGroups, frame)
        end
        if ChatFrame_RemoveAllChannels then
            pcall(ChatFrame_RemoveAllChannels, frame)
        elseif frame.RemoveAllChannels then
            pcall(frame.RemoveAllChannels, frame)
        end
    end
    return frame
end

local function ReplayHistory()
    if not askFrame or #db.history == 0 then return end
    for _, entry in ipairs(db.history) do
        if entry.role == "you" then
            ShowQuestion(entry.text)
        else
            ShowAnswer(entry.text)
        end
    end
    Note("- earlier conversation above -")
end

local function SetupTab(forceCreate)
    askFrame = FindTab()
    local created = false
    if not askFrame and (forceCreate or not db.tabCreated) then
        askFrame = CreateTab()
        created = askFrame ~= nil
    end
    if askFrame then
        db.tabCreated = true
    end
    return created
end

local function TabIsSelected(editBox)
    if not askFrame then return false end
    if askFrame.isDocked then
        local selected = SELECTED_DOCK_FRAME
        if FCFDock_GetSelectedWindow and GENERAL_CHAT_DOCK then
            selected = FCFDock_GetSelectedWindow(GENERAL_CHAT_DOCK)
        end
        return selected == askFrame
    end
    return editBox.chatFrame == askFrame or editBox:GetParent() == askFrame
end

-- With the Ask AI tab selected, opening the chat box starts an /ai message, so
-- Enter -> type -> Enter talks to the AI and Shift+Click links work as usual.
local function HookEditBox(editBox)
    editBox:HookScript("OnEditFocusGained", function(self)
        C_Timer.After(0, function()
            if not self:HasFocus() or self:GetText() ~= "" or not TabIsSelected(self) then return end
            local chatType = self:GetAttribute("chatType")
            if chatType == "WHISPER" or chatType == "BN_WHISPER" then return end
            self:SetText("/ai ")
            self:SetCursorPosition(4)
        end)
    end)
end

---------------------------------------------------------------------------
-- Asking
---------------------------------------------------------------------------

local function NextID()
    local id = (db.nextId or 1) % 65535 + 1
    db.nextId = id
    return id
end

local function Ask(question)
    local plain, details, links = Context.ExpandLinks(question)
    for name, link in pairs(links) do
        knownLinks[name] = link
    end

    local id = NextID()
    local flags = db.resetNext and "reset" or ""
    local body = plain
    if details ~= "" then
        body = body .. "\n\n" .. details
    end

    local head = Context.CharacterKey() .. "\031" .. flags .. "\031" .. body .. "\031"
    local room = Beacon.Capacity() - #head
    if room < 0 then
        Note("That question is too long to send. Try fewer links.")
        return
    end
    local payload = head .. Context.Character(room)

    ShowQuestion(question)
    Remember("you", question)
    if not Beacon.Send(Codec.KIND_QUESTION, id, payload) then
        Note("Could not send the question.")
        return
    end
    db.resetNext = nil
    pending[id] = GetTime()
    Note(AI_NAME .. " is thinking...")

    C_Timer.After(REPLY_HINT_AFTER, function()
        if pending[id] then
            pending[id] = nil
            Note("No answer arrived. Is the Ask AI companion app running? Try /ai test.")
        end
    end)
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------

local function StopReceiving()
    if not receiving then return end
    receiving = false
    receiveBox:SetText("")
    receiveBox:ClearFocus()
    receiveBox:Hide()
end

local function HandleResponse(decoded)
    local id, status, body = decoded:match("^(%d+)\n(%a+)\n(.*)$")
    if not id then return end
    pending[tonumber(id)] = nil
    body = body:gsub("%s+$", "")
    if status == "ok" then
        local text = FormatAnswer(body)
        ShowAnswer(text)
        Remember("ai", text)
    else
        Note("Ask AI: " .. body:gsub("|", "||"))
    end
    if askFrame and FCF_StartAlertFlash and not askFrame:IsShown() then
        pcall(FCF_StartAlertFlash, askFrame)
    end
end

local function OnHotkey()
    if receiving then return end
    if InCombatLockdown() then
        -- Taking keyboard focus mid-fight would swallow key presses; wait it out.
        if not combatNoteShown then
            combatNoteShown = true
            Note("The answer is ready and will arrive when combat ends.")
        end
        return
    end
    local getFocus = GetCurrentKeyBoardFocus or GetCurrentKeyboardFocus
    local focus = getFocus and getFocus()
    if focus and focus ~= receiveBox then return end -- you are typing; the companion retries

    combatNoteShown = false
    receiving = true
    receiveBox:Show()
    receiveBox:SetText("")
    receiveBox:SetFocus()
    Beacon.Send(Codec.KIND_READY, 0, "ready")
    receiveToken = receiveToken + 1
    local token = receiveToken
    C_Timer.After(RECEIVE_WINDOW, function()
        if token == receiveToken then StopReceiving() end
    end)
end

local function CreateReceiver()
    receiveBox = CreateFrame("EditBox", "AskAIReceiveBox", UIParent)
    receiveBox:SetMultiLine(true)
    receiveBox:SetAutoFocus(false)
    receiveBox:SetFontObject(ChatFontNormal)
    receiveBox:SetMaxLetters(0)
    receiveBox:SetSize(200, 20)
    receiveBox:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
    receiveBox:SetAlpha(0)
    receiveBox:EnableMouse(false)
    receiveBox:Hide()
    receiveBox:SetScript("OnTextChanged", function(self)
        local encoded = self:GetText():match("#AAI1#([A-Za-z0-9+/=]*)#END")
        if encoded then
            StopReceiving()
            HandleResponse(Codec.Base64Decode(encoded))
        end
    end)
    receiveBox:SetScript("OnEscapePressed", StopReceiving)
    receiveBox:SetScript("OnEditFocusLost", StopReceiving)

    receiveButton = CreateFrame("Button", "AskAIReceiveButton", UIParent)
    receiveButton:RegisterForClicks("AnyUp")
    receiveButton:SetScript("OnClick", OnHotkey)
end

local function BindHotkey()
    if InCombatLockdown() then return false end
    SetOverrideBindingClick(receiveButton, true, HOTKEY, "AskAIReceiveButton")
    return true
end

---------------------------------------------------------------------------
-- Slash command
---------------------------------------------------------------------------

local function Help()
    Note("Ask AI - type your question after /ai, or just press Enter while the Ask AI tab is open.")
    Note("  Shift+Click items and quests to link them into the question.")
    Note("  /ai reset - start a new conversation")
    Note("  /ai test - check the connection to the companion app")
    Note("  /ai tab - recreate the Ask AI chat tab")
end

SLASH_ASKAI1 = "/ai"
SLASH_ASKAI2 = "/askai"
SlashCmdList["ASKAI"] = function(message)
    message = (message or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local command = message:lower()
    if message == "" or command == "help" then
        Help()
    elseif command == "reset" or command == "new" then
        db.resetNext = true
        db.history = {}
        Note("New conversation started.")
    elseif command == "test" then
        local id = NextID()
        if Beacon.Send(Codec.KIND_PING, id, "ping") then
            pending[id] = GetTime()
            Note("Test sent. The companion should answer within a few seconds.")
            C_Timer.After(15, function()
                if pending[id] then
                    pending[id] = nil
                    Note("No reply. Check that the companion app is running and has Accessibility permission.")
                end
            end)
        end
    elseif command == "tab" then
        if SetupTab(true) or askFrame then
            Note("The Ask AI tab is ready.")
        else
            Note("Could not create a chat tab on this client. Answers will appear in the main chat window.")
        end
    else
        Ask(message)
    end
end

---------------------------------------------------------------------------
-- Startup
---------------------------------------------------------------------------

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
local hotkeyBound = false

events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        AskAIDB = AskAIDB or {}
        db = AskAIDB
        db.history = db.history or {}

        CreateReceiver()
        hotkeyBound = BindHotkey()
        for i = 1, (NUM_CHAT_WINDOWS or 10) do
            local editBox = _G["ChatFrame" .. i .. "EditBox"]
            if editBox then HookEditBox(editBox) end
        end

        -- Chat windows are restored during login; look for our tab once that is done.
        C_Timer.After(2, function()
            local created = SetupTab(false)
            ReplayHistory()
            if created then
                Help()
                Note("Start the companion app, then try /ai test.")
            end
        end)
    elseif event == "PLAYER_REGEN_ENABLED" then
        if not hotkeyBound and receiveButton then
            hotkeyBound = BindHotkey()
        end
    end
end)
