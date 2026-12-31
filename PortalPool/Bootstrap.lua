-- PortalPool -- Bootstrap.lua
-- Wiring: events, the periodic tick, and slash commands. Loaded last;
-- everything it calls is defined by the modules above it in the .toc.

local _, PP = ...

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("TRADE_SHOW")
frame:RegisterEvent("ZONE_CHANGED")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")

local secondAcc = 0
frame:SetScript("OnUpdate", function(_, elapsed)
  PP.Transport.Tick(elapsed)
  if not PP.DB then
    return -- nothing exists until ADDON_LOADED has run State.Init
  end
  secondAcc = secondAcc + (elapsed or 0)
  if secondAcc >= 1 then
    secondAcc = 0
    PP.Discovery.Tick()
    PP.Booking.Tick()
    if PP.UI then
      PP.UI.Refresh()
    end
  end
end)

frame:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" and arg1 == PP.NAME then
    PP.State.Init()
    PP.Transport.Init()
    PP.UI.Create()
  elseif event == "PLAYER_LOGIN" then
    PP.Discovery.OnZoneChanged()
    PP.Booking.OnZoneChanged()
    PP.Discovery.ArmHello()
  elseif event == "TRADE_SHOW" then
    PP.Booking.OnTradeShow()
  elseif event == "ZONE_CHANGED" or event == "ZONE_CHANGED_NEW_AREA" then
    if PP.DB then
      PP.Discovery.OnZoneChanged()
      PP.Booking.OnZoneChanged()
      PP.UI.Refresh()
    end
  end
end)

SLASH_PORTALPOOL1 = "/portalpool"
SLASH_PORTALPOOL2 = "/pp"
SlashCmdList["PORTALPOOL"] = function(msg)
  local trimmed = string.gsub(tostring(msg or ""), "^%s*(.-)%s*$", "%1")
  local lower = string.lower(trimmed)
  if lower == "" then
    PP.UI.Toggle()
  elseif lower == "drive" then
    PP.UI.Show("DRIVE")
  elseif lower == "ride" then
    PP.UI.Show("RIDE")
  elseif string.sub(lower, 1, 6) == "block " then
    local name = string.sub(trimmed, 7) -- name keeps its case; keys are verbatim (SPEC 7.8)
    PP.State.Block(name)
    PP.Print(name .. " blocked in your list only.")
    PP.UI.Refresh()
  elseif string.sub(lower, 1, 8) == "unblock " then
    local name = string.sub(trimmed, 9)
    PP.State.Unblock(name)
    PP.Print(name .. " unblocked.")
    PP.UI.Refresh()
  else
    PP.Print("/pp -- open PortalPool. /pp drive -- offer rides. /pp block <name> and /pp unblock <name> manage your own list.")
  end
end
