-- PortalPool -- UI/Main.lua
-- One window, two panels: Ride (find and book) and Drive (offer and manage).
-- Plain and working beats pretty (v0.1). The UI reads state through Core and
-- Net only, and orders offers exclusively through Net/Rank.lua (SPEC 6.1,
-- 9.1). No ranking, pricing, or filtering logic lives here beyond the
-- rider's own view choices (SPEC 6.5) and their own blocklist (SPEC 8.1).

local _, PP = ...

PP.UI = {}
local UI = PP.UI

UI.state = {
  tab = "RIDE",
  rideService = "SUMMON",
  rideDest = "stormwind",
  driveService = nil, -- set from class in Create
  driveDest = nil,
  selectedOfferKey = nil,
}

local frame, ridePanel, drivePanel
local rideDestButtons, driveDestButtons = {}, {}
local rideRows, driveRows = {}, {}
local shownOffers, shownIncoming = {}, {}
local rideStatus, driveStatus, driveNote, offerSummary
local requestBtn, cancelBtn, arrivalBtn, blockBtn
local ratingRow
local fareGold, fareSilver, fareCopper

local function OfferKey(offer)
  return offer.provider .. "|" .. offer.service .. "|" .. offer.dest
end

local function MakeLabel(parent, text, x, y, template)
  local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontNormal")
  fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
  fs:SetText(text)
  return fs
end

local function MakeButton(parent, text, w, x, y, onClick)
  local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  btn:SetSize(w, 22)
  btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
  btn:SetText(text)
  if onClick then
    btn:SetScript("OnClick", onClick)
  end
  return btn
end

local function MakeDestGrid(parent, x0, y0, onPick)
  local buttons = {}
  for i, place in ipairs(PP.Places) do
    local col = (i - 1) % 2
    local row = math.floor((i - 1) / 2)
    local btn = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    btn:SetSize(118, 18)
    btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x0 + col * 124, y0 - row * 20)
    btn.placeId = place.id
    btn:SetScript("OnClick", function(self)
      onPick(self.placeId)
    end)
    buttons[place.id] = btn
  end
  return buttons
end

local function PaintDestGrid(buttons, selectedId)
  for id, btn in pairs(buttons) do
    local place = PP.PlacesById[id]
    btn:SetText((id == selectedId and "> " or "") .. place.name)
  end
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function BuildRidePanel()
  ridePanel = CreateFrame("Frame", nil, frame)
  ridePanel:SetAllPoints(frame)

  MakeLabel(ridePanel, "Destination", 16, -64)
  rideDestButtons = MakeDestGrid(ridePanel, 16, -82, function(id)
    UI.state.rideDest = id
    UI.state.selectedOfferKey = nil
    UI.Refresh()
  end)

  MakeLabel(ridePanel, "Service", 280, -64)
  MakeButton(ridePanel, "Summon", 90, 280, -82, function()
    UI.state.rideService = "SUMMON"
    UI.state.selectedOfferKey = nil
    UI.Refresh()
  end)
  MakeButton(ridePanel, "Portal", 90, 376, -82, function()
    UI.state.rideService = "PORTAL"
    UI.state.selectedOfferKey = nil
    UI.Refresh()
  end)
  MakeLabel(ridePanel, "Offers, best first", 280, -112, "GameFontNormalSmall")

  for i = 1, 8 do
    local btn = CreateFrame("Button", nil, ridePanel)
    btn:SetSize(272, 18)
    btn:SetPoint("TOPLEFT", ridePanel, "TOPLEFT", 272, -128 - (i - 1) * 20)
    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", btn, "LEFT", 2, 0)
    fs:SetJustifyH("LEFT")
    btn.text = fs
    btn.rowIndex = i
    btn:SetScript("OnClick", function(self)
      local offer = shownOffers[self.rowIndex]
      if offer then
        UI.state.selectedOfferKey = OfferKey(offer)
        UI.Refresh()
      end
    end)
    rideRows[i] = btn
  end

  rideStatus = MakeLabel(ridePanel, "", 16, -292, "GameFontHighlight")
  rideStatus:SetWidth(528)

  requestBtn = MakeButton(ridePanel, "Request ride", 110, 16, -318, function()
    for _, offer in ipairs(shownOffers) do
      if OfferKey(offer) == UI.state.selectedOfferKey then
        PP.Booking.Request(offer)
        return
      end
    end
  end)
  cancelBtn = MakeButton(ridePanel, "Cancel ride", 110, 132, -318, function()
    PP.Booking.CancelMine(1)
  end)
  arrivalBtn = MakeButton(ridePanel, "Confirm arrival", 130, 248, -318, function()
    PP.Booking.ConfirmArrival()
  end)
  blockBtn = MakeButton(ridePanel, "Block", 70, 384, -318, function()
    for _, offer in ipairs(shownOffers) do
      if OfferKey(offer) == UI.state.selectedOfferKey then
        PP.State.Block(offer.provider)
        UI.state.selectedOfferKey = nil
        PP.Print(offer.provider .. " blocked in your list only. /pp unblock " .. offer.provider .. " undoes it.")
        UI.Refresh()
        return
      end
    end
  end)

  ratingRow = CreateFrame("Frame", nil, ridePanel)
  ratingRow:SetSize(528, 22)
  ratingRow:SetPoint("TOPLEFT", ridePanel, "TOPLEFT", 16, -352)
  local label = ratingRow:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("LEFT", ratingRow, "LEFT", 0, 0)
  label:SetText("Rate your last ride:")
  for star = 1, 5 do
    local btn = CreateFrame("Button", nil, ratingRow, "UIPanelButtonTemplate")
    btn:SetSize(30, 22)
    btn:SetPoint("LEFT", ratingRow, "LEFT", 140 + (star - 1) * 36, 0)
    btn:SetText(tostring(star))
    btn.starValue = star
    btn:SetScript("OnClick", function(self)
      PP.Booking.RateLast(self.starValue)
    end)
  end
end

local function BuildDrivePanel()
  drivePanel = CreateFrame("Frame", nil, frame)
  drivePanel:SetAllPoints(frame)

  driveNote = MakeLabel(drivePanel, "", 16, -64, "GameFontHighlightSmall")
  driveNote:SetWidth(528)

  MakeLabel(drivePanel, "Service", 16, -86)
  MakeButton(drivePanel, "Summon", 90, 16, -104, function()
    UI.state.driveService = "SUMMON"
    UI.Refresh()
  end)
  MakeButton(drivePanel, "Portal", 90, 112, -104, function()
    UI.state.driveService = "PORTAL"
    UI.Refresh()
  end)

  MakeLabel(drivePanel, "Destination", 16, -136)
  driveDestButtons = MakeDestGrid(drivePanel, 16, -154, function(id)
    UI.state.driveDest = id
    UI.Refresh()
  end)

  MakeLabel(drivePanel, "Fare (gold / silver / copper)", 280, -136)
  local function MakeFareBox(x)
    local box = CreateFrame("EditBox", nil, drivePanel, "InputBoxTemplate")
    box:SetSize(52, 20)
    box:SetPoint("TOPLEFT", drivePanel, "TOPLEFT", x, -156)
    box:SetNumeric(true)
    box:SetAutoFocus(false)
    box:SetText("0")
    return box
  end
  fareGold = MakeFareBox(280)
  fareSilver = MakeFareBox(340)
  fareCopper = MakeFareBox(400)
  MakeButton(drivePanel, "Save offer", 110, 280, -184, function()
    UI.SaveOfferFromPanel()
  end)
  offerSummary = MakeLabel(drivePanel, "", 280, -216, "GameFontHighlightSmall")
  offerSummary:SetWidth(264)

  MakeLabel(drivePanel, "Availability", 280, -252)
  MakeButton(drivePanel, "Open", 76, 280, -270, function()
    UI.SetAvailability("OPEN")
  end)
  MakeButton(drivePanel, "Busy", 76, 362, -270, function()
    UI.SetAvailability("BUSY")
  end)
  MakeButton(drivePanel, "Closed", 76, 444, -270, function()
    UI.SetAvailability("CLOSED")
  end)

  MakeLabel(drivePanel, "Requests and active rides", 16, -306)
  for i = 1, 3 do
    local row = CreateFrame("Frame", nil, drivePanel)
    row:SetSize(528, 42)
    row:SetPoint("TOPLEFT", drivePanel, "TOPLEFT", 16, -324 - (i - 1) * 46)
    local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    fs:SetJustifyH("LEFT")
    row.text = fs
    row.rowIndex = i
    local function RowButton(text, x, action)
      local btn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
      btn:SetSize(72, 18)
      btn:SetPoint("TOPLEFT", row, "TOPLEFT", x, -20)
      btn:SetText(text)
      btn:SetScript("OnClick", function()
        local ride = shownIncoming[row.rowIndex]
        if ride then
          action(ride)
        end
      end)
      return btn
    end
    row.accept = RowButton("Accept", 0, function(ride) PP.Booking.Accept(ride.id) end)
    row.decline = RowButton("Decline", 76, function(ride) PP.Booking.Decline(ride.id) end)
    row.invite = RowButton("Invite", 152, function(ride) PP.Booking.InviteRider(ride.id) end)
    row.casting = RowButton("Casting", 228, function(ride) PP.Booking.SendStage(ride.id, "CASTING") end)
    row.ready = RowButton("Ready", 304, function(ride) PP.Booking.SendStage(ride.id, "READY") end)
    row.cancel = RowButton("Cancel", 380, function(ride) PP.Booking.CancelIncoming(ride.id, 3) end)
    driveRows[i] = row
  end

  driveStatus = MakeLabel(drivePanel, "", 16, -428, "GameFontHighlightSmall")
end

function UI.Create()
  if frame then
    return
  end
  frame = CreateFrame("Frame", "PortalPoolFrame", UIParent, "BackdropTemplate")
  frame:SetSize(560, 460)
  frame:SetPoint("CENTER")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", function(self)
    self:StartMoving()
  end)
  frame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
  end)
  frame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
  })
  frame:SetBackdropColor(0, 0, 0, 0.9)
  if UISpecialFrames and tinsert then
    tinsert(UISpecialFrames, "PortalPoolFrame")
  end

  local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOP", frame, "TOP", 0, -10)
  title:SetText("PortalPool")

  local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)

  MakeButton(frame, "Ride", 90, 16, -34, function()
    UI.Show("RIDE")
  end)
  MakeButton(frame, "Drive", 90, 112, -34, function()
    UI.Show("DRIVE")
  end)

  BuildRidePanel()
  BuildDrivePanel()

  -- Defaults from class and saved offer.
  local _, class = UnitClass("player")
  if class == "WARLOCK" then
    UI.state.driveService = "SUMMON"
  elseif class == "MAGE" then
    UI.state.driveService = "PORTAL"
  end
  local mine = PP.DB.myOffer
  UI.state.driveDest = mine.dest or "stormwind"
  if mine.service then
    UI.state.driveService = mine.service
  end
  fareGold:SetText(tostring(math.floor((mine.fare or 0) / 10000)))
  fareSilver:SetText(tostring(math.floor(((mine.fare or 0) % 10000) / 100)))
  fareCopper:SetText(tostring((mine.fare or 0) % 100))

  frame:Hide()
  UI.Show(UI.state.tab)
  UI.Refresh()
end

-- ---------------------------------------------------------------------------
-- Panel actions
-- ---------------------------------------------------------------------------

function UI.SaveOfferFromPanel()
  if not UI.state.driveService or not UI.state.driveDest then
    PP.Print("pick a service and a destination first.")
    return
  end
  -- Denominations are summed as typed; the total is the fare. Nothing is
  -- clamped to a minimum and nothing is rewritten afterwards (T3).
  local g = tonumber(fareGold:GetText()) or 0
  local s = tonumber(fareSilver:GetText()) or 0
  local c = tonumber(fareCopper:GetText()) or 0
  local fare = math.floor(g) * 10000 + math.floor(s) * 100 + math.floor(c)
  if fare < 0 then
    fare = 0
  end
  PP.State.SetOffer(UI.state.driveService, UI.state.driveDest, fare)
  PP.Print("offer saved: " .. string.lower(UI.state.driveService) .. " to "
    .. PP.PlacesById[UI.state.driveDest].name .. " for " .. PP.FormatMoney(fare) .. ".")
  if PP.DB.myOffer.state == "OPEN" or PP.DB.myOffer.state == "BUSY" then
    PP.Discovery.Advertise()
  end
  UI.Refresh()
end

function UI.SetAvailability(state)
  local mine = PP.DB.myOffer
  if state ~= "CLOSED" and (not mine.service or not mine.dest) then
    PP.Print("save an offer first, then set availability.")
    return
  end
  if state == "CLOSED" then
    PP.Discovery.Withdraw()
  end
  PP.State.SetOfferState(state)
  if state == "OPEN" or state == "BUSY" then
    PP.Discovery.Advertise()
  end
  UI.Refresh()
end

function UI.Show(tab)
  UI.state.tab = tab or UI.state.tab
  if not frame then
    return
  end
  frame:Show()
  if UI.state.tab == "DRIVE" then
    ridePanel:Hide()
    drivePanel:Show()
  else
    drivePanel:Hide()
    ridePanel:Show()
  end
  UI.Refresh()
end

function UI.Toggle()
  if not frame then
    return
  end
  if frame:IsShown() then
    frame:Hide()
  else
    UI.Show(UI.state.tab)
  end
end

-- ---------------------------------------------------------------------------
-- Refresh: repaint both panels from current state. Safe to call any time
-- after Create; network modules call it whenever data changes.
-- ---------------------------------------------------------------------------

function UI.Refresh()
  if not frame then
    return
  end
  PaintDestGrid(rideDestButtons, UI.state.rideDest)
  PaintDestGrid(driveDestButtons, UI.state.driveDest)

  -- Ride panel: offers, ordered by Rank.lua and nothing else.
  local ctx = {
    riderName = PP.MyName(),
    ratingFor = function(name)
      return PP.State.MyRatingFor(name)
    end,
    isLetDown = function(name)
      return PP.State.IsLetDown(name)
    end,
  }
  shownOffers = PP.Rank.SortOffers(
    PP.Discovery.ListFor(UI.state.rideService, UI.state.rideDest), ctx)
  for i, row in ipairs(rideRows) do
    local offer = shownOffers[i]
    if offer then
      row:Show()
      local line = offer.provider .. " -- " .. PP.FormatMoney(offer.fare)
        .. " -- " .. (offer.state == "OPEN" and "Open" or "Busy")
        .. " -- " .. (offer.confidence == 0 and "first-hand" or "second-hand")
      local avg = PP.State.MyRatingFor(offer.provider)
      if avg then
        line = line .. " -- my rating " .. string.format("%.1f", avg)
      end
      if OfferKey(offer) == UI.state.selectedOfferKey then
        line = "> " .. line
      end
      row.text:SetText(line)
    else
      row:Hide()
    end
  end

  local ride = PP.Booking.MyRide()
  local hasSelection = UI.state.selectedOfferKey ~= nil
  if hasSelection then
    requestBtn:Show()
  else
    requestBtn:Hide()
  end
  if ride then
    cancelBtn:Show()
    local place = PP.PlacesById[ride.dest]
    local text = "Ride with " .. ride.provider .. " to "
      .. (place and place.name or ride.dest) .. " for "
      .. PP.FormatMoney(ride.fare) .. " -- "
      .. (ride.phase == "OUTBOUND" and "waiting for an answer"
        or ("accepted" .. (ride.stage and (", " .. string.lower(ride.stage)) or "")))
    if ride.phase == "ACTIVE" and place and PP.AtPlace(place) then
      text = text .. " -- you are there: confirm arrival."
    end
    rideStatus:SetText(text)
    if ride.phase == "ACTIVE" then
      arrivalBtn:Show()
    else
      arrivalBtn:Hide()
    end
  else
    cancelBtn:Hide()
    arrivalBtn:Hide()
    if #shownOffers == 0 then
      rideStatus:SetText("No offers known yet. PortalPool learns from guildmates, group members, and past riders -- no lists, no seeds.")
    else
      rideStatus:SetText("Pick an offer, then Request ride. The fare shown is the fare owed.")
    end
  end
  if hasSelection and not ride then
    blockBtn:Show()
  else
    blockBtn:Hide()
  end

  local last = PP.Booking.lastTrip
  if last and not last.rating then
    ratingRow:Show()
  else
    ratingRow:Hide()
  end

  -- Drive panel.
  local _, class = UnitClass("player")
  if class == "WARLOCK" then
    driveNote:SetText("Warlocks offer summons. Set a fare (0 is allowed), save, then go Open.")
  elseif class == "MAGE" then
    driveNote:SetText("Mages offer portals. Set a fare (0 is allowed), save, then go Open.")
  else
    driveNote:SetText("This character cannot offer rides (Warlocks summon, Mages portal), but can ride.")
  end
  local mine = PP.DB.myOffer
  if mine.service and mine.dest then
    offerSummary:SetText("Saved offer: " .. string.lower(mine.service) .. " to "
      .. PP.PlacesById[mine.dest].name .. " for " .. PP.FormatMoney(mine.fare)
      .. " -- currently " .. string.lower(mine.state) .. ".")
  else
    offerSummary:SetText("No offer saved yet.")
  end

  shownIncoming = {}
  for _, inc in pairs(PP.Booking.incoming) do
    shownIncoming[#shownIncoming + 1] = inc
  end
  table.sort(shownIncoming, function(a, b)
    return (a.receivedAt or 0) < (b.receivedAt or 0)
  end)
  for i, row in ipairs(driveRows) do
    local inc = shownIncoming[i]
    if inc then
      row:Show()
      local place = PP.PlacesById[inc.dest]
      row.text:SetText(inc.rider .. " -- " .. string.lower(inc.service) .. " to "
        .. (place and place.name or inc.dest) .. " -- " .. PP.FormatMoney(inc.fare)
        .. " -- " .. (inc.phase == "INBOUND" and "waiting for your answer" or "accepted"))
      if inc.phase == "INBOUND" then
        row.accept:Show()
        row.decline:Show()
        row.invite:Hide()
        row.casting:Hide()
        row.ready:Hide()
      else
        row.accept:Hide()
        row.decline:Hide()
        row.invite:Show()
        row.casting:Show()
        row.ready:Show()
      end
      row.cancel:Show()
    else
      row:Hide()
    end
  end
  if #shownIncoming == 0 then
    driveStatus:SetText("No requests right now.")
  else
    driveStatus:SetText("")
  end
end
