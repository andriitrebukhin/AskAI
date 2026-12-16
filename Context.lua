-- Ask AI: gathers what the AI needs to know - the character, and the items and
-- quests linked in a question. Everything is read defensively: this client hides
-- some values in combat ("secret values") and API names differ between versions.
local ADDON, ns = ...

local Context = {}
ns.Context = Context

local concat = table.concat

local function Usable(value)
    if value == nil then return nil end
    if issecretvalue and issecretvalue(value) then return nil end
    return value
end

-- Calls fn(...) and returns its results, or nothing if it errors or is missing.
local function Try(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d, e, f, g, h = pcall(fn, ...)
    if not ok then return nil end
    return Usable(a), Usable(b), Usable(c), Usable(d), Usable(e), Usable(f), Usable(g), Usable(h)
end

local function StripCodes(text)
    if type(text) ~= "string" then return "" end
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn.-:", ""):gsub("|r", "")
    text = text:gsub("|T.-|t", ""):gsub("|A.-|a", ""):gsub("|H.-|h(.-)|h", "%1"):gsub("|n", " ")
    return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end
Context.StripCodes = StripCodes

local GetItemInfoCompat = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemInfoInstantCompat = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local GetItemLevelCompat = (C_Item and C_Item.GetDetailedItemLevelInfo) or GetDetailedItemLevelInfo

---------------------------------------------------------------------------
-- Tooltips
---------------------------------------------------------------------------

local scanTip

local function TooltipLines(hyperlink)
    local lines = {}
    if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
        local ok, data = pcall(C_TooltipInfo.GetHyperlink, hyperlink)
        if ok and type(data) == "table" and type(data.lines) == "table" then
            for _, line in ipairs(data.lines) do
                local left, right = StripCodes(Usable(line.leftText)), StripCodes(Usable(line.rightText))
                if left ~= "" and right ~= "" then
                    lines[#lines + 1] = left .. " " .. right
                elseif left ~= "" then
                    lines[#lines + 1] = left
                end
            end
        end
    end
    if #lines == 0 then
        if not scanTip then
            scanTip = CreateFrame("GameTooltip", "AskAIScanTooltip", nil, "GameTooltipTemplate")
        end
        scanTip:SetOwner(WorldFrame, "ANCHOR_NONE")
        if pcall(scanTip.SetHyperlink, scanTip, hyperlink) then
            for i = 1, scanTip:NumLines() do
                local leftRegion = _G["AskAIScanTooltipTextLeft" .. i]
                local rightRegion = _G["AskAIScanTooltipTextRight" .. i]
                local left = StripCodes(leftRegion and Usable(leftRegion:GetText()))
                local right = StripCodes(rightRegion and rightRegion:IsShown() and Usable(rightRegion:GetText()))
                if left ~= "" and right ~= "" then
                    lines[#lines + 1] = left .. " " .. right
                elseif left ~= "" then
                    lines[#lines + 1] = left
                end
            end
        end
        scanTip:Hide()
    end
    return lines
end

local function TooltipText(hyperlink, maxLines)
    local lines = TooltipLines(hyperlink)
    if #lines == 0 then return nil end
    for i = #lines, (maxLines or 30) + 1, -1 do
        lines[i] = nil
    end
    return concat(lines, "; ")
end

---------------------------------------------------------------------------
-- Quest log
---------------------------------------------------------------------------

local function QuestLogEntries()
    local entries = {}
    if GetNumQuestLogEntries and GetQuestLogTitle then
        for i = 1, (Try(GetNumQuestLogEntries) or 0) do
            local title, level, _, isHeader, _, isComplete, _, questID = Try(GetQuestLogTitle, i)
            if title and not isHeader then
                entries[#entries + 1] = { index = i, title = title, level = level, id = questID, complete = isComplete }
            end
        end
    elseif C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
        for i = 1, (Try(C_QuestLog.GetNumQuestLogEntries) or 0) do
            local info = Try(C_QuestLog.GetInfo, i)
            if type(info) == "table" and info.title and not info.isHeader and not info.isHidden then
                entries[#entries + 1] = { index = i, title = info.title, level = info.level, id = info.questID }
            end
        end
    end
    return entries
end

local function Truncate(text, limit)
    if #text <= limit then return text end
    -- Do not cut a UTF-8 character in half.
    local cut = limit
    while cut > 0 and text:byte(cut + 1) and text:byte(cut + 1) >= 128 and text:byte(cut + 1) < 192 do
        cut = cut - 1
    end
    return text:sub(1, cut) .. "..."
end

local function QuestDetails(entry)
    local parts = {}
    if entry.level and entry.level > 0 then
        parts[#parts + 1] = "level " .. entry.level
    end
    if entry.complete == 1 or entry.complete == true then
        parts[#parts + 1] = "objectives complete, ready to turn in"
    elseif entry.complete == -1 then
        parts[#parts + 1] = "failed"
    end

    local progress = {}
    if entry.id and C_QuestLog and C_QuestLog.GetQuestObjectives then
        local objectives = Try(C_QuestLog.GetQuestObjectives, entry.id)
        if type(objectives) == "table" then
            for _, objective in ipairs(objectives) do
                local text = Usable(objective.text)
                if text and text ~= "" then
                    progress[#progress + 1] = StripCodes(text)
                end
            end
        end
    end
    if #progress == 0 and GetNumQuestLeaderBoards and GetQuestLogLeaderBoard then
        for j = 1, (Try(GetNumQuestLeaderBoards, entry.index) or 0) do
            local text = Try(GetQuestLogLeaderBoard, j, entry.index)
            if text then progress[#progress + 1] = StripCodes(text) end
        end
    end
    if #progress > 0 then
        parts[#parts + 1] = "progress: " .. concat(progress, ", ")
    end

    -- The quest text is only readable for the selected log entry.
    if SelectQuestLogEntry and GetQuestLogQuestText and GetQuestLogSelection then
        local previous = Try(GetQuestLogSelection)
        if pcall(SelectQuestLogEntry, entry.index) then
            local description, objectives = Try(GetQuestLogQuestText)
            if objectives and objectives ~= "" then
                parts[#parts + 1] = "objectives: " .. Truncate(StripCodes(objectives), 400)
            end
            if description and description ~= "" then
                parts[#parts + 1] = "quest text: " .. Truncate(StripCodes(description), 700)
            end
        end
        if previous and previous > 0 then
            pcall(SelectQuestLogEntry, previous)
        end
    end
    return concat(parts, "; ")
end

---------------------------------------------------------------------------
-- Links in a question
---------------------------------------------------------------------------

local EQUIP_SLOTS = {
    INVTYPE_HEAD = { 1 }, INVTYPE_NECK = { 2 }, INVTYPE_SHOULDER = { 3 }, INVTYPE_BODY = { 4 },
    INVTYPE_CHEST = { 5 }, INVTYPE_ROBE = { 5 }, INVTYPE_WAIST = { 6 }, INVTYPE_LEGS = { 7 },
    INVTYPE_FEET = { 8 }, INVTYPE_WRIST = { 9 }, INVTYPE_HAND = { 10 }, INVTYPE_FINGER = { 11, 12 },
    INVTYPE_TRINKET = { 13, 14 }, INVTYPE_CLOAK = { 15 }, INVTYPE_WEAPON = { 16, 17 },
    INVTYPE_SHIELD = { 17 }, INVTYPE_2HWEAPON = { 16, 17 }, INVTYPE_WEAPONMAINHAND = { 16 },
    INVTYPE_WEAPONOFFHAND = { 17 }, INVTYPE_HOLDABLE = { 17 }, INVTYPE_RANGED = { 18 },
    INVTYPE_THROWN = { 18 }, INVTYPE_RANGEDRIGHT = { 18 }, INVTYPE_RELIC = { 18 },
}

local SLOT_NAMES = {
    [1] = "Head", [2] = "Neck", [3] = "Shoulder", [4] = "Shirt", [5] = "Chest", [6] = "Waist",
    [7] = "Legs", [8] = "Feet", [9] = "Wrist", [10] = "Hands", [11] = "Ring 1", [12] = "Ring 2",
    [13] = "Trinket 1", [14] = "Trinket 2", [15] = "Back", [16] = "Main hand", [17] = "Off hand",
    [18] = "Ranged",
}
local SLOT_ORDER = { 1, 2, 3, 15, 5, 9, 10, 6, 7, 8, 11, 12, 13, 14, 16, 17, 18 }

local function LinkName(link)
    return link and link:match("|h%[(.-)%]|h")
end

local function LinkData(link)
    return link and link:match("|H(.-)|h")
end

-- Turns the chat text of a question into plain text plus a description of every
-- linked thing. Returns: plain question, details block, { name = clickable link }.
function Context.ExpandLinks(text)
    local found, order = {}, {}
    local clickable = {}

    local function Remember(kind, key, name, data, link)
        if not found[key] then
            found[key] = { kind = kind, name = name, data = data }
            order[#order + 1] = key
        end
        if link then clickable[name] = link end
    end

    -- Real hyperlinks (with or without a colour wrapper).
    local plain = text:gsub("|H(.-)|h(.-)|h", function(data, label)
        local name = label:match("%[(.-)%]") or label
        local kind = data:match("^(%a+)") or "link"
        local link
        if kind == "item" then
            local _, itemLink = Try(GetItemInfoCompat, data)
            link = itemLink
        end
        Remember(kind, data, name, data, link or ("|cff71d5ff|H" .. data .. "|h[" .. name .. "]|h|r"))
        return "[" .. name .. "]"
    end)
    plain = plain:gsub("|cn.-:", ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")

    -- Questie's plain-text quest format: [[12] Quest Name (345)].
    plain = plain:gsub("%[%[[%d%+]+%] (.-) %((%d+)%)%]", function(name, id)
        Remember("quest", "quest:" .. id, name, "quest:" .. id)
        return "[" .. name .. "]"
    end)

    -- Plain [Quest Name] typed or inserted without a link: match against the quest log.
    local log = QuestLogEntries()
    for name in plain:gmatch("%[(.-)%]") do
        local lowered = name:lower()
        for _, entry in ipairs(log) do
            if entry.title:lower() == lowered then
                local key = "quest:" .. (entry.id or entry.title)
                if not found[key] then
                    Remember("quest", key, entry.title, entry.id and ("quest:" .. entry.id) or nil)
                end
            end
        end
    end

    local details = {}
    local comparedSlots = {}
    for _, key in ipairs(order) do
        local link = found[key]
        if link.kind == "item" then
            local tooltip = TooltipText(link.data, 30)
            details[#details + 1] = "Item [" .. link.name .. "]: " .. (tooltip or "(tooltip not loaded yet)")
            local _, _, _, equipLoc = Try(GetItemInfoInstantCompat, link.data)
            local linkedID = link.data:match("^item:(%d+)")
            for _, slot in ipairs(EQUIP_SLOTS[equipLoc or ""] or {}) do
                local equipped = Try(GetInventoryItemLink, "player", slot)
                local equippedData = LinkData(equipped)
                if equippedData and not comparedSlots[slot] and equippedData:match("^item:(%d+)") ~= linkedID then
                    comparedSlots[slot] = true
                    details[#details + 1] = "Currently equipped in " .. SLOT_NAMES[slot] .. " - [" ..
                        (LinkName(equipped) or "?") .. "]: " .. (TooltipText(equippedData, 30) or "(tooltip not loaded yet)")
                end
            end
        elseif link.kind == "quest" or link.kind == "questie" then
            local id = tonumber(key:match(":(%d+)"))
            local entry
            for _, candidate in ipairs(log) do
                if (id and candidate.id == id) or candidate.title == link.name then
                    entry = candidate
                    break
                end
            end
            local info
            if entry then
                info = "in the quest log; " .. QuestDetails(entry)
            else
                info = "not in the quest log"
                local tooltip = id and TooltipText("quest:" .. id, 12)
                if tooltip then info = info .. "; " .. tooltip end
            end
            details[#details + 1] = "Quest [" .. link.name .. "]" .. (id and (" (id " .. id .. ")") or "") .. ": " .. info
        else
            local tooltip = TooltipText(link.data, 20)
            if tooltip then
                details[#details + 1] = link.kind .. " [" .. link.name .. "]: " .. tooltip
            end
        end
    end

    return plain, concat(details, "\n"), clickable
end

---------------------------------------------------------------------------
-- Character
---------------------------------------------------------------------------

local function Basics()
    local lines = {}
    local name, realm = Try(UnitName, "player"), Try(GetRealmName)
    local _, classFile = Try(UnitClass, "player")
    local class = Try(UnitClass, "player")
    local race = Try(UnitRace, "player")
    local level = Try(UnitLevel, "player")
    local faction = Try(UnitFactionGroup, "player")
    lines[#lines + 1] = ("Character: %s, level %s %s %s (%s)"):format(
        tostring(name or "?"), tostring(level or "?"), tostring(race or "?"), tostring(class or classFile or "?"),
        tostring(faction or "?"))
    if realm then lines[#lines + 1] = "Realm: " .. realm end

    local version, build, _, interface = Try(GetBuildInfo)
    lines[#lines + 1] = ("Game: World of Warcraft \"Forever\" client, version %s (build %s, interface %s)"):format(
        tostring(version or "?"), tostring(build or "?"), tostring(interface or "?"))

    local zone, subzone = Try(GetRealZoneText), Try(GetSubZoneText)
    if zone and zone ~= "" then
        lines[#lines + 1] = "Location: " .. zone .. ((subzone and subzone ~= "" and subzone ~= zone) and (" - " .. subzone) or "")
    end

    local role = Try(UnitGroupRolesAssigned, "player")
    if role and role ~= "NONE" then lines[#lines + 1] = "Group role: " .. role end
    if Try(IsInRaid) then
        lines[#lines + 1] = "Currently in a raid group"
    elseif Try(IsInGroup) then
        lines[#lines + 1] = "Currently in a party"
    end

    local stats = {}
    local labels = { "Strength", "Agility", "Stamina", "Intellect", "Spirit" }
    for i, label in ipairs(labels) do
        local _, value = Try(UnitStat, "player", i)
        if value then stats[#stats + 1] = label .. " " .. value end
    end
    local health = Try(UnitHealthMax, "player")
    if health then stats[#stats + 1] = "Health " .. health end
    local mana = Try(UnitPowerMax, "player", 0)
    if mana and mana > 0 then stats[#stats + 1] = "Mana " .. mana end
    local _, armor = Try(UnitArmor, "player")
    if armor then stats[#stats + 1] = "Armor " .. armor end
    if #stats > 0 then lines[#lines + 1] = "Stats: " .. concat(stats, ", ") end

    local xp, xpMax = Try(UnitXP, "player"), Try(UnitXPMax, "player")
    if xp and xpMax and xpMax > 0 then
        local rested = Try(GetXPExhaustion) or 0
        lines[#lines + 1] = ("Experience: %d%% of this level (%d of %d), rested XP left: %d%% of a level"):format(
            math.floor(xp / xpMax * 100), xp, xpMax, math.floor(rested / xpMax * 100))
    end
    local home = Try(GetBindLocation)
    if home and home ~= "" then lines[#lines + 1] = "Hearthstone set to: " .. home end

    local money = Try(GetMoney)
    if money then lines[#lines + 1] = ("Money: %dg %ds"):format(math.floor(money / 10000), math.floor(money / 100) % 100) end
    return concat(lines, "\n")
end

-- Attack, spell and defence numbers, as on the character sheet.
local function Combat()
    local parts = {}
    local function Add(label, value, format)
        if type(value) == "number" and value > 0 then
            parts[#parts + 1] = label .. " " .. (format or "%.0f"):format(value)
        end
    end
    local function Power(fn)
        local base, plus, minus = Try(fn, "player")
        return base and (base + (plus or 0) + (minus or 0))
    end
    local function Weapon(label, low, high, speed)
        if low and high and speed and high > 0 and speed > 0 then
            parts[#parts + 1] = ("%s damage %.0f-%.0f, speed %.2f (%.1f dps)"):format(label, low, high, speed, (low + high) / 2 / speed)
        end
    end

    Add("Attack power", Power(UnitAttackPower))
    Add("Melee crit", Try(GetCritChance), "%.1f%%")
    Add("Melee hit bonus", Try(GetHitModifier), "%.1f%%")
    local mainSpeed, offSpeed = Try(UnitAttackSpeed, "player")
    local mainLow, mainHigh, offLow, offHigh = Try(UnitDamage, "player")
    Weapon("Main hand", mainLow, mainHigh, mainSpeed)
    if offSpeed then Weapon("Off hand", offLow, offHigh, offSpeed) end

    local rangedSpeed, rangedLow, rangedHigh = Try(UnitRangedDamage, "player")
    if Try(IsRangedWeapon) ~= false and rangedHigh and rangedHigh > 0 then
        Add("Ranged attack power", Power(UnitRangedAttackPower))
        Add("Ranged crit", Try(GetRangedCritChance), "%.1f%%")
        Weapon("Ranged", rangedLow, rangedHigh, rangedSpeed)
    end

    -- Spell damage can differ by school (2 holy ... 7 arcane).
    local schools, low, high = { "Holy", "Fire", "Nature", "Frost", "Shadow", "Arcane" }, nil, nil
    local bySchool = {}
    for i, school in ipairs(schools) do
        local bonus = Try(GetSpellBonusDamage, i + 1)
        if bonus then
            low, high = math.min(low or bonus, bonus), math.max(high or bonus, bonus)
            bySchool[#bySchool + 1] = school .. " " .. bonus
        end
    end
    if high and high > 0 then
        parts[#parts + 1] = low == high and ("Spell damage " .. high) or ("Spell damage: " .. concat(bySchool, ", "))
    end
    Add("Healing bonus", Try(GetSpellBonusHealing))
    local mana = Try(UnitPowerMax, "player", 0)
    if mana and mana > 0 then
        Add("Spell crit", Try(GetSpellCritChance), "%.1f%%")
        Add("Spell hit bonus", Try(GetSpellHitModifier), "%.1f%%")
        local regen = Try(GetManaRegen)
        Add("Mana per 5 sec when not casting", regen and regen * 5)
    end

    Add("Dodge", Try(GetDodgeChance), "%.1f%%")
    Add("Parry", Try(GetParryChance), "%.1f%%")
    Add("Block", Try(GetBlockChance), "%.1f%%")
    if #parts == 0 then return nil end
    return "Combat stats (with current form and buffs): " .. concat(parts, "; ")
end

-- Skill lines, looked up by ID too because collapsed headers hide them from the list.
local SKILL_WEAPON, SKILL_SECONDARY, SKILL_PROFESSION = 6, 9, 11 -- skill line categories
local WEAPON_SKILLS = { 43, 44, 45, 46, 54, 55, 95, 136, 160, 162, 172, 173, 176, 226, 228, 229, 3014 }
local PROFESSION_SKILLS = { 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 762 }

local function Skills()
    if not C_SkillInfo then return nil end
    local seen, weapons, professions = {}, {}, {}
    local function Add(info, list)
        if type(info) ~= "table" or info.isHeader or seen[info.skillID] then return end
        local rank, maxRank = Usable(info.rank), Usable(info.maxRank)
        if not rank or not maxRank or rank < 1 or maxRank <= 1 then return end
        seen[info.skillID] = true
        local bonus = Usable(info.modifier) or 0
        list[#list + 1] = info.name .. " " .. rank .. "/" .. maxRank .. (bonus ~= 0 and (" (%+d)"):format(bonus) or "")
    end
    for _, id in ipairs(WEAPON_SKILLS) do Add(Try(C_SkillInfo.GetSkillLineInfoByID, id), weapons) end
    for _, id in ipairs(PROFESSION_SKILLS) do Add(Try(C_SkillInfo.GetSkillLineInfoByID, id), professions) end
    for index = 1, (Try(C_SkillInfo.GetNumSkillLines) or 0) do
        local info = Try(C_SkillInfo.GetSkillLineInfo, index)
        local category = info and info.skillLineCategoryID
        if category == SKILL_WEAPON then
            Add(info, weapons)
        elseif category == SKILL_SECONDARY or category == SKILL_PROFESSION then
            Add(info, professions)
        end
    end

    local lines = {}
    if #professions > 0 then lines[#lines + 1] = "Professions and secondary skills: " .. concat(professions, ", ") end
    if #weapons > 0 then lines[#lines + 1] = "Weapon skills: " .. concat(weapons, ", ") end
    if #lines == 0 then return nil end
    return concat(lines, "\n")
end

local function Gear()
    local items = {}
    for _, slot in ipairs(SLOT_ORDER) do
        local link = Try(GetInventoryItemLink, "player", slot)
        local name = LinkName(link)
        if name then
            local level = Try(GetItemLevelCompat, link)
            items[#items + 1] = SLOT_NAMES[slot] .. ": " .. name .. (level and (" (ilvl " .. level .. ")") or "")
        end
    end
    if #items == 0 then return nil end
    return "Equipped gear: " .. concat(items, "; ")
end

local function TalentName(configID, nodeInfo)
    local entryID = (nodeInfo.activeEntry and nodeInfo.activeEntry.entryID) or (nodeInfo.entryIDs and nodeInfo.entryIDs[1])
    local entry = entryID and Try(C_Traits.GetEntryInfo, configID, entryID)
    local definition = entry and entry.definitionID and Try(C_Traits.GetDefinitionInfo, entry.definitionID)
    if not definition then return nil end
    local name = Usable(definition.overrideName)
    if name and name ~= "" then return name end
    local spellID = definition.spellID or definition.overriddenSpellID
    return spellID and Try((C_Spell and C_Spell.GetSpellName) or GetSpellInfo, spellID)
end

-- The Forever client keeps its three talent trees as groups of nodes inside one
-- "trait" tree. Returns nil when there is no such tree.
local function TraitTalents()
    if not C_Traits or not C_Traits.GetGroupDisplayInfoByTreeID then return nil end
    local info = C_SpecializationInfo or {}
    local specGroup = Try(info.GetActiveSpecGroup)
    local configID = (specGroup and Try(info.GetCombatConfigIDForSpecGroup, specGroup))
        or (C_ClassTalents and Try(C_ClassTalents.GetActiveConfigID))
    local config = configID and Try(C_Traits.GetConfigInfo, configID)
    local treeID = config and config.treeIDs and config.treeIDs[1]
    local displays = treeID and Try(C_Traits.GetGroupDisplayInfoByTreeID, treeID)
    if not displays or #displays == 0 then return nil end
    table.sort(displays, function(x, y) return x.orderIndex < y.orderIndex end)

    local groups = {}
    for _, display in ipairs(displays) do
        groups[display.groupID] = { name = display.displayName, spent = 0, talents = {} }
    end
    local learnable = {}
    for _, nodeID in ipairs(Try(C_Traits.GetTreeNodes, treeID) or {}) do
        local node = Try(C_Traits.GetNodeInfo, configID, nodeID)
        local group
        for _, groupID in ipairs(node and node.groupIDs or {}) do
            group = group or groups[groupID]
        end
        local name = group and Usable(node.isVisible) and TalentName(configID, node)
        if name then
            local rank = Usable(node.ranksPurchased) or 0
            group.spent = group.spent + rank
            group.talents[#group.talents + 1] = { name = name, y = node.posY, x = node.posX, rank = rank, max = node.maxRanks }
            if Usable(node.canPurchaseRank) then learnable[#learnable + 1] = name end
        end
    end

    local lines, summary, trees = {}, {}, {}
    local best, bestPoints, found = nil, 0, false
    for _, display in ipairs(displays) do
        local group = groups[display.groupID]
        summary[#summary + 1] = group.name .. " " .. group.spent
        if group.spent > bestPoints then best, bestPoints = group.name, group.spent end
        table.sort(group.talents, function(a, b)
            if a.y ~= b.y then return a.y < b.y end
            return a.x < b.x
        end)
        local parts, row, lastY = {}, 0, nil
        for _, talent in ipairs(group.talents) do
            local prefix = ""
            if talent.y ~= lastY then
                row, lastY = row + 1, talent.y
                prefix = "row " .. row .. ": "
            end
            parts[#parts + 1] = prefix .. talent.name .. " " .. talent.rank .. "/" .. talent.max
        end
        if #parts > 0 then
            found = true
            trees[#trees + 1] = group.name .. " tree (" .. group.spent .. " points) - " .. concat(parts, ", ")
        end
    end
    if not found then return nil end

    lines[1] = "Talent points spent: " .. concat(summary, " / ") .. (best and (" (main tree: " .. best .. ")") or "")
    local currencies = Try(C_Traits.GetTreeCurrencyInfo, configID, treeID, false)
    local unspent = currencies and currencies[1] and Usable(currencies[1].quantity)
    if unspent then lines[#lines + 1] = "Unspent talent points: " .. unspent end
    if #learnable > 0 then lines[#lines + 1] = "Talents that can take a point right now: " .. concat(learnable, ", ") end
    for _, tree in ipairs(trees) do lines[#lines + 1] = tree end
    return concat(lines, "\n")
end

local function Talents()
    local ok, traits = pcall(TraitTalents)
    if ok and traits then return traits end

    local lines = {}

    -- Specialization-based clients.
    local getSpec = (C_SpecializationInfo and C_SpecializationInfo.GetSpecialization) or GetSpecialization
    local getSpecInfo = (C_SpecializationInfo and C_SpecializationInfo.GetSpecializationInfo) or GetSpecializationInfo
    local specIndex = Try(getSpec)
    if specIndex and specIndex > 0 then
        local _, specName, _, _, role = Try(getSpecInfo, specIndex)
        if specName then
            lines[#lines + 1] = "Specialization: " .. specName .. (role and (" (" .. role .. ")") or "")
        end
    end

    -- Talent trees (Classic style).
    local trees, summary = {}, {}
    local best, bestPoints = nil, 0
    for tab = 1, (Try(GetNumTalentTabs) or 0) do
        local a, b, c, _, e = Try(GetTalentTabInfo, tab)
        local treeName, spent
        if type(a) == "string" then
            treeName, spent = a, c -- name, texture, pointsSpent
        else
            treeName, spent = b, e -- id, name, description, icon, pointsSpent
        end
        treeName, spent = treeName or ("Tree " .. tab), tonumber(spent) or 0
        summary[#summary + 1] = treeName .. " " .. spent
        if spent > bestPoints then best, bestPoints = treeName, spent end

        local talents = {}
        for index = 1, (Try(GetNumTalents, tab) or 0) do
            local name, _, tier, _, rank, maxRank = Try(GetTalentInfo, tab, index)
            if type(name) == "table" then
                name, tier, rank, maxRank = name.name, name.tier, name.rank, name.maxRank
            end
            if type(name) == "string" then
                talents[#talents + 1] = { name = name, tier = tonumber(tier) or 0, rank = tonumber(rank) or 0, max = tonumber(maxRank) or 0 }
            end
        end
        table.sort(talents, function(x, y)
            if x.tier ~= y.tier then return x.tier < y.tier end
            return x.name < y.name
        end)
        local parts, lastTier = {}, nil
        for _, talent in ipairs(talents) do
            local prefix = ""
            if talent.tier ~= lastTier then
                prefix, lastTier = "row " .. talent.tier .. ": ", talent.tier
            end
            parts[#parts + 1] = prefix .. talent.name .. " " .. talent.rank .. "/" .. talent.max
        end
        if #parts > 0 then
            trees[#trees + 1] = treeName .. " tree (" .. spent .. " points) - " .. concat(parts, ", ")
        end
    end
    if #summary > 0 then
        lines[#lines + 1] = "Talent points spent: " .. concat(summary, " / ") .. (best and (" (main tree: " .. best .. ")") or "")
    end
    local unspent = Try(UnitCharacterPoints, "player") or Try(GetUnspentTalentPoints)
    if unspent then lines[#lines + 1] = "Unspent talent points: " .. unspent end
    for _, tree in ipairs(trees) do
        lines[#lines + 1] = tree
    end

    if #lines == 0 then return nil end
    return concat(lines, "\n")
end

local function QuestLog()
    local titles = {}
    for _, entry in ipairs(QuestLogEntries()) do
        local done = (entry.complete == 1 or entry.complete == true) and ", done" or ""
        titles[#titles + 1] = entry.title .. " (" .. tostring(entry.level or "?") .. done .. ")"
    end
    if #titles == 0 then return nil end
    return "Quest log: " .. concat(titles, "; ")
end

-- Character description, most important sections first, at most maxBytes long.
function Context.Character(maxBytes)
    local out, used = {}, 0
    for _, section in ipairs({ Basics, Combat, Gear, Talents, Skills, QuestLog }) do
        local ok, text = pcall(section)
        if ok and type(text) == "string" and text ~= "" and used + #text + 1 <= maxBytes then
            out[#out + 1] = text
            used = used + #text + 1
        end
    end
    return concat(out, "\n")
end

function Context.CharacterKey()
    return (Try(UnitName, "player") or "?") .. "-" .. (Try(GetRealmName) or "?")
end
