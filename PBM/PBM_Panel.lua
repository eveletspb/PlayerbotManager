-- The queue owns pacing and cancellation. Only typed MBOT packets leave this adapter.
local sequence = 0
local function notice(message)
    DEFAULT_CHAT_FRAME:AddMessage("|cffffbb55PBM:|r " .. message)
end

local function encode(value)
    return (value:gsub("([%%~%c])", function(c) return string.format("%%%02X", c:byte()) end))
end

local panel = {
    ["stopcasting"] = "STOP_CAST", ["co !"] = "RESET_COMBAT", ["nc !"] = "RESET_NONCOMBAT",
    talents = "TALENTS",
}
local bulk = { ["s *"] = "SELL_GREY", ["s vendor"] = "SELL_VENDOR", ["open items"] = "OPEN_ITEMS" }

local function nextToken()
    sequence = sequence + 1
    return "pctl" .. math.floor(GetTime() * 1000) .. "-" .. sequence
end

local options, pending = {}, {}
function PBM.SetPanelOption(option, enabled, button)
    if not PBM.BridgeHasCapability("PANEL_ACTION_V1") then
        notice("PANEL_ACTION_V1 unavailable")
        return
    end
    if option == "AUTO_RELEASE" then
        options[option] = enabled
    elseif option == "AUTO_STATS" then
        local function poll()
            if options.AUTO_STATS ~= poll then return end
            if GetNumPartyMembers() > 0 or GetNumRaidMembers() > 0 then PBM.BridgeSend("GET", "STATS") end
            PBM.TimerAfter(60, poll)
        end
        options.AUTO_STATS = enabled and poll or nil
        if enabled then poll() end
    else
        local token = nextToken()
        local wire
        if option == "SELF_BOT" then
            wire = "SELF_BOT~" .. token .. (enabled and "~ENABLE" or "~DISABLE")
        elseif option == "GM" then
            wire = "PANEL~" .. token .. (enabled and "~GM_ON~~" or "~GM_OFF~~")
        elseif option == "RTSC" then
            wire = "RTSC_ORDER~" .. token .. (enabled and "~ENABLE" or "~RESET") .. "~ALL~0~0"
        else
            return
        end
        pending[token] = button
        button.pendingToken = token
        PBM.TimerAfter(5, function()
            if pending[token] and button.pendingToken == token then
                if enabled then button:setOff() else button:setOn() end
                notice(option .. " TIMEOUT")
            end
            pending[token] = nil
        end)
        PBM.BridgeSend("RUN", wire)
    end
    if enabled then button:setOn() else button:setOff() end
end

function PBM.SendPanelAction(msg, channel, _, target)
    if type(msg) ~= "string" or msg == "" then return false end
    if channel == "SAY" and msg:sub(1, 1) ~= "." then
        notice(msg)
        return true
    end
    if not PBM.BridgeHasCapability("PANEL_ACTION_V1") then
        notice("PANEL_ACTION_V1 unavailable")
        return false
    end

    local token = nextToken()
    local function run(...)
        local payload = table.concat({...}, "~")
        if #payload > 246 then
            notice("WIRE_LIMIT")
            return false
        end
        return PBM.BridgeSend("RUN", payload)
    end
    local function action(kind, name, arg)
        return run("PANEL", token, kind, encode(name or ""), encode(arg or ""))
    end

    local verb, name = msg:match("^%.playerbots? bot (%a+) (%S+)$")
    if verb == "add" or verb == "remove" then
        local op = verb == "add" and "CONNECT" or "DISCONNECT"
        if name == "*" then return run("BOT_GROUP_LIFECYCLE", token, op) end
        return run("BOT_" .. op .. "_NAME", encode(name), token)
    end
    local class, gender = msg:match("^%.playerbots? bot addclass (%a+)%s*(%a*)$")
    if class then return run("CREATOR_ADDCLASS", token, class:lower(), gender ~= "" and gender or "random") end
    if msg == ".levelsync status" then return action("LEVEL_STATUS") end
    local member = msg:match("^%.levelsync removechar (%S+)$")
    if member then return action("LEVEL_REMOVE", member) end
    member = msg:match("^%.ip get (%S+)$")
    if member then return action("PROGRESSION", member) end
    if msg == ".playerbots bot refresh=raid *" then return action("REFRESH_RAID") end
    if not target then
        if msg == "reset" or msg == "reset botAI" then
            return run("BOT_RESET", token, "GROUP", msg == "reset" and "ACTIONS" or "AI", "")
        end
        if msg == "stay" or msg == "follow" or msg == "flee" or msg == "@tank do attack my target" then
            return run("GROUP_ORDER", channel, "", token, msg)
        end
        if msg == "summon" then return run("SUMMON", "GROUP", "", token) end
    end
    local bot = target and encode(target)
    if bot and bot ~= "" then
        if panel[msg] then return action(panel[msg], target) end
        local spell = msg:match("^cast (%d+)$")
        if spell then return run("SPELLBOOK_CAST", bot, token, spell) end
        local sign, id = msg:match("^ss ([+-])(%d+)$")
        if id then return run("SPELLBOOK_IGNORE", bot, token, id, sign == "+" and "IGNORE" or "ALLOW") end
        if msg == "reset" or msg == "reset botAI" then
            return run("BOT_RESET", token, "TARGET", msg == "reset" and "ACTIONS" or "AI", bot)
        end
        if msg == "maintenance" or msg == "wipe" or msg == "release" then
            if target == UnitName("player") and msg == "maintenance" then
                return run("SELF_ACTION", token, "MAINTENANCE", "")
            end
            return run("BOT_" .. msg:upper(), bot, token)
        end
        if bulk[msg] then return run("ITEM_ACTION", bot, token, bulk[msg], 0, 0) end
        local glyphs = msg:match("^glyph equip (%d+ %d+ %d+ %d+ %d+ %d+)$")
        if glyphs then return run("GLYPH_EQUIP", token, bot, (glyphs:gsub(" ", "~"))) end
        local build = msg:match("^talents apply (.+)$")
        if build then return run("TALENT_APPLY", token, bot, encode(build)) end
        if msg == "spells" or msg == "glyphs" then return PBM.RequestPanelBook(target, msg) end
        if msg == "talents spec list" then
            return PBM.BridgeRequestTalentSpecs(target, function(specs)
                for _, spec in ipairs(specs) do notice(spec.name .. " " .. spec.build) end
            end)
        end
        if msg == "who" then return PBM.BridgeRequestDetail(target, function() end) end
        if msg == "stats" then return PBM.BridgeRequestStats(target, function() end) end
        local mode, changes = msg:match("^(%a+) ([+-].+)$")
        if mode == "co" or mode == "nc" then
            return PBM.BridgeSendStrategy(target, mode == "co" and "C" or "N", changes:gsub(",%?$", ""), nil)
        end
    end
    notice("Unsupported MBOT action: " .. msg)
    return false
end

function PBM.PanelReply(opcode, payload)
    if type(payload) ~= "string" then return false end
    if opcode == "BOT_DEATH" and options.AUTO_RELEASE then
        PBM.SendChatMessage("release", "WHISPER", nil, payload)
        return true
    end
    if opcode == "STATS" and options.AUTO_STATS then
        local name, level, used, total, durability = payload:match("^([^~]+)~(%d+)~%d+~%d+~%d+~(%d+)~(%d+)~(%d+)")
        if name then notice(name .. " (" .. level .. ") Bag " .. used .. "/" .. total .. " Dur " .. durability .. "%") end
        return true
    end
    local token = payload:match("pctl%d+%-%d+")
    if not token then return false end
    local invite = PBM.State.activeInviteFrame
    if invite and invite.batchToken == token and opcode == "ERR" then
        invite.finish("Invite Raid failed: " .. (payload:match("([^~]+)$") or "ERR"))
        return true
    end
    local button = pending[token]
    if button then
        pending[token] = nil
        if button.pendingToken ~= token then return true end
        if opcode == "SELF_BOT_RESULT" then
            if payload:match("~%u+~1~") then button:setOn() else button:setOff() end
        elseif not payload:match("~DISPATCHED$") and not payload:match("~OK$") then
            if button.state then button:setOff() else button:setOn() end
        end
    end
    if opcode == "PANEL_ACK" then
        local op, reason = payload:match("^pctl%d+%-%d+~([^~]+)~(.+)$")
        if not op then return false end
        if reason ~= "OK" and reason ~= "DISPATCHED" then notice(op .. " " .. reason) end
        return true
    end
    if opcode == "ERR" or payload:find("~ERR~", 1, true) then notice(opcode .. " " .. payload) end
    return false
end

SLASH_PBMCAST1 = "/pbmcast"
SlashCmdList.PBMCAST = function(args)
    local bot, spell = args:match("^(%S+) (%d+)$")
    if bot then PBM.SendChatMessage("cast " .. spell, "WHISPER", nil, bot) end
end
