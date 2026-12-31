-- PortalPool -- Net/Transport.lua
-- The wire: one addon-message prefix, one rate-limited send queue, one
-- inbound dispatcher. Every outbound PortalPool message passes through this
-- module and nothing else sends (SPEC 7.5).
--
-- Protocol messages are semicolon-separated fields; field 1 is the protocol
-- version, field 2 the message kind. Kinds: ADV, HELLO, GSP (Discovery.lua);
-- REQ, ACC, DEC, STG, CAN, ARR (Booking.lua). No field may contain ";"
-- (names, ids, and numbers never do; no free text is carried, SPEC 7.5).

local _, PP = ...

PP.Transport = {}

-- Token bucket (SPEC 7.5; parameters fixed here): burst of 10 messages,
-- refilling 2 per second. A discovery mesh lives or dies on not tripping
-- the client's addon-message throttles (AUDIT 3.9), so bursts queue.
local BUCKET_CAPACITY = 10
local BUCKET_REFILL = 2 -- tokens per second
local MAX_PAYLOAD = 250 -- addon messages cap at 255 bytes; stay under it

local tokens = BUCKET_CAPACITY
local queue = {} -- { payload, channel, target }
local handlers = {} -- kind -> function(fields, sender, channel)

function PP.Transport.Init()
  if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    C_ChatInfo.RegisterAddonMessagePrefix(PP.PREFIX)
  end
  local frame = CreateFrame("Frame")
  frame:RegisterEvent("CHAT_MSG_ADDON")
  frame:SetScript("OnEvent", function(_, _, prefix, payload, channel, sender)
    if prefix == PP.PREFIX then
      PP.Transport.Receive(payload, channel, sender)
    end
  end)
end

-- Register the handler for one message kind.
function PP.Transport.On(kind, fn)
  handlers[kind] = fn
end

-- Inbound entry point (also called by the event frame above).
function PP.Transport.Receive(payload, channel, sender)
  if type(payload) ~= "string" or type(sender) ~= "string" then
    return
  end
  -- Identity comes from the game's sender field, never from the payload
  -- (SPEC 7.8).
  sender = PP.PlainString(sender, nil)
  if not sender or sender == "" then
    return
  end
  local fields = PP.Split(payload, ";")
  -- Protocol version: current and previous are honored (SPEC 12.4). Only
  -- version 1 exists; anything else is ignored, never errored on.
  if tonumber(fields[1]) ~= PP.PROTO then
    return
  end
  local kind = fields[2]
  local fn = kind and handlers[kind]
  if fn then
    fn(fields, sender, channel)
  end
end

-- Queue a message. channel is a SendAddonMessage chat type ("WHISPER",
-- "GUILD", "PARTY", "RAID"); target is required for WHISPER only.
function PP.Transport.Send(payload, channel, target)
  if type(payload) ~= "string" or #payload > MAX_PAYLOAD then
    return false
  end
  queue[#queue + 1] = { payload = payload, channel = channel, target = target }
  return true
end

function PP.Transport.Whisper(payload, targetName)
  return PP.Transport.Send(payload, "WHISPER", targetName)
end

-- Build a payload from fields: Join(PP.PROTO, "ADV", ...).
function PP.Transport.Join(...)
  local parts = {}
  for i = 1, select("#", ...) do
    parts[i] = tostring(select(i, ...))
  end
  return table.concat(parts, ";")
end

-- Drive the queue. Called regularly from Bootstrap's OnUpdate.
function PP.Transport.Tick(elapsed)
  tokens = math.min(BUCKET_CAPACITY, tokens + BUCKET_REFILL * (elapsed or 0))
  while tokens >= 1 and #queue > 0 do
    local msg = table.remove(queue, 1)
    tokens = tokens - 1
    if C_ChatInfo and C_ChatInfo.SendAddonMessage then
      C_ChatInfo.SendAddonMessage(PP.PREFIX, msg.payload, msg.channel, msg.target)
    end
  end
end

-- Test/diagnostic aid: how many messages are waiting.
function PP.Transport.Queued()
  return #queue
end
