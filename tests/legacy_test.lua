local frames, sent, notes, errors={}, {}, {}, {}
function CreateFrame()
    local f={scripts={},events={},shown=true}
    function f:SetScript(key,value) self.scripts[key]=value end
    function f:RegisterEvent(event) self.events[event]=true end
    function f:Show() self.shown=true end
    function f:Hide() self.shown=false end
    frames[#frames+1]=f; return f
end
function GetTime() return 100 end
function UnitName() return 'Owner' end
function GetNumRaidMembers() return 0 end
function GetNumPartyMembers() return 0 end
local wire
function SendAddonMessage(_,payload) wire=payload end
function SendChatMessage(msg,_,_,target) sent[#sent+1]={msg=msg,target=target} end
function ChatFrame_AddMessageEventFilter() end
SlashCmdList={}
DEFAULT_CHAT_FRAME={AddMessage=function(_,msg) errors[#errors+1]=msg end}
dofile('PBM/PBM_Bridge.lua')
dofile('PBM/PBM_Panel.lua')
dofile('PBM/PBM_Throttle.lua')
dofile('PBM/PBM_Commands.lua')
dofile('PBM/PBM_Core.lua')
PBM.ApplyBotNotes=function(name,co,nc) notes[#notes+1]={name=name,co=co,nc=nc} end
PBM.UpdateStrategyToggles=function() end
local core
for _,f in ipairs(frames) do if f.events.CHAT_MSG_WHISPER then core=f end end
local function tick(dt)
    local count=#frames
    for i=1,count do
        local f=frames[i]
        if f.shown and f.scripts.OnUpdate then f.scripts.OnUpdate(f,dt) end
    end
end
-- Offline requests fail closed, including queued writes and generated macros.
PBM.QueryBotStrategies('Bot',nil,true)
PBM.SendToBot('nc +food,?','Bot')
SlashCmdList.PBMCAST('Bot 123')
tick(1)
assert(not wire and not PBM.State.strategyPending.Bot and #sent==0)
PBM.Bridge.state='available'
PBM.Bridge.capabilities={STATE_FRAMING_V1=true,PANEL_ACTION_V1=true,STRATEGY_MUTATION_V1=true}
local function state(token, strategy)
    local function receive(op,fields)
        PBM.HandleBridgeAddonMessage('MBOT',op..'~'..token..'~Bot~'..fields,'Owner')
    end
    receive('STATE_BEGIN','1~0')
    receive('STATE_ITEM','C~1~'..strategy)
    receive('STATE_END','1~0')
end
PBM.QueryBotStrategies('Bot',nil,false)
local old=wire:match('([^~]+)$')
tick(6)
assert(not PBM.State.strategyPending.Bot and #notes==0 and #sent==0)
PBM.QueryBotStrategies('Bot',nil,false)
local current=wire:match('([^~]+)$')
core.scripts.OnEvent(core,'CHAT_MSG_WHISPER','Strategies: stale','Bot')
state(old,'stale')
assert(#notes==0 and PBM.State.strategyPending.Bot)
state(current,'fire')
assert(#notes==1 and notes[1].co.fire and not notes[1].co.stale and not PBM.State.strategyPending.Bot)
SlashCmdList.PBMCAST('Bot 123')
tick(1)
assert(wire:match('^RUN~SPELLBOOK_CAST~Bot~pctl%d+%-%d+~123$') and #sent==0)
PBM.SendToBot('nc +food,?','Bot')
assert(wire:match('^RUN~STRATEGY~BOT~Bot~') and #sent==0)
print('PASS no chat fallback: timeout, retry, stale responses, macros and mutation')
