-- MoneyForever tracks the player’s current gold, session changes, and faction-aware
-- alt totals. The database is stored in SavedVariables so account- and realm-scoped
-- character data persists between sessions.
local addonName, addonTable = "MoneyForever", {}
MoneyForever = MoneyForever or {}

local frame = CreateFrame("Frame")
local defaults = {
    version = 1,
    characters = {},
}

-- Load the LibUIDropDownMenu library for creating dropdown menus.
local LibDD = LibStub:GetLibrary("LibUIDropDownMenu-4.0")

-- Ensure the saved-variable database exists and contains the expected structure.
-- The layout is: MoneyForeverDB.characters[realm][character] = { gold, faction, ... }
local function ensureDB()
    if type(MoneyForeverDB) ~= "table" then
        MoneyForeverDB = {}
    end

    for key, value in pairs(defaults) do
        if MoneyForeverDB[key] == nil then
            MoneyForeverDB[key] = value
        end
    end

    if type(MoneyForeverDB.characters) ~= "table" then
        MoneyForeverDB.characters = {}
    end

    return MoneyForeverDB
end

-- Normalize realm names so they can be used as stable keys without whitespace.
local function realmKey(value)
    local realm = value or GetRealmName() or "Unknown Realm"
    return string.gsub(realm, "%s+", "")
end

-- WoW Forever runs every character on one megaserver with many subrealms, so the
-- realm says nothing useful there. Group by the ruleset the character plays under
-- instead. Retail keeps grouping by realm.
local function ruleActive(ruleName)
    local rule = Enum and Enum.GameRule and Enum.GameRule[ruleName]
    if rule == nil or not (C_GameRules and C_GameRules.IsGameRuleActive) then
        return nil
    end
    local ok, active = pcall(C_GameRules.IsGameRuleActive, rule)
    if not ok then
        return nil
    end
    return active and true or false
end

local function getRulesetName()
    local rp = ruleActive("RPRuleset")
    local pvp = ruleActive("PvPRuleset")
    local hardcore = ruleActive("HardcoreRuleset")
    if rp == nil or pvp == nil or hardcore == nil then
        return nil -- rule API unavailable (Retail) or not ready yet
    end

    if hardcore then
        return "Hardcore"
    elseif rp and pvp then
        return "RP PvP"
    elseif rp then
        return "RP PvE"
    elseif pvp then
        return "PvP"
    end
    return "PvE"
end

local usesRulesets = false
local function getGroupKey()
    local ruleset = getRulesetName()
    if ruleset then
        usesRulesets = true
        return ruleset
    end
    return realmKey(GetRealmName())
end

-- Move records saved under the old per-subrealm key into the ruleset group.
local function migrateRealmRecord(db, group, name)
    if not usesRulesets then
        return
    end
    local realm = realmKey(GetRealmName())
    local old = db.characters[realm]
    if realm == group or type(old) ~= "table" or type(old[name]) ~= "table" then
        return
    end
    if type(db.characters[group]) ~= "table" then
        db.characters[group] = {}
    end
    if db.characters[group][name] == nil then
        db.characters[group][name] = old[name]
    end
    old[name] = nil
    if next(old) == nil then
        db.characters[realm] = nil
    end
end

-- Character names are used directly as keys within each realm table and must
-- include the last name when it exists so characters with the same first name
-- remain distinct.
local function characterKey(value)
    local firstName, lastName = UnitName("player")
    if type(value) == "string" and value ~= "" then
        local firstPart, secondPart = string.match(value, "^(.-)%s+(.-)$")
        if firstPart and secondPart then
            firstName = firstPart
            lastName = secondPart
        else
            firstName = value
            lastName = ""
        end
    end

    if type(firstName) ~= "string" or firstName == "" then
        firstName = "Unknown"
    end

    if type(lastName) ~= "string" then
        lastName = ""
    end

    if lastName ~= "" then
        return firstName .. " " .. lastName
    end

    return firstName
end

-- WoW Forever exposes the character name as first and last parts directly when
-- available. When the last name is not present, it remains empty and the addon
-- stores the single name as the first name.
local function getPlayerNameParts()
    local firstName, lastName = UnitName("player")

    if type(firstName) ~= "string" or firstName == "" then
        firstName = "Unknown"
    end

    if type(lastName) ~= "string" then
        lastName = ""
    end

    return firstName, lastName
end

local function getCurrentFaction()
    local faction = UnitFactionGroup("player")
    if type(faction) ~= "string" or faction == "" then
        return "Neutral"
    end
    return faction
end

local function getCurrentRecord()
    local db = ensureDB()
    local realm = getGroupKey()
    local name = characterKey()
    migrateRealmRecord(db, realm, name)

    if type(db.characters[realm]) ~= "table" then
        db.characters[realm] = {}
    end

    if type(db.characters[realm][name]) ~= "table" then
        local firstName, lastName = getPlayerNameParts()
        db.characters[realm][name] = {
            gold = 0,
            faction = getCurrentFaction(),
            firstName = firstName,
            lastName = lastName,
            date = "",
            sessionStart = 0,
            sessionNet = 0,
            todayStart = 0,
            todayNet = 0,
        }
    else
        local firstName, lastName = getPlayerNameParts()
        db.characters[realm][name].firstName = firstName
        db.characters[realm][name].lastName = lastName
        db.characters[realm][name].faction = getCurrentFaction()
    end

    return db.characters[realm][name]
end

-- Format a money value from copper into a compact WoW-style string without trailing
-- zero denominations, e.g. 12 c, 5 s, or 1 g 2 s 3 c.
local function formatMoney(value)
    local absValue = math.abs(value)
    local sign = value < 0 and "-" or ""
    local gold = math.floor(absValue / 10000)
    local silver = math.floor((absValue % 10000) / 100)
    local copper = absValue % 100

    local parts = {}
    if gold > 0 then
        table.insert(parts, string.format("%d g", gold))
    end
    if silver > 0 then
        table.insert(parts, string.format("%d s", silver))
    end
    if copper > 0 or #parts == 0 then
        table.insert(parts, string.format("%d c", copper))
    end

    if #parts == 0 then
        return "0 c"
    end

    return sign .. table.concat(parts, " ")
end

local function formatMoneyWithIcons(value)
    local absValue = math.abs(value)
    local sign = value < 0 and "-" or ""
    local gold = math.floor(absValue / 10000)
    local silver = math.floor((absValue % 10000) / 100)
    local copper = absValue % 100

    local goldIcon = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
    local silverIcon = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
    local copperIcon = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"

    local parts = {}
    if gold > 0 then
        table.insert(parts, string.format("%d%s", gold, goldIcon))
    end
    if silver > 0 then
        table.insert(parts, string.format("%d%s", silver, silverIcon))
    end
    if copper > 0 or #parts == 0 then
        table.insert(parts, string.format("%d%s", copper, copperIcon))
    end

    return sign .. table.concat(parts, " ")
end

-- Signed, colored money change: green for a gain, red for a loss.
local function formatChange(value)
    if value > 0 then
        return "|cff40ff40+" .. formatMoney(value) .. "|r"
    elseif value < 0 then
        return "|cffff4d4d" .. formatMoney(value) .. "|r"
    end
    return formatMoney(0)
end

local function formatTrend(week, month)
    return string.format("(7d %s, 30d %s)", formatChange(week), formatChange(month))
end

-- Rolling windows used for trends, in days, counting today.
local WEEK_DAYS = 7
local MONTH_DAYS = 30

-- Date key of the first day in a window. Noon keeps DST shifts from skipping a day.
local function windowStartKey(days)
    local day = date("*t", time())
    day.day = day.day - (days - 1)
    day.hour = 12
    day.isdst = nil
    return date("%Y-%m-%d", time(day))
end

-- history maps a date to the gold held when that day was first seen. Only the
-- longest window is kept, so SavedVariables stays small.
local function recordHistory(record, dateKey)
    if type(record.history) ~= "table" then
        record.history = {}
    end

    if record.history[dateKey] ~= nil then
        return
    end
    record.history[dateKey] = record.todayStart

    local oldest = windowStartKey(MONTH_DAYS)
    for day in pairs(record.history) do
        if day < oldest then
            record.history[day] = nil
        end
    end
end

-- Net gold change over a window: current gold minus the opening gold of the first
-- day played inside it. A character not played in the window has not changed.
local function getRecordChange(record, days)
    if type(record.history) ~= "table" then
        return 0
    end

    local oldest = windowStartKey(days)
    local firstDay
    for day in pairs(record.history) do
        if day >= oldest and (firstDay == nil or day < firstDay) then
            firstDay = day
        end
    end

    if not firstDay then
        return 0
    end

    return (tonumber(record.gold) or 0) - record.history[firstDay]
end

-- Return a flat list of all tracked characters for sorting and faction summaries.
local function getPlayerList()
    local db = ensureDB()
    local records = {}
    local currentRealm = getGroupKey()
    local currentName = characterKey()

    for realm, chars in pairs(db.characters) do
        if type(chars) == "table" then
            for name, data in pairs(chars) do
                if type(data) == "table" then
                    table.insert(records, {
                        realm = realm,
                        name = name,
                        gold = tonumber(data.gold) or 0,
                        week = getRecordChange(data, WEEK_DAYS),
                        month = getRecordChange(data, MONTH_DAYS),
                        faction = data.faction or getCurrentFaction(),
                        firstName = data.firstName or "",
                        lastName = data.lastName or "",
                    })
                end
            end
        end
    end

    table.sort(records, function(a, b)
        if a.gold == b.gold then
            return a.name < b.name
        end
        return a.gold > b.gold
    end)

    return records, currentRealm, currentName
end

-- Update the current character’s live data: current gold, session change, and daily change.
local function refreshCurrentRecord(resetSession)
    local currentMoney = GetMoney() or 0
    local record = getCurrentRecord()
    local dateKey = date("%Y-%m-%d", time())

    if resetSession or record.sessionStart == nil or record.sessionStart == 0 then
        record.sessionStart = currentMoney
        record.sessionNet = 0
    end

    record.faction = getCurrentFaction()

    if record.date ~= dateKey then
        record.date = dateKey
        record.todayStart = currentMoney
        record.todayNet = 0
    end

    record.gold = currentMoney
    record.sessionNet = currentMoney - record.sessionStart
    record.todayNet = currentMoney - record.todayStart
    recordHistory(record, dateKey)
end

-- Public helpers used by the DataBroker display and dropdown menu.
function MoneyForever.GetCurrentGoldText()
    local record = getCurrentRecord()
    refreshCurrentRecord()
    return formatMoney(record.gold)
end

-- Collect just the records for a single faction so alts can be summed and grouped.
local function getFactionRecords(faction)
    local records, currentRealm, currentName = getPlayerList()
    local factionRecords = {}

    for _, entry in ipairs(records) do
        if entry.faction == faction then
            table.insert(factionRecords, entry)
        end
    end

    return factionRecords, currentRealm, currentName
end

local function getFactionTotal(faction)
    local total = 0
    local records = getFactionRecords(faction)

    for _, entry in ipairs(records) do
        total = total + (tonumber(entry.gold) or 0)
    end

    return total
end

local function hasFactionData(faction)
    local records = getFactionRecords(faction)
    return #records > 0
end

local function getEntriesTotal(entries)
    local total = 0
    for _, entry in ipairs(entries or {}) do
        total = total + (tonumber(entry.gold) or 0)
    end
    return total
end

local function getEntriesTrend(entries)
    local week, month = 0, 0
    for _, entry in ipairs(entries or {}) do
        week = week + entry.week
        month = month + entry.month
    end
    return formatTrend(week, month)
end

-- Menu row texts, shared by the menu and the width measurement.
local function getEntryText(entry)
    return string.format("%s: %s %s", entry.name, formatMoney(entry.gold), formatTrend(entry.week, entry.month))
end

local function getGroupTotalText(entries)
    local label = usesRulesets and "Ruleset total" or "Server total"
    return string.format("%s: %s %s", label, formatMoney(getEntriesTotal(entries)), getEntriesTrend(entries))
end

local function getGrandTotalText(entries)
    return string.format("Grand total: %s %s", formatMoney(getEntriesTotal(entries)), getEntriesTrend(entries))
end

local function removeCharacterRecord(realm, name)
    if type(realm) ~= "string" or realm == "" or type(name) ~= "string" or name == "" then
        return false, "Invalid character reference."
    end

    local currentRealm = getGroupKey()
    local currentName = characterKey()
    if realm == currentRealm and name == currentName then
        return false, "Cannot remove data for the currently logged-in character."
    end

    local db = ensureDB()
    if type(db.characters[realm]) ~= "table" or db.characters[realm][name] == nil then
        return false, "Character data was not found."
    end

    db.characters[realm][name] = nil
    if next(db.characters[realm]) == nil then
        db.characters[realm] = nil
    end

    return true
end

local deleteCharacterPopupId = "MONEYFOREVER_CONFIRM_DELETE_CHARACTER"
StaticPopupDialogs[deleteCharacterPopupId] = {
    text = "Delete saved data for %s?\nThis cannot be undone.",
    button1 = YES,
    button2 = NO,
    OnAccept = function(_, data)
        if type(data) ~= "table" then
            print("MoneyForever: Could not remove character data.")
            return
        end

        local removed, reason = removeCharacterRecord(data.realm, data.name)
        if removed then
            print(string.format("MoneyForever: Removed saved data for %s-%s.", data.name, data.realm))
        else
            print(string.format("MoneyForever: %s", reason or "Could not remove character data."))
        end
        LibDD:CloseDropDownMenus()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = STATICPOPUP_NUMDIALOGS,
}

local function promptRemoveCharacterRecord(realm, name)
    if type(realm) ~= "string" or realm == "" or type(name) ~= "string" or name == "" then
        print("MoneyForever: Invalid character reference.")
        return
    end

    LibDD:CloseDropDownMenus()

    local characterLabel = string.format("%s-%s", name, realm)
    local popup = StaticPopup_Show(deleteCharacterPopupId, characterLabel, nil, { realm = realm, name = name })
    if not popup then
        print("MoneyForever: Could not show delete confirmation.")
    end
end

local function getNewestDropdownButton(level)
    local listFrame = _G["L_DropDownList" .. level]
    if not listFrame or not listFrame.numButtons or listFrame.numButtons < 1 then
        return nil
    end

    return _G[listFrame:GetName() .. "Button" .. listFrame.numButtons]
end

local function hideDeleteIcon(button)
    if button and button.MoneyForeverDeleteButton then
        button.MoneyForeverDeleteButton:Hide()
    end
end

local function getLevelTwoMenuMinWidth(grouped, menuList)
    local measure = MoneyForever._menuWidthMeasure
    if not measure then
        measure = UIParent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        MoneyForever._menuWidthMeasure = measure
    end

    local widestText = 0

    for realm, realmEntries in pairs(grouped) do
        measure:SetText(realm)
        widestText = math.max(widestText, measure:GetStringWidth() or 0)

        for _, entry in ipairs(realmEntries) do
            measure:SetText(getEntryText(entry))
            widestText = math.max(widestText, measure:GetStringWidth() or 0)
        end

        measure:SetText(getGroupTotalText(realmEntries))
        widestText = math.max(widestText, measure:GetStringWidth() or 0)
    end

    measure:SetText(getGrandTotalText(getFactionRecords(menuList)))
    widestText = math.max(widestText, measure:GetStringWidth() or 0)

    return math.ceil(widestText) + 25
end

local function configureDeleteIcon(button, realm, name)
    if not button then
        return
    end

    local deleteButton = button.MoneyForeverDeleteButton
    if not deleteButton then
        deleteButton = CreateFrame("Button", nil, button)
        deleteButton:SetSize(16, 16)
        deleteButton:SetPoint("RIGHT", button, "RIGHT", -8, 0)
        deleteButton:SetNormalTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")
        deleteButton:SetPushedTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Down")
        deleteButton:SetHighlightTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Highlight", "ADD")
        deleteButton:GetNormalTexture():SetVertexColor(1, 0.2, 0.2, 1)
        deleteButton:GetPushedTexture():SetVertexColor(1, 0.2, 0.2, 1)
        deleteButton:SetScript("OnEnter", function(self)
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText("|cffff4d4dDelete saved character data|r")
                GameTooltip:Show()
            end
        end)
        deleteButton:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
        button.MoneyForeverDeleteButton = deleteButton
    end

    deleteButton.realm = realm
    deleteButton.characterName = name
    deleteButton:SetScript("OnClick", function(self)
        promptRemoveCharacterRecord(self.realm, self.characterName)
    end)
    deleteButton:Show()
end

function MoneyForever.GetCurrentFactionTotal()
    local currentFaction = getCurrentFaction()
    return getFactionTotal(currentFaction)
end

function MoneyForever.GetSessionText()
    local record = getCurrentRecord()
    refreshCurrentRecord()
    return formatMoney(record.sessionNet)
end

function MoneyForever.GetTodayText()
    local record = getCurrentRecord()
    refreshCurrentRecord()
    return formatMoney(record.todayNet)
end

function MoneyForever.GetWeekText()
    refreshCurrentRecord()
    return formatChange(getRecordChange(getCurrentRecord(), WEEK_DAYS))
end

function MoneyForever.GetMonthText()
    refreshCurrentRecord()
    return formatChange(getRecordChange(getCurrentRecord(), MONTH_DAYS))
end

function MoneyForever.GetTooltipText()
    refreshCurrentRecord()

    local lines = {
        "MoneyForever",
        "Current: " .. MoneyForever.GetCurrentGoldText(),
        "Session: " .. MoneyForever.GetSessionText(),
        "Today: " .. MoneyForever.GetTodayText(),
        "7 days: " .. MoneyForever.GetWeekText(),
        "30 days: " .. MoneyForever.GetMonthText(),
        "",
    }

    local function addFactionSection(factionName, factionValue)
        if not hasFactionData(factionValue) then
            return
        end

        local records, currentRealm, currentName = getFactionRecords(factionValue)
        local names = {}
        local grouped = {}
        local groupNames = {}

        for _, entry in ipairs(records) do
            if not grouped[entry.realm] then
                grouped[entry.realm] = {}
                table.insert(groupNames, entry.realm)
            end
            table.insert(grouped[entry.realm], entry)

            if not (entry.realm == currentRealm and entry.name == currentName) then
                local label = usesRulesets and string.format("%s (%s)", entry.name, entry.realm)
                    or string.format("%s-%s", entry.name, (string.gsub(entry.realm, "%s+", "")))
                table.insert(names, string.format("%s: %s %s", label, formatMoney(entry.gold), formatTrend(entry.week, entry.month)))
            end
        end

        table.insert(lines, factionName .. " alts:")
        for _, line in ipairs(names) do
            table.insert(lines, line)
        end
        table.sort(groupNames)
        for _, group in ipairs(groupNames) do
            local entries = grouped[group]
            table.insert(lines, string.format("%s %s total: %s %s", factionName, group, formatMoney(getEntriesTotal(entries)), getEntriesTrend(entries)))
        end
        table.insert(lines, string.format("%s total: %s %s", factionName, formatMoney(getEntriesTotal(records)), getEntriesTrend(records)))
        table.insert(lines, "")
    end

    addFactionSection("Alliance", "Alliance")
    addFactionSection("Horde", "Horde")

    return table.concat(lines, "\n")
end

function MoneyForever.GetButtonText()
    local record = getCurrentRecord()
    refreshCurrentRecord()
    return formatMoneyWithIcons(record.gold)
end

local function printSummary()
    print(MoneyForever.GetTooltipText())
end

SLASH_MONEYFOREVER1 = "/moneyforever"
SLASH_MONEYFOREVER2 = "/mf"
SlashCmdList["MONEYFOREVER"] = printSummary

frame:SetScript("OnEvent", function(self, event, ...)
    if event == "PLAYER_ENTERING_WORLD" then
        -- A fresh login starts a new session; /reload and zoning keep the current one.
        local isInitialLogin = ...
        refreshCurrentRecord(isInitialLogin)
    elseif event == "PLAYER_LOGIN" or event == "PLAYER_MONEY" then
        refreshCurrentRecord()
    end
end)

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_MONEY")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")

-- Main dropdown menu builder for the data source. Level 1 shows summary info and
-- faction entries; Level 2 expands into the alt list for the selected faction.
local function buildDropdownMenu(menuFrame, level, menuList)
    local info = LibDD:UIDropDownMenu_CreateInfo()

    if level == 1 then
        info.isTitle = true
        info.text = "MoneyForever"
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "Current: " .. MoneyForever.GetCurrentGoldText()
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "Current faction total: " .. formatMoney(MoneyForever.GetCurrentFactionTotal())
        info.isTitle = true
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "Faction trend: " .. getEntriesTrend(getFactionRecords(getCurrentFaction()))
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "Session: " .. MoneyForever.GetSessionText()
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "Today: " .. MoneyForever.GetTodayText()
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "7 days: " .. MoneyForever.GetWeekText()
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = "30 days: " .. MoneyForever.GetMonthText()
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)

        if hasFactionData("Alliance") then
            info = LibDD:UIDropDownMenu_CreateInfo()
            info.text = "Alliance"
            info.value = "Alliance"
            info.menuList = "Alliance"
            info.hasArrow = true
            info.notCheckable = true
            LibDD:UIDropDownMenu_AddButton(info, level)
        end

        if hasFactionData("Horde") then
            info = LibDD:UIDropDownMenu_CreateInfo()
            info.text = "Horde"
            info.value = "Horde"
            info.menuList = "Horde"
            info.hasArrow = true
            info.notCheckable = true
            LibDD:UIDropDownMenu_AddButton(info, level)
        end
    elseif level == 2 and (menuList == "Alliance" or menuList == "Horde") then
        local records = getFactionRecords(menuList)
        local grouped = {}

        for _, entry in ipairs(records) do
            local realm = entry.realm or "Unknown Realm"
            if not grouped[realm] then
                grouped[realm] = {}
            end
            table.insert(grouped[realm], entry)
        end

        local realmNames = {}
        for realm in pairs(grouped) do
            table.insert(realmNames, realm)
        end
        table.sort(realmNames)
        local levelTwoMinWidth = getLevelTwoMenuMinWidth(grouped, menuList)

        for _, realm in ipairs(realmNames) do
            local realmEntries = grouped[realm]
            table.sort(realmEntries, function(a, b)
                return (a.name or "") < (b.name or "")
            end)

            info = LibDD:UIDropDownMenu_CreateInfo()
            info.isTitle = true
            info.text = realm
            info.minWidth = levelTwoMinWidth
            info.notCheckable = true
            LibDD:UIDropDownMenu_AddButton(info, level)
            local realmButton = getNewestDropdownButton(level)
            hideDeleteIcon(realmButton)

            for _, entry in ipairs(realmEntries) do
                info = LibDD:UIDropDownMenu_CreateInfo()
                info.text = getEntryText(entry)
                info.minWidth = levelTwoMinWidth
                info.notCheckable = true
                LibDD:UIDropDownMenu_AddButton(info, level)
                local entryButton = getNewestDropdownButton(level)
                configureDeleteIcon(entryButton, entry.realm, entry.name)
            end

            info = LibDD:UIDropDownMenu_CreateInfo()
            info.text = getGroupTotalText(realmEntries)
            info.isTitle = true
            info.minWidth = levelTwoMinWidth
            info.notCheckable = true
            LibDD:UIDropDownMenu_AddButton(info, level)
            local realmTotalButton = getNewestDropdownButton(level)
            hideDeleteIcon(realmTotalButton)
        end

        info = LibDD:UIDropDownMenu_CreateInfo()
        info.text = getGrandTotalText(records)
        info.isTitle = true
        info.minWidth = levelTwoMinWidth
        info.notCheckable = true
        LibDD:UIDropDownMenu_AddButton(info, level)
        local totalButton = getNewestDropdownButton(level)
        hideDeleteIcon(totalButton)
    end
end

if LibStub and LibStub:GetLibrary("LibDataBroker-1.1", true) then
    local LDB = LibStub:GetLibrary("LibDataBroker-1.1", true)
    MoneyForever.DropDown = LibDD:Create_UIDropDownMenu("MoneyForeverDropDownMenu", UIParent)
    LibDD:UIDropDownMenu_Initialize(MoneyForever.DropDown, buildDropdownMenu, "MENU")

    MoneyForever.LDB = LDB:NewDataObject("MoneyForever", {
        type = "data source",
        text = formatMoneyWithIcons(0),
        icon = "Interface\\Icons\\INV_Misc_Coin_01",
        label = "MoneyForever",
        OnClick = function(self, button)
            if button == "RightButton" then
                printSummary()
                return
            end
        end,
        OnEnter = function(self)
            LibDD:ToggleDropDownMenu(1, nil, MoneyForever.DropDown, self, 0, 0)
        end,
        OnLeave = function(self)
            local overSource = self:IsMouseOver()
            local overMenu = MoneyForever.DropDown and MoneyForever.DropDown:IsMouseOver()
            local list1 = _G.L_DropDownList1
            local list2 = _G.L_DropDownList2
            local overList1 = list1 and list1:IsShown() and list1:IsMouseOver()
            local overList2 = list2 and list2:IsShown() and list2:IsMouseOver()

            if not (overSource or overMenu or overList1 or overList2) then
                LibDD:CloseDropDownMenus()
            end
        end,
    })

    local function updateLDB()
        if MoneyForever.LDB then
            local record = getCurrentRecord()
            refreshCurrentRecord()
            MoneyForever.LDB.text = formatMoneyWithIcons(record.gold)
        end
    end

    frame:SetScript("OnUpdate", function(self, elapsed)
        if not self._moneyInterval then
            self._moneyInterval = 0
        end
        self._moneyInterval = self._moneyInterval + elapsed
        if self._moneyInterval >= 1 then
            self._moneyInterval = 0
            updateLDB()
        end
    end)
end
