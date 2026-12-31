-- PortalPool -- Net/Version.lua
-- Version news by corroboration only (SPEC 7.7): a client may note that a
-- newer PortalPool exists only when the same newer version has been
-- reported by three or more distinct players within 24 hours. No single
-- report -- from anyone -- is believed. There is no trusted identity in
-- this module (T6): the audited predecessor let one hardcoded founder's
-- version claim rule the whole network (AUDIT 3.2); that design is the
-- thing this rule exists to prevent.
--
-- Reports arrive as the version field of HELLO messages (Discovery.lua).
-- The notice itself is one chat line, at most once per day.

local _, PP = ...

PP.Version = {}

local function ParseVersion(s)
  if type(s) ~= "string" then
    return nil
  end
  local parts = PP.Split(s, ".")
  if #parts ~= 3 then
    return nil
  end
  local nums = {}
  for i = 1, 3 do
    if not string.match(parts[i], "^%d+$") then
      return nil
    end
    nums[i] = tonumber(parts[i])
    if not nums[i] or nums[i] > 999999 then
      return nil
    end
  end
  return nums
end

local function IsNewer(candidate, mine)
  for i = 1, 3 do
    if candidate[i] ~= mine[i] then
      return candidate[i] > mine[i]
    end
  end
  return false
end

-- Record one player's report of running versionStr. sender is the game's
-- verified sender (SPEC 7.8); the report is believed only in aggregate.
function PP.Version.Note(sender, versionStr)
  local candidate = ParseVersion(versionStr)
  if not candidate then
    return
  end
  if not IsNewer(candidate, ParseVersion(PP.VERSION)) then
    return
  end
  local db = PP.DB
  local report = db.versionReports[versionStr]
  if not report then
    report = { senders = {}, firstSeen = PP.Now() }
    db.versionReports[versionStr] = report
  end
  report.senders[sender] = true
  local count = 0
  for _ in pairs(report.senders) do
    count = count + 1
  end
  local today = math.floor(PP.Now() / 86400)
  if count >= 3 and db.versionNoticeDay ~= today then
    db.versionNoticeDay = today
    PP.Print("several players report a newer PortalPool (" .. versionStr
      .. "). Check the download page when you like.")
  end
end
