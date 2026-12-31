-- PortalPool -- Core/Core.lua
-- Constants, small utilities, and the secret-value guards (SPEC 9.3).
-- This module knows nothing about the network or the UI.
-- Load order: first file in the .toc; everything else builds on it.

local ADDON_NAME, PP = ...

PP.NAME    = ADDON_NAME
PP.VERSION = "0.1.0"      -- addon version (SPEC 12.1: MAJOR.MINOR.PATCH)
PP.PROTO   = 1            -- protocol version (SPEC 7.4, 12.4)
PP.PREFIX  = "PORTALPOOL" -- addon-message prefix (SPEC 7.2)

-- Service types (SPEC 1.1, 2.1). Food/water delivery is out of scope (SPEC 2.2).
PP.SERVICE = { SUMMON = "SUMMON", PORTAL = "PORTAL" }

-- Availability states (SPEC 5.1). Wire values are single tokens.
PP.STATE = { OPEN = "OPEN", BUSY = "BUSY", CLOSED = "CLOSED" }

-- R1 ranking values (SPEC 6.2): Open = 0, Busy = 1. Closed is never listed.
PP.STATE_RANK = { OPEN = 0, BUSY = 1 }

-- Timeouts and lifetimes, in seconds. Sources noted per line.
PP.OFFER_TTL       = 30 * 60     -- advertisement dies 30 min after last refresh (SPEC 5.1)
PP.ADVERT_INTERVAL = 5 * 60      -- re-advertise cadence while Open/Busy (choice: NOTES.md)
PP.ANSWER_TIMEOUT  = 60          -- unanswered booking request = let-down (SPEC 5.3)
PP.RIDE_EXPIRY     = 20 * 60     -- accepted ride, no arrival in 20 min, expires (SPEC 5.4)
PP.LETDOWN_WINDOW  = 24 * 3600   -- R5 let-down marks last 24 h (SPEC 6.2)
PP.TRIPLOG_KEEP    = 90 * 86400  -- trip log kept 90 days (SPEC 8.1)
PP.HELLO_DELAY     = 5           -- seconds after login before the discovery hello

-- ---------------------------------------------------------------------------
-- Output
-- ---------------------------------------------------------------------------

function PP.Print(msg)
  print("|cff66ccffPortalPool:|r " .. tostring(msg))
end

-- ---------------------------------------------------------------------------
-- Secret-value guards (SPEC 9.3)
-- On this client many API values arrive "secret": legal to display, illegal
-- to compare or compute with. Every value PortalPool reads from a unit,
-- money, or trade API passes through a guard before any comparison or
-- arithmetic. (Pattern noted as worth reusing in AUDIT 3.9.)
-- ---------------------------------------------------------------------------

function PP.IsSecret(v)
  if issecretvalue then
    return issecretvalue(v) and true or false
  end
  return false
end

-- v if it is a plain (non-secret) number, else fallback.
function PP.PlainNumber(v, fallback)
  if type(v) == "number" and not PP.IsSecret(v) then
    return v
  end
  return fallback
end

-- v if it is a plain (non-secret) string, else fallback.
function PP.PlainString(v, fallback)
  if type(v) == "string" and not PP.IsSecret(v) then
    return v
  end
  return fallback
end

-- ---------------------------------------------------------------------------
-- Small utilities
-- ---------------------------------------------------------------------------

function PP.Now()
  return time()
end

-- Deterministic string hash (djb2, arithmetic only, so it is identical on
-- every client; Lua doubles hold these integers exactly). Used ONLY by the
-- R6 ranking tie-break (SPEC 6.2) and by ride-id generation.
function PP.HashString(s)
  local h = 5381
  for i = 1, #s do
    h = (h * 33 + string.byte(s, i)) % 4294967296
  end
  return h
end

-- Split on a plain-text separator. Returns an array (possibly empty).
function PP.Split(str, sep)
  local out = {}
  if type(str) ~= "string" then
    return out
  end
  local pos = 1
  while true do
    local i = string.find(str, sep, pos, true)
    if not i then
      out[#out + 1] = string.sub(str, pos)
      return out
    end
    out[#out + 1] = string.sub(str, pos, i - 1)
    pos = i + #sep
  end
end

-- Format a copper amount for display, e.g. 15025 -> "1g 50s 25c", 0 -> "0c".
function PP.FormatMoney(copper)
  copper = math.floor(PP.PlainNumber(copper, 0))
  if copper < 0 then
    copper = 0
  end
  local g = math.floor(copper / 10000)
  local s = math.floor((copper % 10000) / 100)
  local c = copper % 100
  local parts = {}
  if g > 0 then
    parts[#parts + 1] = g .. "g"
  end
  if g > 0 or s > 0 then
    parts[#parts + 1] = s .. "s"
  end
  parts[#parts + 1] = c .. "c"
  return table.concat(parts, " ")
end

-- The local player's character name, exactly as the game reports it
-- (SPEC 7.8: identity comes from the game, never from a message payload).
function PP.MyName()
  return PP.PlainString(UnitName("player"), "")
end

-- A name as a stable table key. Names are used verbatim, as reported by the
-- game (SPEC 7.8); no case folding, no realm rewriting (see NOTES.md).
function PP.NameKey(name)
  return PP.PlainString(name, "") or ""
end
