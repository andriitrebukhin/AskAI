-- Ask AI: outbound channel. Addons cannot write files or use the network, so a
-- message is drawn as a black/white grid in the top-left corner of the screen for
-- a couple of frames and captured with Screenshot(). The companion app watches the
-- Screenshots folder, decodes the grid and deletes the file.
--
-- Grid layout (in cells): row 0 and column 0 are timing patterns (white on even
-- indices) that let the decoder find every cell centre whatever the UI scale is.
-- Data cells are row-major over columns 1..COLS of rows 1.., one bit each, white = 1.
local ADDON, ns = ...

local Beacon = {}
ns.Beacon = Beacon

local Codec = ns.Codec
local floor, ceil, byte = math.floor, math.ceil, string.byte

local COLS = 200 -- data columns; must match the companion
local SHOT_TIMEOUT = 2

local panel, background
local rows = {}
local cell
local queue = {}
local current, state, ticks, deadline
local savedQuality
local driver = CreateFrame("Frame")

local function PhysicalHeight()
    local _, height = GetPhysicalScreenSize()
    return height
end

local function CellSize()
    if not cell then
        cell = (AskAIDB and tonumber(AskAIDB.cell)) or 4
        if cell < 2 then cell = 2 end
    end
    return cell
end

function Beacon.MaxDataRows()
    local total = floor(PhysicalHeight() / CellSize()) - 2
    if total % 2 == 0 then total = total - 1 end
    return math.max(2, total - 1)
end

-- Largest payload (bytes) that fits on this screen in one capture.
function Beacon.Capacity()
    return floor(Beacon.MaxDataRows() * COLS / 8) - Codec.HEADER_BYTES
end

local function NewCell(parent, column, size)
    local tex = parent:CreateTexture(nil, "ARTWORK")
    tex:SetColorTexture(1, 1, 1, 1)
    if tex.SetSnapToPixelGrid then
        tex:SetSnapToPixelGrid(false)
        tex:SetTexelSnappingBias(0)
    end
    tex:SetSize(size, size)
    tex:SetPoint("TOPLEFT", parent, "TOPLEFT", column * size, 0)
    return tex
end

local function EnsurePanel()
    if panel then return end
    local size = CellSize()
    panel = CreateFrame("Frame", "AskAIBeacon")
    panel:SetFrameStrata("TOOLTIP")
    panel:SetFrameLevel(9000)
    panel:SetPoint("TOPLEFT", WorldFrame, "TOPLEFT", 0, 0)
    panel:Hide()

    background = panel:CreateTexture(nil, "BACKGROUND")
    background:SetColorTexture(0, 0, 0, 1)
    background:SetAllPoints(panel)

    -- Timing row.
    local top = CreateFrame("Frame", nil, panel)
    top:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
    top:SetSize((COLS + 1) * size, size)
    for column = 0, COLS, 2 do
        NewCell(top, column, size)
    end
end

local function EnsureRow(index)
    local row = rows[index]
    if row then return row end
    local size = CellSize()
    row = CreateFrame("Frame", nil, panel)
    row:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, -index * size)
    row:SetSize((COLS + 1) * size, size)
    row.cells = {}
    if index % 2 == 0 then
        NewCell(row, 0, size) -- timing column
    end
    for column = 1, COLS do
        row.cells[column] = NewCell(row, column, size)
    end
    rows[index] = row
    return row
end

local function Draw(bytes)
    EnsurePanel()
    local size = CellSize()
    local dataRows = ceil(#bytes * 8 / COLS)
    local totalRows = dataRows + 1
    if totalRows % 2 == 0 then totalRows = totalRows + 1 end -- last timing cell must be white

    -- One UI unit of this frame is one physical pixel.
    panel:SetScale(768 / PhysicalHeight())
    panel:SetSize((COLS + 2) * size, (totalRows + 1) * size)

    local rowIndex, column = 1, 0
    local cells = EnsureRow(1).cells
    for i = 1, #bytes do
        local b = byte(bytes, i)
        for _ = 1, 8 do
            column = column + 1
            if column > COLS then
                column = 1
                rowIndex = rowIndex + 1
                cells = EnsureRow(rowIndex).cells
            end
            if b >= 128 then
                cells[column]:Show()
                b = b - 128
            else
                cells[column]:Hide()
            end
            b = b * 2
        end
    end
    for c = column + 1, COLS do
        cells[c]:Hide()
    end
    for r = rowIndex + 1, totalRows - 1 do
        local padding = EnsureRow(r).cells
        for c = 1, COLS do
            padding[c]:Hide()
        end
    end
    for r, row in pairs(rows) do
        row:SetShown(r < totalRows)
    end
end

-- The default UI prints "Screen Captured" for every screenshot; mute it for ours.
local STATUS_EVENTS = { "SCREENSHOT_STARTED", "SCREENSHOT_SUCCEEDED", "SCREENSHOT_FAILED" }
local statusMuted = false

local function MuteStatus(mute)
    local status = _G.ActionStatus
    if not status or not status.UnregisterEvent or statusMuted == mute then return end
    statusMuted = mute
    for _, event in ipairs(STATUS_EVENTS) do
        if mute then
            pcall(status.UnregisterEvent, status, event)
        else
            pcall(status.RegisterEvent, status, event)
        end
    end
end

local StartNext

local function Finish()
    if panel then panel:Hide() end
    driver:SetScript("OnUpdate", nil)
    if savedQuality then
        pcall(SetCVar, "screenshotQuality", savedQuality)
        savedQuality = nil
    end
    local done = current
    current, state = nil, nil
    C_Timer.After(0.3, function()
        if not current then MuteStatus(false) end
    end)
    if done and done.callback then done.callback() end
    StartNext()
end

local function OnUpdate()
    ticks = ticks + 1
    if state == "render" and ticks >= 2 then
        -- The grid has been on screen for a rendered frame; capture it.
        state = "shot"
        deadline = GetTime() + SHOT_TIMEOUT
        MuteStatus(true)
        savedQuality = GetCVar("screenshotQuality")
        pcall(SetCVar, "screenshotQuality", "10")
        Screenshot()
    elseif state == "shot" and GetTime() > deadline then
        Finish()
    end
end

function StartNext()
    if current or #queue == 0 then return end
    current = table.remove(queue, 1)
    Draw(current.bytes)
    panel:Show()
    state, ticks = "render", 0
    driver:SetScript("OnUpdate", OnUpdate)
end

driver:RegisterEvent("SCREENSHOT_SUCCEEDED")
driver:RegisterEvent("SCREENSHOT_FAILED")
driver:SetScript("OnEvent", function()
    if state == "shot" then Finish() end
end)

-- Send one message to the companion. Returns false if it does not fit on screen.
function Beacon.Send(kind, id, payload, callback)
    if #payload > Beacon.Capacity() then return false end
    queue[#queue + 1] = { bytes = Codec.Frame(kind, id, payload), callback = callback }
    StartNext()
    return true
end
