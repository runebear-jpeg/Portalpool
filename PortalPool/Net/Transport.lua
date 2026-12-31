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
local MAX_QUEUE = 100

PP.Transport.Diagnostics = {
  dropped = 0,
  malformed = 0,
  lastDrop = nil,
}

local tokens = BUCKET_CAPACITY
local queue = {} -- { payload, channel, target }
local handlers = {} -- kind -> function(fields, sender, channel)
local REQUIRED_FIELDS = {
  ADV = 7, HELLO = 3, GSP = 8,
  REQ = 6, ACC = 3, DEC = 3, STG = 4, CAN = 3, ARR = 3,
}

local function IsUnsignedInteger(value)
  if type(value) ~= "string" or not string.match(value, "^%d+$") then
    return false
  end
  local number = tonumber(value)
  return number ~= nil and number < math.huge and number == math.floor(number)
end

local function IsValidVersion(value)
  if type(value) ~= "string" or not string.match(value, "^%d+%.%d+%.%d+$") then
    return false
  end
  local parts = PP.Split(value, ".")
  for _, part in ipairs(parts) do
    local number = tonumber(part)
    if not number or number > 999999 then
      return false
    end
  end
  return true
end

local function IsService(value)
  return value == PP.SERVICE.SUMMON or value == PP.SERVICE.PORTAL
end

local function IsState(value)
  return value == PP.STATE.OPEN or value == PP.STATE.BUSY
    or value == PP.STATE.CLOSED
end

-- Destinations travel encoded (SPEC 7.4): "zone:<zone name>" for summons,
-- "portal:<dest id>:<origin zone name>" for portals, and bare place ids
-- for previous-protocol summons. Membership in the places table is not a
-- validity check; decode and route-check exactly as Discovery and Booking
-- do (Places.DecodeDestination + Places.IsValidRoute).
local function IsValidEncodedDestination(service, encoded, protocol)
  local origin, dest = PP.Places.DecodeDestination(service, encoded, protocol)
  return origin ~= nil and PP.Places.IsValidRoute(service, origin, dest)
end

local function ValidFields(fields, kind)
  local required = REQUIRED_FIELDS[kind]
  if not required then
    return true
  end
  if #fields < required or (kind ~= "CAN" and #fields ~= required)
    or (kind == "CAN" and #fields > required + 1) then
    return false
  end
  for index = 3, #fields do
    if fields[index] == "" then
      return false
    end
  end

  if kind == "ADV" then
    return IsService(fields[3])
      and IsValidEncodedDestination(fields[3], fields[4], tonumber(fields[1]))
      and IsUnsignedInteger(fields[5]) and IsState(fields[6])
      and IsUnsignedInteger(fields[7])
  elseif kind == "HELLO" then
    return IsValidVersion(fields[3])
  elseif kind == "GSP" then
    return IsService(fields[4])
      and IsValidEncodedDestination(fields[4], fields[5], tonumber(fields[1]))
      and IsUnsignedInteger(fields[6]) and IsState(fields[7])
      and IsUnsignedInteger(fields[8])
  elseif kind == "REQ" then
    return IsService(fields[4])
      and IsValidEncodedDestination(fields[4], fields[5], tonumber(fields[1]))
      and IsUnsignedInteger(fields[6])
  elseif kind == "STG" then
    return fields[4] == "INVITED" or fields[4] == "CASTING"
      or fields[4] == "READY"
  elseif kind == "CAN" and #fields == 4 then
    return IsUnsignedInteger(fields[4]) and tonumber(fields[4]) <= 3
  end
  return true
end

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
    PP.Transport.Diagnostics.malformed = PP.Transport.Diagnostics.malformed + 1
    return
  end
  -- Identity comes from the game's sender field, never from the payload
  -- (SPEC 7.8).
  sender = PP.PlainString(sender, nil)
  if not sender or sender == "" then
    PP.Transport.Diagnostics.malformed = PP.Transport.Diagnostics.malformed + 1
    return
  end
  local fields = PP.Split(payload, ";")
  if #fields < 2 then
    PP.Transport.Diagnostics.malformed = PP.Transport.Diagnostics.malformed + 1
    return
  end
  -- Protocol version: current and previous are honored (SPEC 12.4).
  -- Anything else is ignored, never errored on.
  if not IsUnsignedInteger(fields[1]) then
    PP.Transport.Diagnostics.malformed = PP.Transport.Diagnostics.malformed + 1
    return
  end
  local protocol = tonumber(fields[1])
  if protocol ~= PP.PROTO and protocol ~= PP.PROTO - 1 then
    return
  end
  local kind = fields[2]
  if not ValidFields(fields, kind) then
    PP.Transport.Diagnostics.malformed = PP.Transport.Diagnostics.malformed + 1
    return
  end
  local fn = kind and handlers[kind]
  if fn then
    fn(fields, sender, channel)
  end
end

-- Queue a message. channel is a SendAddonMessage chat type ("WHISPER",
-- "GUILD", "PARTY", "RAID"); target is required for WHISPER only.
function PP.Transport.Send(payload, channel, target)
  if type(payload) ~= "string" or #payload > MAX_PAYLOAD then
    PP.Transport.Diagnostics.dropped = PP.Transport.Diagnostics.dropped + 1
    PP.Transport.Diagnostics.lastDrop = type(payload) == "string"
      and "payload-too-large" or "invalid-payload"
    return false
  end
  if channel ~= "WHISPER" and channel ~= "GUILD"
    and channel ~= "PARTY" and channel ~= "RAID" then
    PP.Transport.Diagnostics.dropped = PP.Transport.Diagnostics.dropped + 1
    PP.Transport.Diagnostics.lastDrop = "invalid-channel"
    return false
  end
  if channel == "WHISPER" and (type(target) ~= "string" or target == "") then
    PP.Transport.Diagnostics.dropped = PP.Transport.Diagnostics.dropped + 1
    PP.Transport.Diagnostics.lastDrop = "missing-target"
    return false
  end
  if #queue >= MAX_QUEUE then
    PP.Transport.Diagnostics.dropped = PP.Transport.Diagnostics.dropped + 1
    PP.Transport.Diagnostics.lastDrop = "queue-full"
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
