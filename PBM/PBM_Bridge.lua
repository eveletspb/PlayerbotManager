-- ============================================================
-- PBM_Bridge.lua | MBOT transport, negotiated at login
-- ============================================================
PBM = PBM or {}
PBM.State = PBM.State or {}

PBM.Bridge = PBM.Bridge or {
    state = "unknown", -- unknown, probing, available, unavailable
    protocolVersion = "1",
    capabilities = {},
    helloReceived = false,
    capabilitiesComplete = false,
    pending = {},
    sequence = 0,
    probeTimeout = 3,
}

local BRIDGE_ENVELOPE = "MBOT\t"
local BRIDGE_PREFIX = "MBOT"
local FIELD_SEPARATOR = "~"

local timers = {}
local timerFrame
function PBM.TimerAfter(delay, callback)
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, callback)
        return
    end
    if not timerFrame then
        timerFrame = CreateFrame("Frame")
        timerFrame:SetScript("OnUpdate", function(self, dt)
            for index = #timers, 1, -1 do
                local timer = timers[index]
                timer.remaining = timer.remaining - dt
                if timer.remaining <= 0 then
                    table.remove(timers, index)
                    timer.callback()
                end
            end
            if #timers == 0 then self:Hide() end
        end)
    end
    timers[#timers + 1] = { remaining = delay, callback = callback }
    timerFrame:Show()
end
local BridgeTimerAfter = PBM.TimerAfter

local function UrlEncode(value)
    value = tostring(value or "")
    value = value:gsub("([%%~%c])", function(char)
        return string.format("%%%02X", string.byte(char))
    end)
    return value
end

local function SplitFields(value)
    local fields = {}
    local start = 1
    while true do
        local separator = string.find(value, FIELD_SEPARATOR, start, true)
        if not separator then
            fields[#fields + 1] = string.sub(value, start)
            break
        end
        fields[#fields + 1] = string.sub(value, start, separator - 1)
        start = separator + 1
    end
    return fields
end

local function UrlDecode(value)
    return (value or ""):gsub("%%(%x%x)", function(hex)
        return string.char(tonumber(hex, 16))
    end)
end

local function NextToken()
    PBM.Bridge.sequence = PBM.Bridge.sequence + 1
    local now = math.floor((GetTime and GetTime() or 0) * 1000)
    return tostring(now) .. "-" .. tostring(PBM.Bridge.sequence)
end

local function SendBridgeWire(wire)
    local payload = string.sub(wire, #BRIDGE_ENVELOPE + 1)
    local channel = "WHISPER"
    if GetNumRaidMembers and GetNumRaidMembers() > 0 then
        channel = "RAID"
    elseif GetNumPartyMembers and GetNumPartyMembers() > 0 then
        channel = "PARTY"
    end

    if channel == "WHISPER" then
        SendAddonMessage(BRIDGE_PREFIX, payload, channel, UnitName("player"))
    else
        SendAddonMessage(BRIDGE_PREFIX, payload, channel)
    end
end

local function IsBridgeMessage(message)
    return type(message) == "string" and string.sub(message, 1, #BRIDGE_ENVELOPE) == BRIDGE_ENVELOPE
end

local function ResolvePending(token, opcode, payload)
    local request = PBM.Bridge.pending[token]
    if not request then return end
    PBM.Bridge.pending[token] = nil
    if request.callback then
        request.callback(opcode, payload)
    end
end

function PBM.BridgeIsAvailable()
    return PBM.Bridge.state == "available"
end

function PBM.BridgeHasCapability(capability)
    return PBM.BridgeIsAvailable() and PBM.Bridge.capabilities[capability] == true
end

function PBM.BridgeSend(opcode, payload, token, callback, onTimeout, timeoutSeconds)
    if not PBM.BridgeIsAvailable() then return false end
    token = token or NextToken()
    if callback then
        local request = { callback = callback, onTimeout = onTimeout }
        PBM.Bridge.pending[token] = request
        BridgeTimerAfter(timeoutSeconds or 5, function()
            if PBM.Bridge.pending[token] == request then
                PBM.Bridge.pending[token] = nil
                if request.onTimeout then request.onTimeout() end
            end
        end)
    end
    local wire = BRIDGE_ENVELOPE .. opcode
    if payload and payload ~= "" then
        wire = wire .. FIELD_SEPARATOR .. payload
    end
    SendBridgeWire(wire)
    return true, token
end

-- One logical invite, even when the names need several 255-byte addon messages.
function PBM.BridgeInviteRaid(names)
    if not PBM.BridgeHasCapability("BOT_CONNECT_BATCH_V1") or #names < 1 or #names > 39 then return false end
    local token = "pctl" .. NextToken()
    local index = 1
    while index <= #names do
        local part = table.concat({"BOT_CONNECT_BATCH", token, index - 1, #names}, "~")
        local first = index
        while index <= #names do
            local nextPart = part .. "~" .. UrlEncode(names[index])
            if #nextPart > 246 then break end -- MBOT + tab + RUN~ take nine bytes.
            part = nextPart
            index = index + 1
        end
        if index == first or not PBM.BridgeSend("RUN", part, token) then return false end
    end
    return token
end

function PBM.BridgeSendRaidAttunements(action, code)
    if not PBM.BridgeHasCapability("RAID_ATTUNEMENTS_V1") then return false end
    if action == "list" then return PBM.BridgeSend("GET", "RAID_ATTUNEMENTS") end
    local fields = { "RAID_ATTUNEMENTS", action:upper() }
    if code then fields[#fields + 1] = code end
    return PBM.BridgeSend("RUN", table.concat(fields, FIELD_SEPARATOR))
end

function PBM.BridgeProbe()
    if PBM.Bridge.state == "probing" or PBM.Bridge.state == "available" then return end

    PBM.Bridge.state = "probing"
    PBM.Bridge.capabilities = {}
    PBM.Bridge.helloReceived = false
    PBM.Bridge.capabilitiesComplete = false
    SendBridgeWire(BRIDGE_ENVELOPE .. "HELLO" .. FIELD_SEPARATOR .. PBM.Bridge.protocolVersion)

    BridgeTimerAfter(PBM.Bridge.probeTimeout, function()
        if PBM.Bridge.state == "probing" then
            PBM.Bridge.state = "unavailable"
        end
    end)
end

function PBM.BridgeSendStrategy(botName, stateScope, changes, callback)
    if not PBM.BridgeHasCapability("STRATEGY_MUTATION_V1") then return false end
    -- Deferred stone ACKs can include a demon summon and the enchant cast.
    local stone = stateScope == "N" and (changes == "+firestone" or changes == "+spellstone")
    local token = NextToken()
    local payload = table.concat({
        "STRATEGY", "BOT", UrlEncode(botName), token, stateScope, UrlEncode(changes),
    }, FIELD_SEPARATOR)

    local function OnResult(opcode, fields)
        if opcode == "STRATEGY_ACK" then
            local reason = UrlDecode(fields[8] or "")
            local ok = (reason == "OK" or (stone and reason == "APPLIED"))
                and fields[5] == "1" and fields[6] == "1" and fields[7] == "0"
            if callback then callback(ok, reason, fields) end
        elseif opcode == "ERR" and callback then
            callback(false, UrlDecode(fields[4] or fields[3] or "BRIDGE_ERROR"), fields)
        end
    end

    return PBM.BridgeSend("RUN", payload, token, OnResult, function()
        if callback then callback(false, "TIMEOUT") end
    end, stone and 17 or nil)
end

function PBM.BridgeGetBotState(botName, callback)
    if not PBM.BridgeHasCapability("STATE_FRAMING_V1") then return false end

    local token = NextToken()
    local payload = table.concat({ "STATE", UrlEncode(botName), token }, FIELD_SEPARATOR)
    local combat = {}
    local nonCombat = {}
    local currentBot = botName

    local function OnStateFrame(opcode, fields)
        if opcode == "STATE_ITEM" then
            local stateScope = fields[3]
            local strategy = UrlDecode(fields[5] or "")
            if stateScope == "C" then
                combat[strategy:lower()] = true
            elseif stateScope == "N" then
                nonCombat[strategy:lower()] = true
            end
        elseif opcode == "STATE_END" then
            callback(currentBot, combat, nonCombat, nil)
        elseif opcode == "STATE_ABORT" then
            callback(currentBot, combat, nonCombat, fields[3] or "STATE_ABORT")
        end
    end

    local sent = PBM.BridgeSend("GET", payload, token, OnStateFrame, function()
        callback(currentBot, combat, nonCombat, "TIMEOUT")
    end)
    if not sent then return false end
    PBM.Bridge.pending[token].state = {
        botName = botName,
        combat = combat,
        nonCombat = nonCombat,
    }
    return true
end

function PBM.BridgeSendTalentBuild(botName, build, callback)
    if not PBM.BridgeHasCapability("TALENT_APPLY_V1") then return false end

    local token = NextToken()
    local payload = table.concat({
        "TALENT_APPLY", token, UrlEncode(botName), build,
    }, FIELD_SEPARATOR)

    local function OnResult(opcode, fields)
        if opcode == "TALENT_APPLY_RESULT" then
            callback(fields[3] == "OK", UrlDecode(fields[4] or ""), fields)
        elseif opcode == "ERR" then
            callback(false, UrlDecode(fields[4] or fields[3] or "BRIDGE_ERROR"), fields)
        end
    end

    return PBM.BridgeSend("RUN", payload, token, OnResult, function()
        callback(false, "TIMEOUT")
    end)
end

function PBM.SendTalentBuild(botName, build)
    if PBM.BridgeSendTalentBuild and PBM.BridgeSendTalentBuild(botName, build, function(ok, reason)
        if not ok and DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Talent build failed: " .. tostring(reason))
        end
    end) then
        return true
    end

    DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Talent bridge unavailable")
    return false
end

function PBM.BridgeRequestTalentSpecs(botName, callback, onTimeout)
    if not PBM.BridgeHasCapability("TALENT_SPEC_APPLY_V1") then return false end

    local token = NextToken()
    local specs = {}
    local payload = table.concat({ "TALENT_SPEC_LIST", UrlEncode(botName), token }, FIELD_SEPARATOR)

    local function OnFrame(opcode, fields)
        if opcode == "TALENT_SPEC_ITEM" then
            local index = tonumber(fields[3])
            local name = UrlDecode(fields[4] or "")
            if index and name ~= "" then
                specs[#specs + 1] = {
                    index = index,
                    name = name,
                    build = fields[5] or "",
                }
            end
        elseif opcode == "TALENT_SPEC_END" then
            callback(specs)
        elseif opcode == "ERR" then
            callback(nil)
        end
    end

    return PBM.BridgeSend("GET", payload, token, OnFrame, onTimeout)
end

function PBM.BridgeApplyTalentSpec(botName, slot, specIndex, callback)
    if not PBM.BridgeHasCapability("TALENT_SPEC_APPLY_V1") then return false end

    local token = NextToken()
    local payload = table.concat({ "TALENT_SPEC_APPLY", token, UrlEncode(botName), slot, specIndex }, FIELD_SEPARATOR)
    return PBM.BridgeSend("RUN", payload, token, function(opcode, fields)
        if opcode == "TALENT_SPEC_APPLY_RESULT" then
            callback(fields[3] == "OK", UrlDecode(fields[4] or ""), fields)
        else
            callback(false, UrlDecode(fields[4] or fields[3] or "BRIDGE_ERROR"), fields)
        end
    end, function()
        callback(false, "TIMEOUT")
    end)
end

local talentTemplateRequests = {}

function PBM.ApplyTalentTemplate(botName, specName, wowSpec)
    local key = botName:lower()
    local previous = talentTemplateRequests[key]
    if previous and previous.writing then
        previous.next = { botName = botName, specName = specName, wowSpec = wowSpec }
        return true
    end

    local request = {}
    talentTemplateRequests[key] = request
    local function Finish()
        if talentTemplateRequests[key] ~= request then return end
        talentTemplateRequests[key] = nil
        local nextRequest = request.next
        if nextRequest then
            PBM.ApplyTalentTemplate(nextRequest.botName, nextRequest.specName, nextRequest.wowSpec)
        end
    end

    local function Unavailable()
        if talentTemplateRequests[key] ~= request then return end
        DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Talent template unavailable for " .. botName)
        Finish()
    end

    if not PBM.BridgeHasCapability("TALENT_SPEC_APPLY_V1") then
        Unavailable()
        return false
    end

    local requested = string.lower(specName or "")
    local sent = PBM.BridgeRequestTalentSpecs(botName, function(specs)
        if talentTemplateRequests[key] ~= request then return end
        specs = specs or {}
        local selected
        for _, spec in ipairs(specs) do
            if string.lower(spec.name) == requested then
                selected = spec
                break
            end
        end

        if not selected then
            Unavailable()
            return
        end

        request.writing = true
        local applied = PBM.BridgeApplyTalentSpec(botName, 1, selected.index, function(ok, reason)
            if ok then
                if PBM.OnBridgeTalentSpecApplied then PBM.OnBridgeTalentSpecApplied(botName, wowSpec) end
            elseif DEFAULT_CHAT_FRAME then
                DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Talent spec failed: " .. tostring(reason))
            end
            Finish()
        end)
        if not applied then Unavailable() end
    end, Unavailable)

    if not sent then Unavailable() end
    return sent
end

local function PrepareBridgeInventory(botName)
    if not PBM.inventory or not PBM.inventory.frames or not PBM.inventory.frames["Items"] then
        return
    end

    local items = PBM.inventory.frames["Items"]
    PBM.ResetInventorySlots(items)
    PBM.inventory.setText("Title", PBM.doReplace(PBM.info.inventory, "NAME", botName))
    PBM.inventory.name = botName
end

function PBM.BridgeRequestInventory(botName)
    if not PBM.BridgeHasCapability("INVENTORY_V1") then return false end

    local request = PBM.inventory and PBM.inventory.request
    local token = NextToken()
    local kind = PBM.BridgeHasCapability("PANEL_ACTION_V1") and "BAG_ITEMS" or "INVENTORY"
    local payload = table.concat({ kind, UrlEncode(botName), token }, FIELD_SEPARATOR)

    local function InventoryFailed()
        if request and PBM.inventory.request ~= request then return end
        PBM.InventoryFailed(botName)
    end

    local function OnFrame(opcode, fields)
        if request and PBM.inventory.request ~= request then return end
        if opcode ~= "ERR" and UrlDecode(fields[1]) ~= botName then return end
        if opcode == "INV_BEGIN" then
            PrepareBridgeInventory(UrlDecode(fields[1] or botName))
        elseif opcode == "INV_SLOT" and #fields == 8 then
            local id = fields[3]:match("^item:(%d+):")
            if not id then return end
            local label, link = GetItemInfo(fields[3])
            local color = link and link:match("^|c%x%x%x%x%x%x%x%x") or "|cffffffff"
            local line = color .. "|H" .. fields[3] .. "|h[" .. (label or id) .. "]|h|r"
            if tonumber(fields[6]) > 1 then line = line .. "x" .. fields[6] end
            if fields[8] == "1" then line = line .. " (soulbound)" end
            PBM.addItem(PBM.inventory.frames.Items, line, {fields[4], fields[5], id, fields[6], fields[7]})
        elseif opcode == "INV_ITEM" then
            local line = UrlDecode(fields[3] or "")
            if PBM.inventory and PBM.inventory.frames and PBM.addItem then
                PBM.addItem(PBM.inventory.frames["Items"], line)
            end
        elseif opcode == "INV_END" then
            if PBM.inventory then
                PBM.inventory.loading = false
                PBM.inventory:Show()
            end
            if PBM._waitFor then PBM._waitFor[botName] = nil end
        elseif opcode == "ERR" then
            InventoryFailed()
        end
    end

    return PBM.BridgeSend("GET", payload, token, OnFrame, InventoryFailed)
end

function PBM.BridgeItemAction(name, action, item)
    local ops = {s = "SELL", e = "EQUIP", u = "USE", give = "TRADE", destroy = "DESTROY"}
    if not item.slot or not ops[action] or not PBM.BridgeHasCapability("PANEL_ACTION_V1") then
        DEFAULT_CHAT_FRAME:AddMessage("PBM: missing item identity, refresh inventory")
        return false
    end
    local token = NextToken()
    local request = PBM.inventory.request
    local payload = table.concat({"ITEM_" .. ops[action], name, token, unpack(item.slot)}, "~")
    return PBM.BridgeSend("RUN", payload, token, function(op, fields)
        if request ~= PBM.inventory.request or PBM.inventory.name ~= name then return end
        if op ~= "INVENTORY_ITEM_" .. ops[action] or fields[1] ~= name or fields[3] ~= "OK" then
            DEFAULT_CHAT_FRAME:AddMessage("PBM: " .. (fields[4] or "ITEM_FAILED"))
        end
        PBM.RefreshInventory(0.3)
    end, function() DEFAULT_CHAT_FRAME:AddMessage("PBM: ITEM_TIMEOUT") end)
end

function PBM.BridgeRequestIgnoredSpells(name, callback, failed)
    local token, names = NextToken(), {}
    local function receive(op, fields)
        if op == "ERR" or fields[1] ~= name then return failed() end
        if op == "SB_ITEM" and fields[4] == "1" then
            names[#names + 1] = GetSpellInfo(tonumber(fields[3])) or fields[3]
        elseif op == "SB_END" then
            callback(names)
        end
    end
    return PBM.BridgeSend("GET", "SPELLBOOK~" .. UrlEncode(name) .. "~" .. token, token, receive, failed)
end

function PBM.RequestPanelBook(name, kind)
    local book = PBM.spellbook
    local request = book.request
    local token = NextToken()
    local glyphs = {}
    local function receive(op, fields)
        if fields[1] ~= name then return end
        if kind == "glyphs" then
            if PBM.awaitGlyphs ~= name or PBM.talent.name ~= name then return end
            local slot = tonumber(fields[3])
            if op == "GLYPHS_ITEM" and slot and slot >= 1 and slot <= 6 then
                local frame = PBM.talent.frames.Tab4.frames["Socket" .. slot]
                glyphs[slot] = {id = tonumber(fields[4]), type = frame.type}
            elseif op == "GLYPHS_END" then
                PBM.receivedGlyphs = PBM.receivedGlyphs or {}
                PBM.receivedGlyphs[name] = glyphs
                PBM.awaitGlyphs = nil
                PBM.FillDefaultGlyphs()
            end
            return
        end
        if book.request ~= request or not request then return end
        local overlay = book.frames.Overlay
        if op == "SB_BEGIN" then
            book.spells, book.index, book.name = {}, 0, name
            PBM.spells[name] = {}
            for index = 1, 16 do PBM.setSpell(index, nil, name) end
            overlay.setText("Title", PBM.doReplace(PBM.info.spellbook, "NAME", name))
        elseif op == "SB_ITEM" and tonumber(fields[3]) then
            PBM.spells[name][fields[3]] = fields[4] ~= "1"
            PBM.addSpell("|cff71d5ff|Hspell:" .. fields[3] .. "|h[Spell]|h|r", name)
        elseif op == "SB_END" then
            book.from, book.to, book.now, book.max = 1, 16, 1, math.max(1, math.ceil(book.index / 16))
            overlay.setText("Pages", "1/" .. book.max)
            overlay.buttons["<"].doHide()
            if book.max == 1 then overlay.buttons[">"].doHide() else overlay.buttons[">"].doShow() end
            book.loading, PBM._waitFor[name] = false, nil
            book:Show()
        end
    end
    local opcode = kind == "glyphs" and "GLYPHS" or "SPELLBOOK"
    return PBM.BridgeSend("GET", opcode .. "~" .. name .. "~" .. token, token, receive)
end

local GEAR_SLOT_INDEX = {
    [1] = 1, [2] = 2, [3] = 3, [15] = 4, [5] = 5, [9] = 6,
    [10] = 7, [6] = 8, [7] = 9, [8] = 10, [11] = 11, [12] = 12,
    [13] = 13, [14] = 14, [16] = 15, [17] = 16, [18] = 17,
}

function PBM.BridgeRequestGear(botName, callback, onTimeout)
    if not PBM.BridgeHasCapability("GEAR_INSPECT_V1") or
        not PBM.BridgeHasCapability("GEAR_ITEM_LINK_V1") then return false end

    local token = NextToken()
    local gear = { ilvl = {}, ilvlLink = {}, score = 0, realGs = 0 }
    local hasSummary = false
    local expectedLinks, receivedLinks = {}, {}
    for i = 1, PBM.GEAR_SLOTS do
        gear.ilvl[i] = 0
        gear.ilvlLink[i] = ""
    end

    local function OnFrame(opcode, fields)
        if opcode ~= "ERR" and UrlDecode(fields[1] or "") ~= botName then return end
        if opcode == "GEAR_SUMMARY" then
            gear.score = tonumber(fields[3])
            gear.realGs = tonumber(fields[4])
            hasSummary = gear.score ~= nil and gear.realGs ~= nil and gear.score >= 0 and gear.realGs >= 0
        elseif opcode == "GEAR_ITEM" then
            local slot = GEAR_SLOT_INDEX[(tonumber(fields[3]) or -1) + 1]
            if slot then
                local itemId = tonumber(fields[4]) or 0
                gear.ilvl[slot] = tonumber(fields[5]) or 0
                if itemId > 0 then
                    expectedLinks[slot] = itemId
                    gear.ilvlLink[slot] = "item:" .. tostring(itemId) .. ":0:0:0:0:0:0:0"
                end
            end
        elseif opcode == "GEAR_LINK" then
            local slot = GEAR_SLOT_INDEX[(tonumber(fields[3]) or -1) + 1]
            local link = UrlDecode(fields[4] or "")
            if slot and expectedLinks[slot] == tonumber(link:match("^item:(%d+):")) then
                gear.ilvlLink[slot] = link
                receivedLinks[slot] = true
            end
        elseif opcode == "GEAR_END" then
            if PBM.BridgeHasCapability("GEAR_ITEM_LINK_V1") then
                for slot in pairs(expectedLinks) do
                    if not receivedLinks[slot] then
                        if callback then callback(nil, "MISSING_GEAR_LINK") end
                        return
                    end
                end
            end
            if callback then
                if hasSummary then callback(gear) else callback(nil, "INVALID_GEAR_SUMMARY") end
            end
        elseif opcode == "GEAR_ERROR" or opcode == "ERR" then
            if callback then callback(nil, fields[3] or fields[4] or "BRIDGE_ERROR") end
        end
    end

    local function OnTimeout()
        if onTimeout then onTimeout() end
    end

    return PBM.BridgeSend("GET", table.concat({ "GEAR", UrlEncode(botName), token }, FIELD_SEPARATOR), token, OnFrame, OnTimeout)
end

function PBM.BridgeRequestDetail(botName, callback, onTimeout)
    if not PBM.BridgeHasCapability("DETAIL_V1") then return false end

    local token = NextToken()
    local function OnResult(opcode, fields)
        if opcode == "DETAIL_RESULT" then
            if #fields ~= 10 or UrlDecode(fields[2]) ~= botName then
                callback(nil, nil, nil, nil, nil, nil, nil, nil, "NO_BOT")
                return
            end
            callback(UrlDecode(fields[2] or ""), UrlDecode(fields[3] or ""), UrlDecode(fields[4] or ""), UrlDecode(fields[5] or ""),
                tonumber(fields[6]) or 0, tonumber(fields[7]) or 0, tonumber(fields[8]) or 0,
                tonumber(fields[9]) or 0, tonumber(fields[10]) or 0)
        elseif opcode == "ERR" then
            callback(nil, nil, nil, nil, nil, nil, nil, nil, UrlDecode(fields[4] or fields[3] or "BRIDGE_ERROR"))
        end
    end

    return PBM.BridgeSend("GET", table.concat({ "DETAIL", UrlEncode(botName), token }, FIELD_SEPARATOR), token,
        OnResult, function()
            if onTimeout then onTimeout() end
        end)
end

function PBM.BridgeRequestStats(botName, callback, onTimeout)
    if not PBM.BridgeHasCapability("STATS_V1") then return false end

    local token = NextToken()
    local function OnResult(opcode, fields)
        if opcode == "STATS_RESULT" then
            if #fields ~= 11 or UrlDecode(fields[2]) ~= botName then
                callback(nil, nil, nil, nil, nil, nil, nil, nil, nil, "NO_BOT")
                return
            end
            callback(UrlDecode(fields[2] or ""), tonumber(fields[3]) or 0, tonumber(fields[4]) or 0,
                tonumber(fields[5]) or 0, tonumber(fields[6]) or 0, tonumber(fields[7]) or 0,
                tonumber(fields[8]) or 0, tonumber(fields[9]) or 0, tonumber(fields[10]) or 0,
                tonumber(fields[11]) or 0)
        elseif opcode == "ERR" then
            callback(nil, nil, nil, nil, nil, nil, nil, nil, nil,
                UrlDecode(fields[4] or fields[3] or "BRIDGE_ERROR"))
        end
    end

    return PBM.BridgeSend("GET", table.concat({ "STATS", UrlEncode(botName), token }, FIELD_SEPARATOR), token,
        OnResult, function()
            if onTimeout then onTimeout() end
        end)
end

local function CalculateBridgeGearScore(row, gear)
    if not row or not gear or (tonumber(gear.realGs) or 0) > 0 then return end
    if not PBM.CalculateGearScoreForItemLink then return end

    local total = 0
    local className = row.cls or ""
    for slot = 1, PBM.GEAR_SLOTS do
        local link = gear.ilvlLink and gear.ilvlLink[slot]
        if link and link ~= "" then
            local itemScore = select(1, PBM.CalculateGearScoreForItemLink(link)) or 0
            if className == "Hunter" then
                if slot == 15 then
                    itemScore = itemScore * 0.3164 -- main hand
                elseif slot == 16 then
                    itemScore = itemScore * 0.3164 -- off hand
                elseif slot == 17 then
                    itemScore = itemScore * 5.3224 -- ranged
                end
            end
            total = total + itemScore
        end
    end

    if total > 0 then gear.realGs = math.floor(total) end
end

function PBM.ApplyBridgeGear(botName, gear)
    if not gear or not LichborneTrackerDB or not LichborneTrackerDB.rows then return false end
    local rowIndex = PBM.FindTrackedRowIndexByName and PBM.FindTrackedRowIndexByName(botName)
    if not rowIndex then return false end

    local row = LichborneTrackerDB.rows[rowIndex]
    CalculateBridgeGearScore(row, gear)
    row.ilvl = gear.ilvl or row.ilvl or {}
    row.ilvlLink = gear.ilvlLink or row.ilvlLink or {}
    row.gs = gear.score
    row.realGs = gear.realGs

    if row.name and LichborneTrackerDB.raidRosters then
        for _, roster in pairs(LichborneTrackerDB.raidRosters) do
            for _, slot in ipairs(roster) do
                if slot.name and slot.name:lower() == row.name:lower() then
                    slot.gs = row.gs
                    slot.realGs = row.realGs
                end
            end
        end
    end

    if not PBM.State.LichborneGroupScanActive and PBM.RefreshRows then PBM.RefreshRows() end
    return true
end

function PBM.HandleBridgeMessage(message, sender)
    if not IsBridgeMessage(message) then return false end
    if sender ~= UnitName("player") then return true end

    local body = string.sub(message, #BRIDGE_ENVELOPE + 1)
    local opcode, payload = body:match("^([^~]+)~?(.*)$")
    if not opcode or #opcode > 24 then return true end

    if PBM.PanelReply and PBM.PanelReply(opcode, payload) then return true end

    if opcode == "HELLO_ACK" then
        local fields = SplitFields(payload)
        if fields[1] ~= PBM.Bridge.protocolVersion then return true end
        PBM.Bridge.helloReceived = true
        if PBM.Bridge.capabilitiesComplete then
            PBM.Bridge.state = "available"
        end
        return true
    end

    if opcode == "CAPS" then
        for capability in string.gmatch(payload, "[^,]+") do
            PBM.Bridge.capabilities[capability] = true
        end
        return true
    end

    if opcode == "CAPS_END" then
        PBM.Bridge.capabilitiesComplete = true
        if PBM.Bridge.state == "probing" and PBM.Bridge.helloReceived then
            PBM.Bridge.state = "available"
        end
        return true
    end

    if opcode == "RAID_ATTUNEMENTS" and PBM.HandleRaidAttunementFrame then
        local fields = SplitFields(payload)
        for i, value in ipairs(fields) do fields[i] = UrlDecode(value) end
        PBM.HandleRaidAttunementFrame("bridge", table.concat(fields, " "))
        return true
    end

    if opcode:match("^INVENTORY_ITEM_") then
        local fields = SplitFields(payload)
        ResolvePending(fields[2], opcode, fields)
        return true
    end

    if opcode:match("^SB_") or opcode:match("^GLYPHS_") then
        local fields = SplitFields(payload)
        local request = PBM.Bridge.pending[fields[2]]
        if request then
            if opcode:match("_END$") then PBM.Bridge.pending[fields[2]] = nil end
            request.callback(opcode, fields)
        end
        return true
    end

    if opcode == "STRATEGY_ACK" then
        local fields = SplitFields(payload)
        ResolvePending(fields[3], opcode, fields)
        return true
    end

    if opcode == "TALENT_APPLY_RESULT" then
        local fields = SplitFields(payload)
        ResolvePending(fields[1], opcode, fields)
        return true
    end

    if opcode == "TALENT_SPEC_BEGIN" or opcode == "TALENT_SPEC_ITEM" or opcode == "TALENT_SPEC_END" then
        local fields = SplitFields(payload)
        local token = fields[2]
        local request = PBM.Bridge.pending[token]
        if request then
            if opcode == "TALENT_SPEC_END" then PBM.Bridge.pending[token] = nil end
            request.callback(opcode, fields)
        end
        return true
    end

    if opcode == "TALENT_SPEC_APPLY_RESULT" then
        local fields = SplitFields(payload)
        ResolvePending(fields[1], opcode, fields)
        return true
    end

    if opcode == "INV_BEGIN" or opcode == "INV_SLOT" or opcode == "INV_ITEM" or opcode == "INV_END" then
        local fields = SplitFields(payload)
        local token = fields[2]
        local request = PBM.Bridge.pending[token]
        if request then
            if opcode == "INV_END" then PBM.Bridge.pending[token] = nil end
            request.callback(opcode, fields)
        end
        return true
    end

    if opcode == "GEAR_BEGIN" or opcode == "GEAR_SUMMARY" or opcode == "GEAR_ITEM" or
        opcode == "GEAR_LINK" or opcode == "GEAR_ERROR" or opcode == "GEAR_END" then
        local fields = SplitFields(payload)
        local token = fields[2]
        local request = PBM.Bridge.pending[token]
        if request then
            if opcode == "GEAR_END" or opcode == "GEAR_ERROR" then
                PBM.Bridge.pending[token] = nil
            end
            request.callback(opcode, fields)
        end
        return true
    end

    if opcode == "DETAIL_RESULT" or opcode == "STATS_RESULT" then
        local fields = SplitFields(payload)
        ResolvePending(fields[1], opcode, fields)
        return true
    end

    if opcode == "STATE_BEGIN" or opcode == "STATE_ITEM" or opcode == "STATE_END" or opcode == "STATE_ABORT" then
        local fields = SplitFields(payload)
        local token = fields[1]
        local request = PBM.Bridge.pending[token]
        if request and request.state then
            if opcode == "STATE_BEGIN" then
                request.state.botName = UrlDecode(fields[2] or request.state.botName)
            elseif opcode == "STATE_ITEM" then
                request.callback(opcode, fields)
                return true
            elseif opcode == "STATE_END" or opcode == "STATE_ABORT" then
                PBM.Bridge.pending[token] = nil
                request.callback(opcode, fields)
            end
        end
        return true
    end

    if opcode == "ERR" then
        local fields = SplitFields(payload)
        ResolvePending(fields[3], opcode, fields)
        return true
    end

    return true
end

function PBM.HandleBridgeAddonMessage(prefix, message, sender)
    if prefix ~= BRIDGE_PREFIX then return false end
    if string.sub(message or "", 1, #BRIDGE_ENVELOPE) == BRIDGE_ENVELOPE then
        return PBM.HandleBridgeMessage(message, sender)
    end
    return PBM.HandleBridgeMessage(BRIDGE_ENVELOPE .. (message or ""), sender)
end

local bridgeFrame = CreateFrame("Frame")
bridgeFrame:RegisterEvent("PLAYER_LOGIN")
bridgeFrame:SetScript("OnEvent", function(_, event, arg1)
    if event == "PLAYER_LOGIN" then
        BridgeTimerAfter(1, PBM.BridgeProbe)
    end
end)
