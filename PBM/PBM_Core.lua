-- ============================================================
--  PBM_Core.lua  |  Init, events, slash commands, frame factory
-- ============================================================
PBM       = PBM       or {}
PBM.State = PBM.State or {}

PBM.State.allFrames        = PBM.State.allFrames        or {}
PBM.State.strategyPending  = PBM.State.strategyPending  or {}  -- [botName] = {frame, step}
PBM.State.lastQueriedMenu  = PBM.State.lastQueriedMenu  or {}  -- [botName] = menuFrame (most-recently-opened)
PBM.State.pickingPending   = PBM.State.pickingPending   or {}  -- [botName] = {name,spec} while waiting for "Picking X" reply

local function CoreTimerAfter(delay, func)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, func)
    else
        local elapsed = 0
        local f = CreateFrame("Frame")
        f:SetScript("OnUpdate", function(self, dt)
            elapsed = elapsed + dt
            if elapsed >= delay then
                self:SetScript("OnUpdate", nil)
                func()
            end
        end)
    end
end

function PBM.OnBridgeTalentSpecApplied(botName, wowSpec)
    local pending = PBM.State.pickingPending[botName]
    wowSpec = wowSpec or (pending and pending.spec)
    PBM.State.pickingPending[botName] = nil
    local index = PBM.FindTrackedRowIndexByName and PBM.FindTrackedRowIndexByName(botName)
    if index and wowSpec then
        LichborneTrackerDB.rows[index].spec = wowSpec
        if PBM.RefreshRows then PBM.RefreshRows() end
        if PBM.RefreshOverviewRows then PBM.RefreshOverviewRows() end
        if PBM.RefreshRaidRows then PBM.RefreshRaidRows() end
    end
    local menuFrame = PBM.State.lastQueriedMenu[botName]
    if not menuFrame or not menuFrame:IsShown() or menuFrame.botName ~= botName then return end

    if wowSpec and menuFrame.specBtn then
        menuFrame.specBtn.icon:SetTexture(PBM.SPEC_ICONS[wowSpec] or "Interface\\Icons\\INV_Misc_QuestionMark")
    end
    if menuFrame.clearStratDisplay then menuFrame.clearStratDisplay() end
    if menuFrame.resetAllIcons then menuFrame.resetAllIcons() end
    if menuFrame.resetRoleIcons then menuFrame.resetRoleIcons() end
    if menuFrame.resetSpecIcons then menuFrame.resetSpecIcons() end
    menuFrame._specUserSet = nil
    PBM.QueryBotStrategies(botName, menuFrame, true)
end

-- ── Event Handler ────────────────────────────────────────────

local _coreFrame = CreateFrame("Frame")
_coreFrame:RegisterEvent("ADDON_LOADED")
_coreFrame:RegisterEvent("PLAYER_LOGIN")
_coreFrame:RegisterEvent("PLAYER_LOGOUT")
_coreFrame:RegisterEvent("CHAT_MSG_WHISPER")
_coreFrame:RegisterEvent("CHAT_MSG_SAY")
_coreFrame:RegisterEvent("CHAT_MSG_PARTY")
_coreFrame:RegisterEvent("CHAT_MSG_RAID")
_coreFrame:RegisterEvent("CHAT_MSG_GUILD")
_coreFrame:RegisterEvent("CHAT_MSG_OFFICER")
_coreFrame:RegisterEvent("CHAT_MSG_CHANNEL")
_coreFrame:RegisterEvent("CHAT_MSG_ADDON")
_coreFrame:SetScript("OnEvent", function(self, event, arg1, arg2, arg3, arg4)
    if event == "ADDON_LOADED" and arg1 == "PlayerBotManager" then
        PBM.InitConfig()

    elseif event == "PLAYER_LOGIN" then
        for key, frame in pairs(PBM.State.allFrames) do
            PBM.RestoreFramePos(key, frame)
        end

    elseif event == "PLAYER_LOGOUT" then
        PBM.ClearQueue()
        for key, frame in pairs(PBM.State.allFrames) do
            PBM.SaveFramePos(key, frame)
        end

    elseif event == "CHAT_MSG_ADDON" then
        if PBM.HandleBridgeAddonMessage and PBM.HandleBridgeAddonMessage(arg1, arg2, arg4) then return end

    elseif event ~= "CHAT_MSG_WHISPER" then
        if PBM.HandleBridgeMessage and PBM.HandleBridgeMessage(arg1, arg2) then return end

    elseif event == "CHAT_MSG_WHISPER" then
        -- arg1 = message text, arg2 = sender name
        if PBM.HandleBridgeMessage and PBM.HandleBridgeMessage(arg1, arg2) then return end
        if arg1 == "Hello!" or arg1 == "你好" then
            PBM.QueryBotStrategies(arg2, nil, false)
        end
    end
end)

-- ── Strategy color-coding ────────────────────────────────────
PBM.STRATEGY_COLORS = {
    -- CO strategies
    ["tank"]          = "ff6655",   -- coral red
    ["tank assist"]   = "ff8833",   -- orange
    ["heal"]          = "44ff88",   -- mint green
    ["healer dps"]    = "88ff44",   -- lime
    ["offheal"]       = "55cc77",   -- medium green
    ["bear"]          = "cc9933",   -- amber
    ["cat"]           = "44ddcc",   -- teal
    ["cat aoe"]       = "22aabb",   -- dark teal
    ["melee"]         = "ddaa00",   -- dark gold
    ["caster"]        = "bb99ff",   -- lavender
    ["caster aoe"]    = "dd44ff",   -- violet
    ["caster debuff"] = "9922cc",   -- deep purple
    ["aoe"]           = "ff4488",   -- hot pink
    ["dps aoe"]       = "ff6699",   -- salmon pink
    ["dps assist"]    = "00ccff",   -- bright cyan
    ["avoid aoe"]     = "7799ff",   -- periwinkle
    ["behind"]        = "ee8844",   -- terra cotta
    ["boost"]         = "ff9900",   -- deep orange-gold
    ["formation"]     = "5599ee",   -- cornflower blue
    ["cast time"]     = "ffff88",   -- pale yellow
    ["frost"]         = "bbddff",   -- ice blue
    ["potions"]       = "00ffaa",   -- mint teal
    ["racials"]       = "cc88ff",   -- lilac
    ["cure"]          = "00eeff",   -- bright cyan-blue
    ["default"]       = "888888",   -- grey (system)
    ["duel"]          = "888888",   -- grey (system)
    ["chat"]          = "888888",   -- grey (system)
    ["emote"]         = "888888",   -- grey (system)
    ["quest"]         = "888888",   -- grey (system)
    -- NC strategies
    ["food"]          = "d4af37",   -- dark gold (loot tier)
    ["loot"]          = "d4af37",   -- dark gold (loot tier)
    ["gather"]        = "d4af37",   -- dark gold (loot tier)
    ["mount"]         = "888888",   -- grey (system)
    ["buff"]          = "ffdd00",   -- warm yellow
    ["bmana"]         = "ffcc00",   -- gold
    ["bdps"]          = "ffcc00",   -- gold
    ["guard"]         = "aaaa44",   -- olive
    ["pvp"]           = "ff2222",   -- bright red
    -- Added: missing common strategy
    ["save mana"]     = "888888",   -- grey (system)
    -- Added: Paladin
    ["bthreat"]       = "ff6655",   -- coral red (same as tank)
    ["barmor"]        = "cc9933",   -- amber
    ["bcast"]         = "3355ff",   -- deep blue (same as bmana)
    ["bhealth"]       = "44ff88",   -- mint green
    ["bstats"]        = "ffdd00",   -- warm yellow
    ["baoe"]          = "ff4488",   -- hot pink
    ["rshadow"]       = "9922cc",   -- deep purple
    ["rfrost"]        = "bbddff",   -- ice blue
    ["rfire"]         = "ff4400",   -- fire red
    ["offheal"]       = "55cc77",   -- medium green
    ["healer dps"]    = "88ff44",   -- lime
    ["bspeed"]        = "44aaff",   -- sky blue
    ["rnature"]       = "44aa44",   -- forest green
    -- Added: Hunter
    ["bm"]            = "ABD473",   -- hunter class color
    ["mm"]            = "88cc55",   -- slightly different green
    ["surv"]          = "669933",   -- darker green
    ["trap weave"]    = "cc8822",   -- dark amber
    ["pet"]           = "aaccaa",   -- muted green-gray
    -- Added: Rogue
    ["stealth"]       = "888844",   -- dark olive
    ["stealthed"]     = "aaaa00",   -- yellow-olive
    ["cc"]            = "ff88aa",   -- soft pink (shared CC color)
    -- Added: Shaman totems
    ["strength of earth"] = "cc8833",
    ["stoneskin"]         = "aaaaaa",
    ["tremor"]            = "cc6600",
    ["earthbind"]         = "887755",
    ["searing"]           = "ff6600",
    ["magma"]             = "ee3300",
    ["flametongue"]       = "ff9900",
    ["wrath"]             = "ffdd00",   -- Totem of Wrath
    ["wrath of shaman"]   = "ffdd00",   -- alias
    ["frost resistance"]  = "bbddff",
    ["healing stream"]    = "44ffaa",
    ["mana spring"]       = "3355ff",
    ["cleansing"]         = "00eeff",
    ["fire resistance"]   = "ff4400",
    ["wrath of air"]      = "ddddff",
    ["windfury"]          = "88aaff",
    ["nature resistance"] = "44aa44",
    ["grounding"]         = "aaaaff",
    -- Added: Warlock
    ["affli"]              = "8787ED",   -- warlock class color
    ["demo"]               = "6655cc",   -- darker purple
    ["destro"]             = "ff3300",   -- destruction red
    ["meta melee"]         = "aa44ff",   -- violet
    ["curse of agony"]     = "cc22cc",
    ["curse of elements"]  = "aa00ff",
    ["curse of doom"]      = "880088",
    ["curse of exhaustion"]= "996699",
    ["curse of tongues"]   = "bb44bb",
    ["curse of weakness"]  = "aa6688",
    ["imp"]                = "ff9944",
    ["voidwalker"]         = "5544aa",
    ["succubus"]           = "ee44aa",
    ["felhunter"]          = "6644aa",
    ["felguard"]           = "884499",
    ["ss self"]            = "aaaaaa",
    ["ss master"]          = "ffdd00",
    ["ss tank"]            = "ff6655",
    ["ss healer"]          = "44ff88",
    ["firestone"]          = "ff4400",
    ["spellstone"]         = "aa88ff",
    -- Added: Death Knight
    ["blood"]              = "C41F3B",   -- DK class color
    ["unholy"]             = "336633",   -- dark green
    ["frost aoe"]          = "aaddff",   -- light ice blue
    ["unholy aoe"]         = "226622",   -- darker green
    ["pull"]               = "ffaa44",   -- warm orange
    -- Added: Mage
    ["arcane"]             = "cc88ff",   -- purple-lavender
    ["fire"]               = "ff6600",   -- fire orange
    ["frostfire"]          = "8899ff",   -- blue-purple blend
    ["firestarter"]        = "ffbb44",   -- warm yellow-orange
    -- Added: Warrior
    ["arms"]               = "cc9944",   -- dark gold
    ["fury"]               = "dd5522",   -- dark orange-red
    -- Added: Druid (already have cat aoe and caster debuff above)
    -- Added: Shaman specs
    ["ele"]                = "44aaee",   -- sky teal (elemental)
    ["enh"]                = "cc8833",   -- amber (enhancement)
    ["resto"]              = "44cc88",   -- mint (restoration)
    -- Added: Priest
    ["holy heal"]          = "ffffff",   -- white (priest class color)
    ["shadow"]             = "9966cc",   -- medium purple
    ["holy dps"]           = "ffddaa",   -- pale gold
    ["shadow debuff"]      = "882299",   -- dark purple
    -- Added: Rogue/Paladin/shared
    ["dps"]                = "ddaa00",   -- dark gold (generic DPS)
    -- Added: missing common strategies
    ["passive"]            = "aabb55",   -- yellow-green
    ["aggressive"]         = "aabb55",   -- yellow-green (matches passive)
    ["tank face"]          = "ff9966",   -- peach-orange
    ["nc"]                 = "888888",   -- grey (system)
    ["follow"]             = "7799bb",   -- muted steel blue
    ["melee"]              = "ddaa77",   -- muted tan (Druid physical)
}

local function ColorizeStrategies(msg, cls)
    if not msg:match("^Strategies:") then return msg end
    local rest = msg:sub(12)

    -- Build a fast tier + lab lookup for this class if we have one
    local tierLookup = {}
    if cls and PBM and PBM.CLASS_STRAT_LIST and PBM.CLASS_STRAT_LIST[cls] then
        for _, entry in ipairs(PBM.CLASS_STRAT_LIST[cls]) do
            tierLookup[entry.n:lower()] = entry.t
        end
    end
    local clsHex = cls and PBM and PBM.CLASS_COLOR_HEX and PBM.CLASS_COLOR_HEX[cls]

    local parts = {}
    for token in rest:gmatch("[^,]+") do
        local name = token:match("^%s*(.-)%s*$")
        if name ~= "" then
            local lname = name:lower()
            local tier  = tierLookup[lname] or 5
            local color
            if tier == 1 then
                if lname == "pvp" then
                    color = "ee4433"                               -- red
                else
                    color = clsHex or "999999"                     -- class color
                end
            elseif tier == 2 then
                color = "ffff00"                                   -- yellow (healer/buffs)
            elseif tier == 3 then
                color = "ff8000"                                   -- orange (cross-role)
            elseif tier == 4 then
                color = "d4af37"                                   -- dark gold (loot/gather/food)
            else
                color = PBM.STRATEGY_COLORS[lname] or "888888"   -- T5 per-strategy or fallback
            end
            parts[#parts + 1] = "|cff" .. color .. name .. "|r"
        end
    end
    return "|cffd4af37Strategies:|r " .. table.concat(parts, "|cff666666, |r")
end

-- Map lowercased spec names from bot login messages to PBM spec names
local SPEC_NAME_MAP = {
    -- Druid
    ["balance"]="Balance", ["feral"]="Feral", ["feral combat"]="Feral", ["restoration"]="Restoration",
    -- Death Knight
    ["blood"]="Blood", ["frost"]="Frost DK", ["unholy"]="Unholy",
    -- Hunter
    ["beast mastery"]="Beast Mastery", ["marksmanship"]="Marksmanship", ["survival"]="Survival",
    -- Mage
    ["arcane"]="Arcane", ["fire"]="Fire",
    -- Paladin
    ["holy"]="Holy Pala", ["protection"]="Protection", ["retribution"]="Retribution",
    -- Priest
    ["discipline"]="Discipline", ["shadow"]="Shadow",
    -- Rogue
    ["assassination"]="Assassination", ["combat"]="Combat", ["subtlety"]="Subtlety",
    -- Shaman
    ["elemental"]="Elemental", ["enhancement"]="Enhancement",
    -- Warlock
    ["affliction"]="Affliction", ["demonology"]="Demonology", ["destruction"]="Destruction",
    -- Warrior
    ["arms"]="Arms", ["fury"]="Fury",
}

-- Try to extract and store the bot's spec from a login message
-- Format: "Race [G] specname (talents) classname (level lvl), ..."
local function TryParseSpec(msg, sender)
    -- Match: anything [letter] specname (digit
    local rawSpec = msg:match("%[%a%]%s+(.-)%s+%(")
    if not rawSpec then return end
    local lspec = rawSpec:lower()
    local mappedSpec = SPEC_NAME_MAP[lspec]
    if not mappedSpec then return end
    -- Update the row's spec in the tracker DB
    if LichborneTrackerDB and LichborneTrackerDB.rows then
        for _, row in ipairs(LichborneTrackerDB.rows) do
            if row.name == sender then
                row.spec = mappedSpec
                break
            end
        end
    end
    -- Update the spec icon on the visible row frame if present
    if PBM and PBM.State and PBM.State.rowFrames then
        for _, rf in ipairs(PBM.State.rowFrames) do
            if rf.dbIndex then
                local rd = LichborneTrackerDB.rows[rf.dbIndex]
                if rd and rd.name == sender and rf.specIcon then
                    local icon = PBM.SPEC_ICONS and PBM.SPEC_ICONS[mappedSpec]
                    if icon then
                        rf.specIcon:SetTexture(icon)
                        rf.specIcon:SetAlpha(1.0)
                    end
                    break
                end
            end
        end
    end
end

-- ── Bot Strategy Filter ─────────────────────────────────────
-- "Strategies:" whispers (co/nc replies) → tracker output only.
-- Everything else flows through to regular chat unchanged.

ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER", function(_, _, msg, sender)
    if not msg:match("^Strategies:") then return end
    if LichborneOutput and not (PBMConfig and PBMConfig.hideStrategyOutput) then
        local prefix = "[" .. sender .. "]:"
        if LichborneTrackerDB and LichborneTrackerDB.rows and PBM.CLASS_COLORS then
            for _, row in ipairs(LichborneTrackerDB.rows) do
                if row.name == sender then
                    local c = PBM.CLASS_COLORS[row.cls]
                    if c then
                        prefix = string.format("|cff%02x%02x%02x[%s]:|r",
                            c.r * 255, c.g * 255, c.b * 255, sender)
                    end
                    break
                end
            end
        end
        local senderCls
        if LichborneTrackerDB and LichborneTrackerDB.rows then
            for _, row in ipairs(LichborneTrackerDB.rows) do
                if row.name == sender then senderCls = row.cls; break end
            end
        end
        LichborneOutput(prefix .. " " .. ColorizeStrategies(msg, senderCls))
    end
    return true  -- suppress from regular chat
end)

-- Filter bot stats/who/ss responses from regular chat
local WHO_CMDS = { ["co ?"]=true, ["nc ?"]=true, ["stats"]=true, ["who"]=true, ["ss ?"]=true }
local function IsTrackedBot(name)
    if not name or not LichborneTrackerDB or not LichborneTrackerDB.rows then return false end
    local l = name:lower()
    for _, row in ipairs(LichborneTrackerDB.rows) do
        if row.name and row.name:lower() == l then return true end
    end
    return false
end

ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER", function(_, _, msg, sender)
    if not (PBMConfig and PBMConfig.hideWhoCommands) then return end
    if not IsTrackedBot(sender) then return end
    if msg:find("Bag") or msg:find("lvl%)") or msg:match("^Ignored spell list") then
        return true
    end
end)

ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER_INFORM", function(_, _, msg, recipient)
    if not (PBMConfig and PBMConfig.hideWhoCommands) then return end
    if WHO_CMDS[msg] and IsTrackedBot(recipient) then return true end
end)

-- ── Talent template filter ───────────────────────────────────
-- Hides the talents query exchange triggered by the Templates menu.
-- Patterns are class-agnostic (only spec names/numbers differ per class).
ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER", function(_, _, msg, sender)
    if not (PBMConfig and PBMConfig.hideTalentsOutput) then return end
    if not IsTrackedBot(sender) then return end
    if msg:find("talent spec is:")            -- "My current talent spec is: arms (55/8/8) warrior"
       or msg:find("Talents usage:")          -- "Talents usage: talents switch <1/2>, ..."
       or msg:find("specs found")             -- "Total 6 specs found"
       or msg:match("^%d+%..-%(%d+%-%d+%-%d+%)") then  -- "1. arms pve (55-8-8)"
        return true
    end
end)

ChatFrame_AddMessageEventFilter("CHAT_MSG_WHISPER_INFORM", function(_, _, msg, recipient)
    if not (PBMConfig and PBMConfig.hideTalentsOutput) then return end
    -- Outgoing "talents", "talents spec list", "talents switch 1", "talents spec arms", "talents apply ..."
    if IsTrackedBot(recipient) and msg:match("^talents") then return true end
end)

-- ── Strategy Query ───────────────────────────────────────────

-- A newer query for the same bot supersedes every stage of this read.
function PBM.QueryBotStrategies(botName, menuFrame, extended)
    PBM.State.lastQueriedMenu[botName] = menuFrame
    local query = {}
    PBM.State.strategyPending[botName] = query
    local function current()
        return PBM.State.strategyPending[botName] == query
    end
    local function visible()
        return menuFrame and menuFrame:IsShown() and menuFrame.botName == botName
    end
    local function failed()
        if not current() then return end
        PBM.State.strategyPending[botName] = nil
        DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Bridge data unavailable for " .. botName)
    end
    local function spells(names)
        if not current() then return end
        PBM.State.strategyPending[botName] = nil
        PBM.State.ignoredSpells = PBM.State.ignoredSpells or {}
        PBM.State.ignoredSpells[botName] = names
        PBM.State.ignoredSpellChar, PBM.State.ignoredSpellScroll = botName, 0
        if PBM.RefreshIgnoredSpellTable then PBM.RefreshIgnoredSpellTable() end
    end
    local function detail(name, ...)
        if not current() then return end
        if not name then return failed() end
        if visible() and menuFrame.applyBridgeDetail then menuFrame.applyBridgeDetail(name, ...) end
        if not PBM.BridgeRequestIgnoredSpells(name, spells, failed) then failed() end
    end
    local function stats(name, level, gold, silver, copper, bagUsed, bagTotal, durability)
        if not current() then return end
        if not name then return failed() end
        if visible() and menuFrame.applyBridgeStats then
            menuFrame.applyBridgeStats(name, gold, silver, copper, bagUsed, bagTotal, durability)
        end
        if not PBM.BridgeRequestDetail(name, detail, failed) then failed() end
    end
    local function state(name, coSet, ncSet, reason)
        if not current() then return end
        if reason then return failed() end
        if visible() then
            menuFrame._specUserSet = nil
            PBM.UpdateStrategyToggles(menuFrame, "co", coSet)
            PBM.UpdateStrategyToggles(menuFrame, "nc", ncSet)
        end
        if PBM.ApplyBotNotes then PBM.ApplyBotNotes(name, coSet, ncSet) end
        if not extended then
            PBM.State.strategyPending[botName] = nil
        elseif not PBM.BridgeRequestStats(name, stats, failed) then
            failed()
        end
    end
    if not PBM.BridgeGetBotState(botName, state) then failed() end
end

-- ── Slash Commands ───────────────────────────────────────────

SLASH_PBM1 = "/pmb"
SLASH_PBM2 = "/playerbotmanager"
SlashCmdList["PBM"] = function(msg)
    local cmd = (msg or ""):lower():match("^%s*(%S*)")
    if cmd == "hide" then
        for _, f in pairs(PBM.State.allFrames) do f:Hide() end
    elseif cmd == "show" then
        for _, f in pairs(PBM.State.allFrames) do f:Show() end
    else
        -- Toggle all modules
        local anyShown = false
        for _, f in pairs(PBM.State.allFrames) do
            if f:IsShown() then anyShown = true; break end
        end
        for _, f in pairs(PBM.State.allFrames) do
            if anyShown then f:Hide() else f:Show() end
        end
    end
end

-- ── Module Frame Factory ─────────────────────────────────────
--
-- Creates a movable, closeable frame with a dark header bar.
--   name   : display name (used in title and frame global name)
--   key    : PBMConfig.frames key for position persistence
--   width  : total frame width in pixels
--   height : total frame height in pixels (including header)
--
-- Returns: frame (outer), content (inner area below header)

local HEADER_H  = 22
local HEADER_BG = "Interface\\BUTTONS\\WHITE8X8"
local FRAME_BG  = "Interface\\ChatFrame\\ChatFrameBackground"
local FRAME_EDGE= "Interface\\Tooltips\\UI-Tooltip-Border"

function PBM.CreateModuleFrame(name, key, width, height)
    local def  = PBM.DEFAULTS and PBM.DEFAULTS.frames and PBM.DEFAULTS.frames[key]
    local defX = (def and def.x) or 100
    local defY = (def and def.y) or -200

    local f = CreateFrame("Frame", "PBM" .. name .. "Frame", UIParent)
    f:SetSize(width, height)
    f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", defX, defY)
    f:SetFrameStrata("MEDIUM")
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:SetBackdrop({
        bgFile   = FRAME_BG,
        edgeFile = FRAME_EDGE,
        tile     = true, tileSize = 16, edgeSize = 12,
        insets   = { left=3, right=3, top=3, bottom=3 },
    })
    f:SetBackdropColor(0, 0, 0, 0.85)
    f:SetBackdropBorderColor(0.3, 0.3, 0.3, 1.0)

    -- Header bar (drag handle)
    local header = CreateFrame("Frame", nil, f)
    header:SetHeight(HEADER_H)
    header:SetPoint("TOPLEFT",  f, "TOPLEFT",   3, -3)
    header:SetPoint("TOPRIGHT", f, "TOPRIGHT",  -3, -3)
    header:EnableMouse(true)
    header:RegisterForDrag("LeftButton")
    header:SetScript("OnDragStart", function() f:StartMoving() end)
    header:SetScript("OnDragStop",  function()
        f:StopMovingOrSizing()
        PBM.SaveFramePos(key, f)
    end)

    local hbg = header:CreateTexture(nil, "BACKGROUND")
    hbg:SetAllPoints()
    hbg:SetTexture(HEADER_BG)
    hbg:SetVertexColor(0.12, 0.12, 0.12, 1.0)

    local titleStr = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    titleStr:SetPoint("LEFT", header, "LEFT", 5, 0)
    titleStr:SetText(name:upper())
    titleStr:SetTextColor(0.9, 0.9, 0.9, 1)

    -- Close button
    local closeBtn = CreateFrame("Button", nil, header)
    closeBtn:SetSize(14, 14)
    closeBtn:SetPoint("RIGHT", header, "RIGHT", -2, 0)
    closeBtn:SetNormalTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Up")
    closeBtn:SetPushedTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Down")
    closeBtn:SetHighlightTexture("Interface\\Buttons\\UI-Panel-MinimizeButton-Highlight")
    closeBtn:SetScript("OnClick", function() f:Hide() end)

    -- Content area (below header, inside border insets)
    local content = CreateFrame("Frame", nil, f)
    content:SetPoint("TOPLEFT",     f, "TOPLEFT",     4, -(HEADER_H + 6))
    content:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 4)

    -- Register for position save/restore and /pmb toggle
    PBM.State.allFrames[key] = f

    return f, content
end

-- ── Shared Widget Helpers ─────────────────────────────────────

-- Standard button using WoW's built-in panel style
function PBM.MakeButton(parent, label, x, y, w, h, onClick)
    local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    btn:SetSize(w or 88, h or 22)
    btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    btn:SetText(label)
    btn:SetScript("OnClick", onClick)
    return btn
end

-- Small dimmed section separator label
function PBM.MakeSectionLabel(parent, text, x, y)
    local lbl = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    lbl:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    lbl:SetText(text)
    lbl:SetTextColor(0.55, 0.55, 0.55, 1)
    return lbl
end
