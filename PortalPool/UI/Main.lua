-- PortalPool -- UI/Main.lua
-- Native two-panel UI for the Ride and Drive workflows.
-- All offer ordering and booking state remain in Core and Net.
-- The UI orders offers exclusively through Net/Rank.lua (SPEC 6.1, 9.1):
-- no ranking, pricing, or filtering logic lives here beyond the rider's own
-- view choices (SPEC 6.5) and their own blocklist (SPEC 8.1).

local _, PP = ...

PP.UI = {}
local UI = PP.UI
local unpack = table.unpack or unpack

UI.state = {
  tab = "RIDE",
  rideService = "SUMMON",
  rideDest = "stormwind",
  rideSearch = "",
  driveService = nil,
  driveDest = nil,
  selectedOfferKey = nil,
  ridePage = 1,
  queuePage = 1,
}

local frame, ridePanel, drivePanel
local rideDestButtons, driveDestButtons = {}, {}
local rideDestinationScroll, rideDestinationContent, rideSearchBox
local rideRows = {}
local incomingRows = {}
local shownOffers = {}
local shownIncoming = {}
local rideStatus, rideActionStatus
local requestBtn, cancelBtn, arrivalBtn, blockBtn
local ratingRow
local fareGold, fareSilver, fareCopper
local offerSummary, driveStatus, driveNote
local rideTabBtn, driveTabBtn
local sidebarRole, sidebarStatus
local currentSummonBtn

local COLORS = {
  bg = { 0.055, 0.065, 0.075, 0.98 },
  sidebar = { 0.045, 0.052, 0.062, 1 },
  panel = { 0.075, 0.088, 0.102, 1 },
  panel2 = { 0.095, 0.112, 0.128, 1 },
  line = { 0.16, 0.19, 0.22, 1 },
  accent = { 0.36, 0.78, 0.92, 1 },
  accentDark = { 0.16, 0.50, 0.64, 1 },
  text = { 0.94, 0.96, 0.98, 1 },
  muted = { 0.60, 0.64, 0.68, 1 },
  faint = { 0.38, 0.42, 0.46, 1 },
}

local function OfferKey(offer)
  return offer.provider .. "|" .. offer.service .. "|" .. offer.origin .. "|" .. offer.dest
end

local function SetBackdropColor(target, color)
  if target.SetBackdropColor then
    target:SetBackdropColor(unpack(color))
  end
end

local function FilterDestinations(places, query)
  query = string.lower(string.gsub(query or "", "^%s*(.-)%s*$", "%1"))
  if query == "" then
    return places
  end
  local out = {}
  for _, place in ipairs(places) do
    if string.find(string.lower(place.name), query, 1, true)
      or string.find(string.lower(place.id), query, 1, true) then
      out[#out + 1] = place
    end
  end
  return out
end

local function PortalDestinationsForSearch(query)
  local destinations = FilterDestinations(PP.PortalPlaces, query)
  query = string.lower(string.gsub(query or "", "^%s*(.-)%s*$", "%1"))
  if query == "" then
    return destinations
  end
  local seen = {}
  for _, place in ipairs(destinations) do
    seen[place.id] = true
  end
  for _, offer in ipairs(PP.Discovery.AllOffers()) do
    local origin = PP.Places.Resolve("SUMMON", offer.origin)
    if offer.service == PP.SERVICE.PORTAL and origin
      and string.find(string.lower(origin.name), query, 1, true) then
      local destination = PP.Places.Resolve("PORTAL", offer.dest)
      if destination and not seen[destination.id] then
        seen[destination.id] = true
        destinations[#destinations + 1] = destination
      end
    end
  end
  table.sort(destinations, function(a, b) return a.name < b.name end)
  return destinations
end

local function PortalOfferMatchesSearch(offer, query)
  query = string.lower(string.gsub(query or "", "^%s*(.-)%s*$", "%1"))
  if query == "" then
    return true
  end
  local origin = PP.Places.Resolve("SUMMON", offer.origin)
  local destination = PP.Places.Resolve("PORTAL", offer.dest)
  return (origin and string.find(string.lower(origin.name), query, 1, true) ~= nil)
    or (destination and (
      string.find(string.lower(destination.name), query, 1, true) ~= nil
      or string.find(string.lower(destination.id), query, 1, true) ~= nil))
end

local function MakeBackdrop(parent, inset, color)
  if parent.SetBackdrop then
    parent:SetBackdrop({
      bgFile = "Interface\\Buttons\\WHITE8X8",
      edgeFile = "Interface\\Buttons\\WHITE8X8",
      tile = false,
      tileSize = 1,
      edgeSize = 1,
      insets = { left = inset, right = inset, top = inset, bottom = inset },
    })
  end
  SetBackdropColor(parent, color or COLORS.panel)
  if parent.SetBackdropBorderColor then
    parent:SetBackdropBorderColor(unpack(COLORS.line))
  end
end

local function MakeText(parent, text, size, x, y, width, justify)
  local font = "GameFontNormal"
  if size == "small" then font = "GameFontNormalSmall" end
  if size == "large" then font = "GameFontNormalLarge" end
  local fs = parent:CreateFontString(nil, "OVERLAY", font)
  fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
  if width then fs:SetWidth(width) end
  fs:SetJustifyH(justify or "LEFT")
  fs:SetText(text)
  return fs
end

local function StyleButton(btn, accent)
  local key = accent and "accent" or "plain"
  if btn._ppStyle == key then return end
  btn._ppStyle = key
  MakeBackdrop(btn, 0, accent and COLORS.accentDark or COLORS.panel2)
  if btn.SetBackdropBorderColor then
    btn:SetBackdropBorderColor(unpack(accent and COLORS.accent or COLORS.line))
  end
  btn:SetHighlightTexture("Interface\\Buttons\\WHITE8X8")
  local highlight = btn:GetHighlightTexture()
  if highlight then
    highlight:SetVertexColor(unpack(accent and COLORS.accent or COLORS.muted))
    highlight:SetAlpha(0.16)
  end
end

local function MakeButton(parent, text, w, h, x, y, onClick, accent)
  local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
  btn:SetSize(w, h)
  btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
  StyleButton(btn, accent)
  local label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("CENTER", 0, 0)
  label:SetText(text)
  btn.label = label
  if onClick then btn:SetScript("OnClick", onClick) end
  return btn
end

local function SetButtonSelected(btn, selected)
  StyleButton(btn, selected)
  if btn.label then
    btn.label:SetTextColor(unpack(selected and COLORS.text or COLORS.muted))
  end
end

local function MakeSegment(parent, labels, x, y, w, h, onPick)
  local buttons = {}
  local gap = 6
  local bw = (w - gap * (#labels - 1)) / #labels
  for i, item in ipairs(labels) do
    local btn = MakeButton(parent, item.label, bw, h, x + (i - 1) * (bw + gap), y, function()
      onPick(item.id)
    end)
    buttons[item.id] = btn
  end
  return buttons
end

local function PaintSegment(buttons, selectedId)
  for id, btn in pairs(buttons) do
    SetButtonSelected(btn, id == selectedId)
  end
end

local function UpdateDestinationGrid(buttons, parent, x, y, places, onPick, compact)
  local visible = {}
  local cardW, cardH, pitchX = 106, 42, 112
  if compact then cardW, pitchX = 98, 104 end
  if parent == rideDestinationContent then
    local height = math.max(300, math.ceil(#places / 3) * 48)
    if parent.destinationHeight ~= height then
      parent.destinationHeight = height
      parent:SetHeight(height)
      if rideDestinationScroll.UpdateScrollChildRect then
        rideDestinationScroll:UpdateScrollChildRect()
      end
    end
  end
  for i, place in ipairs(places) do
    local col = (i - 1) % 3
    local row = math.floor((i - 1) / 3)
    local btn = buttons[place.id]
    if not btn then
      btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
      btn:SetSize(cardW, cardH)
      MakeBackdrop(btn, 0, COLORS.panel2)
      btn.name = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
      btn.name:SetPoint("TOPLEFT", btn, "TOPLEFT", 8, -7)
      btn.name:SetWidth(cardW - 16)
      btn.name:SetJustifyH("LEFT")
      btn.faction = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
      btn.faction:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 8, 6)
      btn.faction:SetTextColor(unpack(COLORS.faint))
      btn:SetScript("OnClick", function(self)
        onPick(self.placeId)
      end)
      buttons[place.id] = btn
    end
    btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x + col * pitchX, y - row * 48)
    btn.placeId = place.id
    btn.name:SetText(place.name)
    btn.faction:SetText(place.faction or "")
    btn:Show()
    visible[place.id] = true
  end
  for id, btn in pairs(buttons) do
    if not visible[id] then
      btn:Hide()
    end
  end
end

local function MakeDestinationGrid(parent, x, y, places, onPick, compact)
  local buttons = {}
  UpdateDestinationGrid(buttons, parent, x, y, places, onPick, compact)
  return buttons
end

local function PaintDestinationGrid(buttons, selectedId)
  for id, btn in pairs(buttons) do
    local selected = id == selectedId
    local key = selected and "sel" or "unsel"
    if btn._ppPaint ~= key then
      btn._ppPaint = key
      MakeBackdrop(btn, 0, selected and COLORS.accentDark or COLORS.panel2)
      if btn.SetBackdropBorderColor then
        btn:SetBackdropBorderColor(unpack(selected and COLORS.accent or COLORS.line))
      end
    end
  end
end

local function MakeFareBox(parent, x, y, w)
  local box = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
  box:SetSize(w, 36)
  box:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
  MakeBackdrop(box, 8, COLORS.panel)
  box:SetFontObject("GameFontNormalLarge")
  box:SetTextInsets(8, 8, 0, 0)
  box:SetNumeric(true)
  box:SetAutoFocus(false)
  box:SetText("0")
  box:SetJustifyH("CENTER")
  box:SetCursorPosition(0)
  return box
end

-- ---------------------------------------------------------------------------
-- Construction
-- ---------------------------------------------------------------------------

local function BuildRidePanel()
  ridePanel = CreateFrame("Frame", nil, frame)
  ridePanel:SetAllPoints(frame)

  MakeText(ridePanel, "SEARCH ZONES, CAPITALS OR MAGE LOCATION", "small", 190, -72, 350)
  rideSearchBox = CreateFrame("EditBox", nil, ridePanel, "BackdropTemplate")
  rideSearchBox:SetSize(350, 30)
  rideSearchBox:SetPoint("TOPLEFT", ridePanel, "TOPLEFT", 180, -91)
  MakeBackdrop(rideSearchBox, 8, COLORS.panel)
  rideSearchBox:SetFontObject("GameFontNormal")
  rideSearchBox:SetTextInsets(8, 8, 0, 0)
  rideSearchBox:SetAutoFocus(false)
  rideSearchBox:SetText(UI.state.rideSearch)
  rideSearchBox:SetScript("OnTextChanged", function(self)
    UI.state.rideSearch = self:GetText() or ""
    UI.state.ridePage = 1
    UI.Refresh()
  end)
  rideDestinationScroll = CreateFrame("ScrollFrame", nil, ridePanel)
  rideDestinationScroll:SetSize(350, 260)
  rideDestinationScroll:SetPoint("TOPLEFT", ridePanel, "TOPLEFT", 180, -130)
  rideDestinationScroll:EnableMouseWheel(true)
  rideDestinationScroll:SetScript("OnMouseWheel", function(self, delta)
    local range = math.max(0, rideDestinationContent:GetHeight() - 260)
    local offset = self:GetVerticalScroll() - delta * 24
    if offset < 0 then offset = 0 end
    if offset > range then offset = range end
    self:SetVerticalScroll(offset)
  end)
  rideDestinationContent = CreateFrame("Frame", nil, rideDestinationScroll)
  rideDestinationContent:SetSize(330, 300)
  rideDestinationScroll:SetScrollChild(rideDestinationContent)
  rideDestButtons = MakeDestinationGrid(rideDestinationContent, 0, 0, {}, function(id)
    UI.state.rideDest = id
    UI.state.selectedOfferKey = nil
    UI.state.ridePage = 1
    UI.Refresh()
  end)

  MakeText(ridePanel, "SERVICE", "small", 536, -72, 130)
  local rideServices = {
    { id = "SUMMON", label = "Summon" },
    { id = "PORTAL", label = "Portal" },
  }
  local rideServiceButtons = MakeSegment(ridePanel, rideServices, 536, -96, 156, 38, function(id)
    UI.state.rideService = id
    if id == "PORTAL" and not PP.Places.IsValidDestination("PORTAL", UI.state.rideDest) then
      UI.state.rideDest = PP.PortalPlaces[1].id
    elseif id == "SUMMON" and not PP.Places.IsValidDestination("SUMMON", UI.state.rideDest) then
      UI.state.rideDest = PP.Places.CurrentSummonDestination()
    end
    UI.state.selectedOfferKey = nil
    UI.state.ridePage = 1
    UI.Refresh()
  end)
  ridePanel.rideServiceButtons = rideServiceButtons

  MakeText(ridePanel, "AVAILABLE PROVIDERS", "small", 536, -154, 156)
  local offerHead = CreateFrame("Frame", nil, ridePanel, "BackdropTemplate")
  offerHead:SetSize(156, 22)
  offerHead:SetPoint("TOPLEFT", ridePanel, "TOPLEFT", 536, -176)
  MakeBackdrop(offerHead, 0, COLORS.panel)
  offerHead.count = MakeText(offerHead, "0 offers", "small", 8, -5, 96)
  offerHead.count:SetTextColor(unpack(COLORS.muted))
  ridePanel.prevBtn = MakeButton(offerHead, "<", 20, 18, 106, -2, function()
    if UI.state.ridePage > 1 then
      UI.state.ridePage = UI.state.ridePage - 1
      UI.Refresh()
    end
  end)
  ridePanel.nextBtn = MakeButton(offerHead, ">", 20, 18, 130, -2, function()
    UI.state.ridePage = UI.state.ridePage + 1
    UI.Refresh()
  end)

  for i = 1, 4 do
    local row = CreateFrame("Button", nil, ridePanel, "BackdropTemplate")
    row:SetSize(156, 46)
    row:SetPoint("TOPLEFT", ridePanel, "TOPLEFT", 536, -202 - (i - 1) * 52)
    MakeBackdrop(row, 0, COLORS.panel2)
    row.provider = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.provider:SetPoint("TOPLEFT", row, "TOPLEFT", 8, -7)
    row.provider:SetWidth(140)
    row.provider:SetJustifyH("LEFT")
    row.detail = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.detail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 8, 7)
    row.detail:SetWidth(140)
    row.detail:SetJustifyH("LEFT")
    row.detail:SetTextColor(unpack(COLORS.muted))
    row.rowIndex = i
    row:SetScript("OnClick", function(self)
      local offer = shownOffers[self.rowIndex]
      if offer then
        UI.state.selectedOfferKey = OfferKey(offer)
        UI.Refresh()
      end
    end)
    rideRows[i] = row
  end
  ridePanel.offerHead = offerHead

  local bottom = CreateFrame("Frame", nil, ridePanel, "BackdropTemplate")
  bottom:SetSize(502, 108)
  bottom:SetPoint("BOTTOMLEFT", ridePanel, "BOTTOMLEFT", 190, 18)
  MakeBackdrop(bottom, 0, COLORS.panel)

  rideStatus = MakeText(bottom, "", "small", 14, -12, 474)
  rideStatus:SetTextColor(unpack(COLORS.text))
  rideActionStatus = MakeText(bottom, "", "small", 14, -32, 474)
  rideActionStatus:SetTextColor(unpack(COLORS.muted))

  requestBtn = MakeButton(bottom, "Request ride", 118, 32, 14, 62, function()
    for _, offer in ipairs(shownOffers) do
      if OfferKey(offer) == UI.state.selectedOfferKey then
        PP.Booking.Request(offer)
        return
      end
    end
  end, true)
  cancelBtn = MakeButton(bottom, "Cancel", 92, 32, 138, 62, function()
    PP.Booking.CancelMine(1)
  end)
  arrivalBtn = MakeButton(bottom, "Confirm arrival", 126, 32, 236, 62, function()
    PP.Booking.ConfirmArrival()
  end, true)
  blockBtn = MakeButton(bottom, "Block", 78, 32, 368, 62, function()
    for _, offer in ipairs(shownOffers) do
      if OfferKey(offer) == UI.state.selectedOfferKey then
        PP.State.Block(offer.provider)
        UI.state.selectedOfferKey = nil
        PP.Print(offer.provider .. " blocked in your list only.")
        UI.Refresh()
        return
      end
    end
  end)

  ratingRow = CreateFrame("Frame", nil, bottom)
  ratingRow:SetSize(474, 28)
  ratingRow:SetPoint("BOTTOMLEFT", bottom, "BOTTOMLEFT", 14, 1)
  local ratingLabel = MakeText(ratingRow, "Rate ride", "small", 0, -8, 80)
  ratingLabel:SetTextColor(unpack(COLORS.muted))
  for star = 1, 5 do
    MakeButton(ratingRow, tostring(star), 30, 24, 82 + (star - 1) * 34, 2, function()
      PP.Booking.RateLast(star)
    end)
  end
end

local function BuildDrivePanel()
  drivePanel = CreateFrame("Frame", nil, frame)
  drivePanel:SetAllPoints(frame)

  local left = CreateFrame("Frame", nil, drivePanel, "BackdropTemplate")
  left:SetSize(332, 332)
  left:SetPoint("TOPLEFT", drivePanel, "TOPLEFT", 190, -72)
  MakeBackdrop(left, 0, COLORS.panel)

  driveNote = MakeText(left, "", "small", 16, -12, 300)
  driveNote:SetTextColor(unpack(COLORS.muted))

  MakeText(left, "SERVICE", "small", 16, -50, 130)
  local driveServiceButtons = MakeSegment(left, {
    { id = "SUMMON", label = "Summon" },
    { id = "PORTAL", label = "Portal" },
  }, 16, -72, 300, 38, function(id)
    UI.state.driveService = id
    if id == "SUMMON" then
      UI.state.driveDest = PP.Places.CurrentSummonDestination()
    elseif not PP.Places.IsValidDestination("PORTAL", UI.state.driveDest) then
      UI.state.driveDest = PP.PortalPlaces[1].id
    end
    UI.Refresh()
  end)
  drivePanel.driveServiceButtons = driveServiceButtons

  MakeText(left, "DESTINATION", "small", 16, -126, 300)
  driveDestButtons = MakeDestinationGrid(left, 16, -150, PP.PortalPlaces, function(id)
    UI.state.driveDest = id
    UI.Refresh()
  end, true)
  currentSummonBtn = MakeButton(left, "Summon at current zone", 300, 42, 16, -150, function()
    UI.state.driveDest = PP.Places.CurrentSummonDestination()
    UI.Refresh()
  end, true)
  drivePanel.destinationParent = left

  MakeText(left, "FARE", "small", 16, -260, 300)
  fareGold = MakeFareBox(left, 16, -278, 92)
  fareSilver = MakeFareBox(left, 116, -278, 92)
  fareCopper = MakeFareBox(left, 216, -278, 92)

  local unitGold = MakeText(left, "GOLD", "small", 16, -316, 92)
  unitGold:SetJustifyH("CENTER")
  unitGold:SetTextColor(unpack(COLORS.faint))
  local unitSilver = MakeText(left, "SILVER", "small", 116, -316, 92)
  unitSilver:SetJustifyH("CENTER")
  unitSilver:SetTextColor(unpack(COLORS.faint))
  local unitCopper = MakeText(left, "COPPER", "small", 216, -316, 92)
  unitCopper:SetJustifyH("CENTER")
  unitCopper:SetTextColor(unpack(COLORS.faint))

  local right = CreateFrame("Frame", nil, drivePanel, "BackdropTemplate")
  right:SetSize(168, 332)
  right:SetPoint("TOPLEFT", drivePanel, "TOPLEFT", 536, -72)
  MakeBackdrop(right, 0, COLORS.panel)

  MakeText(right, "OFFER", "small", 14, -12, 140)
  local saveBtn = MakeButton(right, "Save offer", 140, 34, 14, -34, function()
    UI.SaveOfferFromPanel()
  end, true)
  drivePanel.saveBtn = saveBtn

  offerSummary = MakeText(right, "", "small", 14, -82, 140)
  offerSummary:SetTextColor(unpack(COLORS.muted))

  MakeText(right, "AVAILABILITY", "small", 14, -172, 140)
  local availability = {}
  availability.OPEN = MakeButton(right, "Open", 140, 34, 14, -194, function()
    UI.SetAvailability("OPEN")
  end, true)
  availability.BUSY = MakeButton(right, "Busy", 140, 34, 14, -234, function()
    UI.SetAvailability("BUSY")
  end)
  availability.CLOSED = MakeButton(right, "Closed", 140, 34, 14, -274, function()
    UI.SetAvailability("CLOSED")
  end)
  drivePanel.availability = availability

  driveStatus = MakeText(right, "No requests right now.", "small", 14, -318, 140)
  driveStatus:SetTextColor(unpack(COLORS.muted))

  local incoming = CreateFrame("Frame", nil, drivePanel, "BackdropTemplate")
  incoming:SetSize(502, 108)
  incoming:SetPoint("BOTTOMLEFT", drivePanel, "BOTTOMLEFT", 190, 18)
  MakeBackdrop(incoming, 0, COLORS.panel)
  MakeText(incoming, "REQUEST QUEUE", "small", 14, -10, 180)
  incoming.pageLabel = MakeText(incoming, "", "small", 330, -10, 56)
  incoming.pageLabel:SetJustifyH("RIGHT")
  incoming.pageLabel:SetTextColor(unpack(COLORS.muted))
  MakeButton(incoming, "<", 22, 18, 398, -8, function()
    if UI.state.queuePage > 1 then
      UI.state.queuePage = UI.state.queuePage - 1
      UI.Refresh()
    end
  end)
  MakeButton(incoming, ">", 22, 18, 426, -8, function()
    UI.state.queuePage = UI.state.queuePage + 1
    UI.Refresh()
  end)

  for i = 1, 2 do
    local row = CreateFrame("Frame", nil, incoming, "BackdropTemplate")
    row:SetSize(474, 37)
    row:SetPoint("TOPLEFT", incoming, "TOPLEFT", 14, -30 - (i - 1) * 39)
    MakeBackdrop(row, 0, COLORS.panel2)

    row.text = MakeText(row, "", "small", 8, -11, 258)
    row.accept = MakeButton(row, "Accept", 54, 25, 270, 6, function()
      local inc = shownIncoming[row.rowIndex]
      if inc then PP.Booking.Accept(inc.id) end
    end, true)
    row.decline = MakeButton(row, "Decline", 54, 25, 328, 6, function()
      local inc = shownIncoming[row.rowIndex]
      if inc then PP.Booking.Decline(inc.id) end
    end)
    row.invite = MakeButton(row, "Invite", 54, 25, 386, 6, function()
      local inc = shownIncoming[row.rowIndex]
      if inc then PP.Booking.InviteRider(inc.id) end
    end)
    row.rowIndex = i
    incomingRows[i] = row
  end
  drivePanel.incoming = incoming
end

function UI.Create()
  if frame then return end

  frame = CreateFrame("Frame", "PortalPoolFrame", UIParent, "BackdropTemplate")
  frame:SetSize(720, 530)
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
  MakeBackdrop(frame, 0, COLORS.bg)
  if frame.SetBackdropBorderColor then
    frame:SetBackdropBorderColor(unpack(COLORS.line))
  end
  if UISpecialFrames and tinsert then
    tinsert(UISpecialFrames, "PortalPoolFrame")
  end

  local accent = frame:CreateTexture(nil, "ARTWORK")
  accent:SetSize(720, 3)
  accent:SetPoint("TOP", frame, "TOP", 0, 0)
  accent:SetColorTexture(unpack(COLORS.accent))

  local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -18)
  title:SetText("PORTALPOOL")
  title:SetTextColor(unpack(COLORS.text))

  local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -2, -2)

  local sidebar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
  sidebar:SetSize(154, 474)
  sidebar:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -38)
  MakeBackdrop(sidebar, 0, COLORS.sidebar)

  MakeText(sidebar, "BOOKING", "small", 14, -14, 126)
  rideTabBtn = MakeButton(sidebar, "Ride", 126, 42, 14, -42, function()
    UI.Show("RIDE")
  end, true)
  driveTabBtn = MakeButton(sidebar, "Drive", 126, 42, 14, -90, function()
    UI.Show("DRIVE")
  end)

  local divider = sidebar:CreateTexture(nil, "ARTWORK")
  divider:SetSize(126, 1)
  divider:SetPoint("TOPLEFT", sidebar, "TOPLEFT", 14, -146)
  divider:SetColorTexture(unpack(COLORS.line))

  MakeText(sidebar, "CHARACTER", "small", 14, -162, 126)
  sidebarRole = MakeText(sidebar, "Rider", "small", 14, -188, 126)
  sidebarRole:SetTextColor(unpack(COLORS.text))

  MakeText(sidebar, "ACTIVITY", "small", 14, -222, 126)
  sidebarStatus = MakeText(sidebar, "Idle", "small", 14, -248, 126)
  sidebarStatus:SetTextColor(unpack(COLORS.muted))

  BuildRidePanel()
  BuildDrivePanel()

  local _, class = UnitClass("player")
  if class == "WARLOCK" then
    UI.state.driveService = "SUMMON"
  elseif class == "MAGE" then
    UI.state.driveService = "PORTAL"
  end
  UI.state.rideDest = PP.Places.CurrentSummonDestination() or PP.PortalPlaces[1].id
  local mine = PP.DB.myOffer
  if mine.service then UI.state.driveService = mine.service end
  if UI.state.driveService == "SUMMON" then
    UI.state.driveDest = PP.Places.CurrentSummonDestination() or mine.dest
  elseif PP.Places.IsValidDestination("PORTAL", mine.dest) then
    UI.state.driveDest = mine.dest
  else
    UI.state.driveDest = PP.PortalPlaces[1].id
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

local function CanDrive()
  local _, class = UnitClass("player")
  return class == "WARLOCK" or class == "MAGE"
end

local function SetDriveEnabled(enabled)
  local function setBtn(btn)
    if not btn then return end
    if enabled then btn:Enable() else btn:Disable() end
    if type(btn.label) == "table" or type(btn.label) == "userdata" then
      btn.label:SetTextColor(unpack(enabled and COLORS.muted or COLORS.faint))
    end
  end
  for _, btn in pairs(drivePanel.driveServiceButtons or {}) do setBtn(btn) end
  for _, btn in pairs(driveDestButtons) do setBtn(btn) end
  setBtn(currentSummonBtn)
  setBtn(drivePanel.saveBtn)
  for _, btn in pairs(drivePanel.availability or {}) do setBtn(btn) end
  for _, box in ipairs({ fareGold, fareSilver, fareCopper }) do
    if box then
      box:EnableMouse(enabled)
      box:SetTextColor(unpack(enabled and COLORS.text or COLORS.faint))
    end
  end
end

function UI.SaveOfferFromPanel()
  if not CanDrive() then
    PP.Print("Only warlocks and mages can offer rides.")
    return
  end
  if UI.state.driveService == "SUMMON" then
    UI.state.driveDest = PP.Places.CurrentSummonDestination()
  end
  if not UI.state.driveService or not UI.state.driveDest then
    PP.Print("A valid service and destination are required.")
    return
  end
  local g = tonumber(fareGold:GetText()) or 0
  local s = tonumber(fareSilver:GetText()) or 0
  local c = tonumber(fareCopper:GetText()) or 0
  if g ~= g or g >= math.huge or s ~= s or s >= math.huge
    or c ~= c or c >= math.huge then
    PP.Print("Enter a valid fare in gold, silver, and copper.")
    return
  end
  g = math.max(0, math.floor(g))
  s = math.max(0, math.min(99, math.floor(s)))
  c = math.max(0, math.min(99, math.floor(c)))
  local fare = g * 10000 + s * 100 + c
  if fare < 0 or fare >= math.huge then
    PP.Print("Enter a valid fare in gold, silver, and copper.")
    return
  end
  local mine = PP.DB.myOffer
  if (mine.state == "OPEN" or mine.state == "BUSY")
    and (mine.service ~= UI.state.driveService or mine.dest ~= UI.state.driveDest
      or (mine.service == PP.SERVICE.PORTAL
        and mine.origin ~= PP.Places.CurrentSummonDestination())) then
    PP.Discovery.Withdraw()
  end
  if not PP.State.SetOffer(UI.state.driveService, UI.state.driveDest, fare) then
    PP.Print("Could not save that offer. Check the service and destination.")
    return
  end
  PP.Print("offer saved: " .. string.lower(UI.state.driveService) .. " to "
    .. PP.Places.Resolve(UI.state.driveService, UI.state.driveDest).name
    .. " for " .. PP.FormatMoney(fare) .. ".")
  if PP.DB.myOffer.state == "OPEN" or PP.DB.myOffer.state == "BUSY" then
    PP.Discovery.Advertise()
  end
  UI.Refresh()
end

function UI.SetAvailability(state)
  if not CanDrive() and state ~= "CLOSED" then
    PP.Print("Only warlocks and mages can offer rides.")
    return
  end
  local mine = PP.DB.myOffer
  if state ~= "CLOSED" and (not mine.service or not mine.dest
    or mine.service ~= UI.state.driveService or mine.dest ~= UI.state.driveDest
    or (mine.service == PP.SERVICE.PORTAL
      and mine.origin ~= PP.Places.CurrentSummonDestination())) then
    PP.Print("Save an offer first, then set availability.")
    return
  end
  if state == "CLOSED" then PP.Discovery.Withdraw() end
  PP.State.SetOfferState(state)
  if state == "OPEN" or state == "BUSY" then PP.Discovery.Advertise() end
  UI.Refresh()
end

function UI.Show(tab)
  UI.state.tab = tab or UI.state.tab
  if not frame then return end
  frame:Show()
  SetButtonSelected(rideTabBtn, UI.state.tab == "RIDE")
  SetButtonSelected(driveTabBtn, UI.state.tab == "DRIVE")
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
  if not frame then return end
  if frame:IsShown() then frame:Hide()
  else UI.Show(UI.state.tab) end
end

-- ---------------------------------------------------------------------------
-- Refresh
-- ---------------------------------------------------------------------------

function UI.Refresh()
  if not frame then return end
  local rideDestinations
  if UI.state.rideService == "PORTAL" then
    rideDestinations = PortalDestinationsForSearch(UI.state.rideSearch)
  else
    rideDestinations = FilterDestinations(
      PP.Discovery.DestinationsFor("SUMMON"), UI.state.rideSearch)
  end
  local selectedDestination = false
  for _, place in ipairs(rideDestinations) do
    if place.id == UI.state.rideDest then
      selectedDestination = true
      break
    end
  end
  if not selectedDestination then
    UI.state.rideDest = rideDestinations[1] and rideDestinations[1].id or nil
    UI.state.selectedOfferKey = nil
  end
  UpdateDestinationGrid(rideDestButtons, rideDestinationContent, 0, 0, rideDestinations, function(id)
    UI.state.rideDest = id
    UI.state.selectedOfferKey = nil
    UI.state.ridePage = 1
    UI.Refresh()
  end)
  PaintDestinationGrid(rideDestButtons, UI.state.rideDest)
  PaintSegment(ridePanel.rideServiceButtons, UI.state.rideService)
  local offeringSummon = UI.state.driveService == "SUMMON"
  local currentSummonDest = PP.Places.CurrentSummonDestination()
  if currentSummonDest then
    UI.state.driveDest = offeringSummon and currentSummonDest or UI.state.driveDest
  end
  local currentSummonPlace = currentSummonDest
    and PP.Places.Resolve("SUMMON", currentSummonDest)
  currentSummonBtn.label:SetText(currentSummonPlace
    and ("Summon at " .. currentSummonPlace.name)
    or "Summon location unavailable")
  if offeringSummon then
    currentSummonBtn:Show()
    UpdateDestinationGrid(driveDestButtons, drivePanel.destinationParent, 16, -150,
      {}, function() end, true)
  else
    currentSummonBtn:Hide()
    UpdateDestinationGrid(driveDestButtons, drivePanel.destinationParent, 16, -150,
      PP.PortalPlaces, function(id)
        UI.state.driveDest = id
        UI.Refresh()
      end, true)
    PaintDestinationGrid(driveDestButtons, UI.state.driveDest)
  end
  PaintSegment(drivePanel.driveServiceButtons, UI.state.driveService)

  local _, class = UnitClass("player")
  if class == "WARLOCK" then
    sidebarRole:SetText("Summoner")
  elseif class == "MAGE" then
    sidebarRole:SetText("Portal Mage")
  else
    sidebarRole:SetText("Rider")
  end

  local ctx = {
    riderName = PP.MyName(),
    ratingFor = function(name) return PP.State.MyRatingFor(name) end,
    isLetDown = function(name) return PP.State.IsLetDown(name) end,
  }
  local matchingOffers = PP.Discovery.ListFor(UI.state.rideService, UI.state.rideDest)
  if UI.state.rideService == PP.SERVICE.PORTAL then
    local searched = {}
    for _, offer in ipairs(matchingOffers) do
      if PortalOfferMatchesSearch(offer, UI.state.rideSearch) then
        searched[#searched + 1] = offer
      end
    end
    matchingOffers = searched
  end
  shownOffers = PP.Rank.SortOffers(matchingOffers, ctx)
  local selectedOffer
  for _, offer in ipairs(shownOffers) do
    if OfferKey(offer) == UI.state.selectedOfferKey then
      selectedOffer = offer
      break
    end
  end
  if not selectedOffer then
    UI.state.selectedOfferKey = nil
  end

  local offerPages = math.max(1, math.ceil(#shownOffers / 4))
  if UI.state.ridePage > offerPages then UI.state.ridePage = offerPages end
  local offerFirst = (UI.state.ridePage - 1) * 4
  if #shownOffers == 0 then
    ridePanel.offerHead.count:SetText("0 offers")
  elseif offerPages > 1 then
    ridePanel.offerHead.count:SetText(string.format("%d offers  %d/%d",
      #shownOffers, UI.state.ridePage, offerPages))
  else
    ridePanel.offerHead.count:SetText(#shownOffers .. (#shownOffers == 1 and " offer" or " offers"))
  end
  if ridePanel.prevBtn then
    if UI.state.ridePage > 1 then ridePanel.prevBtn:Enable() else ridePanel.prevBtn:Disable() end
    if UI.state.ridePage < offerPages then ridePanel.nextBtn:Enable() else ridePanel.nextBtn:Disable() end
  end

  for i, row in ipairs(rideRows) do
    local offer = shownOffers[offerFirst + i]
    if offer then
      row:Show()
      row.rowIndex = offerFirst + i
      local selected = OfferKey(offer) == UI.state.selectedOfferKey
      local paintKey = selected and "sel" or "unsel"
      if row._ppPaint ~= paintKey then
        row._ppPaint = paintKey
        MakeBackdrop(row, 0, selected and COLORS.accentDark or COLORS.panel2)
        if row.SetBackdropBorderColor then
          row:SetBackdropBorderColor(unpack(selected and COLORS.accent or COLORS.line))
        end
      end
      row.provider:SetText(offer.provider)
      row.provider:SetTextColor(unpack(selected and COLORS.text or COLORS.accent))
      local detail = PP.FormatMoney(offer.fare) .. "  /  "
        .. (offer.state == "OPEN" and "Open" or "Busy")
      if offer.confidence == 0 then detail = detail .. "  /  Direct" end
      row.detail:SetText(detail)
    else
      row:Hide()
    end
  end

  local ride = PP.Booking.MyRide()
  local hasSelection = selectedOffer ~= nil
  local atPortalOrigin = hasSelection
    and selectedOffer.service == PP.SERVICE.PORTAL
    and selectedOffer.origin == PP.Places.CurrentSummonDestination()
  if hasSelection and selectedOffer.state == "OPEN" and not ride
    and (selectedOffer.service ~= PP.SERVICE.PORTAL or atPortalOrigin) then
    requestBtn:Show()
  else
    requestBtn:Hide()
  end
  if ride then cancelBtn:Show() else cancelBtn:Hide() end
  local atDestination = ride and ride.phase == "ACTIVE"
    and PP.AtPlace(PP.Places.Resolve(ride.service, ride.dest))
  if atDestination then arrivalBtn:Show() else arrivalBtn:Hide() end
  if hasSelection and not ride then blockBtn:Show() else blockBtn:Hide() end

  if ride then
    local place = PP.Places.Resolve(ride.service, ride.dest)
    local route = ride.service == PP.SERVICE.PORTAL
      and (string.sub(ride.origin or "", 6) .. " -> ")
      or ""
    rideStatus:SetText("RIDE WITH " .. string.upper(ride.provider))
    rideActionStatus:SetText(route .. (place and place.name or ride.dest) .. "  /  "
      .. PP.FormatMoney(ride.fare) .. "  /  "
      .. (ride.phase == "OUTBOUND" and "Waiting for answer"
        or ("Accepted" .. (ride.stage and "  /  " .. string.lower(ride.stage) or ""))))
  elseif #shownOffers == 0 then
    rideStatus:SetText("NO OFFERS KNOWN")
    rideActionStatus:SetText("Learn offers around guildmates and group members.")
  elseif hasSelection then
    rideStatus:SetText("SELECTED: " .. string.upper(selectedOffer.provider))
    if selectedOffer.service == PP.SERVICE.PORTAL then
      local origin = PP.Places.Resolve("SUMMON", selectedOffer.origin)
      local destination = PP.Places.Resolve("PORTAL", selectedOffer.dest)
      local route = "Meet Mage in " .. (origin and origin.name or selectedOffer.origin)
        .. " -> portal to " .. (destination and destination.name or selectedOffer.dest) .. ". "
      if not atPortalOrigin then
        rideActionStatus:SetText(route .. "Travel there before requesting.")
      elseif selectedOffer.state == "OPEN" then
        rideActionStatus:SetText(route .. PP.FormatMoney(selectedOffer.fare)
          .. " owed if the booking is accepted.")
      else
        rideActionStatus:SetText("This provider is busy; choose an open offer.")
      end
    else
      rideActionStatus:SetText(selectedOffer.state == "OPEN"
        and (PP.FormatMoney(selectedOffer.fare) .. " owed if the booking is accepted.")
        or "This provider is busy; choose an open offer.")
    end
  else
    rideStatus:SetText("CHOOSE A PROVIDER")
    rideActionStatus:SetText("Select an offer to review and request it.")
  end

  local last = PP.Booking.lastTrip
  if last and not last.rating then ratingRow:Show() else ratingRow:Hide() end

  local _, class = UnitClass("player")
  if class == "WARLOCK" then
    driveNote:SetText("Warlock  /  Summoning offers")
  elseif class == "MAGE" then
    driveNote:SetText("Mage  /  Portal offers")
  else
    driveNote:SetText("Rider character  /  No offer class")
  end

  local mine = PP.DB.myOffer
  if mine.service and mine.dest then
    local place = PP.Places.Resolve(mine.service, mine.dest)
    local route = mine.service == PP.SERVICE.PORTAL
      and ("From " .. (string.sub(mine.origin or "", 6) or "") .. " -> ")
      or ""
    offerSummary:SetText(route .. (place and place.name or mine.dest) .. "\n"
      .. PP.FormatMoney(mine.fare) .. "\n\n"
      .. string.upper(mine.service))
  else
    offerSummary:SetText("No offer saved yet.")
  end

  for state, btn in pairs(drivePanel.availability) do
    SetButtonSelected(btn, mine.state == state)
  end

  shownIncoming = {}
  for _, incoming in pairs(PP.Booking.incoming) do
    shownIncoming[#shownIncoming + 1] = incoming
  end
  table.sort(shownIncoming, function(a, b)
    return (a.receivedAt or 0) < (b.receivedAt or 0)
  end)

  local queuePages = math.max(1, math.ceil(#shownIncoming / 2))
  if UI.state.queuePage > queuePages then UI.state.queuePage = queuePages end
  local queueFirst = (UI.state.queuePage - 1) * 2
  if drivePanel.incoming and drivePanel.incoming.pageLabel then
    drivePanel.incoming.pageLabel:SetText(queuePages > 1
      and (UI.state.queuePage .. "/" .. queuePages) or "")
  end

  for i, row in ipairs(incomingRows) do
    local incoming = shownIncoming[queueFirst + i]
    if incoming then
      row:Show()
      row.rowIndex = queueFirst + i
      local place = PP.Places.Resolve(incoming.service, incoming.dest)
      local route = incoming.service == PP.SERVICE.PORTAL
        and (string.sub(incoming.origin or "", 6) .. " -> ")
        or ""
      row.text:SetText(incoming.rider .. "  /  "
        .. route .. (place and place.name or incoming.dest) .. "  /  "
        .. PP.FormatMoney(incoming.fare))
      if incoming.phase == "INBOUND" then
        row.accept:Show()
        row.decline:Show()
        row.invite:Hide()
      else
        row.accept:Hide()
        row.decline:Hide()
        row.invite:Show()
      end
    else
      row:Hide()
    end
  end

  driveStatus:SetText(#shownIncoming == 0 and "No requests right now."
    or #shownIncoming .. " active request" .. (#shownIncoming == 1 and "" or "s"))

  if ride then
    sidebarStatus:SetText(ride.phase == "OUTBOUND" and "Request sent"
      or "Ride active")
  elseif #shownIncoming > 0 then
    sidebarStatus:SetText(#shownIncoming .. " request" .. (#shownIncoming == 1 and "" or "s"))
  elseif PP.DB.myOffer.state == "OPEN" then
    sidebarStatus:SetText("Offering")
  elseif PP.DB.myOffer.state == "BUSY" then
    sidebarStatus:SetText("Busy")
  else
    sidebarStatus:SetText("Idle")
  end

  SetDriveEnabled(CanDrive())
end
