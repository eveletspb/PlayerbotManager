-- ============================================================
--  PBM_Commands.lua  |  Bot command dispatch helpers
--
--  All sends go through the throttled PBM.SendChatMessage wrapper
--  installed by PBM_Throttle.lua.
-- ============================================================
PBM = PBM or {}

-- Send a command to the entire party or raid.
function PBM.SendToGroup(cmd)
    if GetNumRaidMembers() > 0 then
        PBM.SendChatMessage(cmd, "RAID")
    elseif GetNumPartyMembers() > 0 then
        PBM.SendChatMessage(cmd, "PARTY")
    else
        DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Not in a group.")
        return false
    end
    return true
end

function PBM.SendToBot(cmd, name)
    if not name or name == "" then
        DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r No bot name specified.")
        return
    end
    local strategyType, strategyChanges = cmd:match("^(%a+)%s+([+-].+)$")
    if strategyType == "co" or strategyType == "nc" then
        strategyChanges = strategyChanges:gsub(",%?$", "")
        local stateScope = strategyType == "co" and "C" or "N"
        if PBM.BridgeSendStrategy(name, stateScope, strategyChanges, function(ok, reason)
            if not ok and DEFAULT_CHAT_FRAME then
                DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Strategy bridge failed: " .. tostring(reason))
            end

            local menuFrame = PBM.State.lastQueriedMenu[name]
            if menuFrame and menuFrame:IsShown() and PBM.QueryBotStrategies then
                PBM.QueryBotStrategies(name, menuFrame, false)
            end
        end) then
            return
        end
        DEFAULT_CHAT_FRAME:AddMessage("|cffFFAA00PBM:|r Strategy bridge unavailable.")
        return false
    end
    PBM.SendChatMessage(cmd, "WHISPER", nil, name)
end

-- The panel adapter translates administrative commands to MBOT operations.
function PBM.SendAdmin(cmd)
    PBM.SendChatMessage(cmd, "SAY")
end

-- Convert a player name to a WoW unit token ("party1", "raid5", etc.).
-- Returns nil if the name is not found in the current group.
function PBM.NameToUnit(name)
    if not name then return nil end
    if UnitName("player") == name then return "player" end
    if GetNumRaidMembers() > 0 then
        for i = 1, GetNumRaidMembers() do
            if UnitName("raid" .. i) == name then return "raid" .. i end
        end
    elseif GetNumPartyMembers() > 0 then
        for i = 1, GetNumPartyMembers() do
            if UnitName("party" .. i) == name then return "party" .. i end
        end
    end
    return nil
end

function PBM.ResolveInspectUnit(unit, name, guid)
    if not guid then return nil end
    if UnitGUID(unit) == guid then return unit end
    local groupUnit = PBM.NameToUnit(name)
    if groupUnit and UnitGUID(groupUnit) == guid then return groupUnit end
end

-- Send a command prefixed with a role selector.
-- role: "tank" | "healer" | "dps" | "melee" | "ranged" | "groupN"
function PBM.SendToRole(role, cmd)
    PBM.SendToGroup("@" .. role .. " " .. cmd)
end
