local ADDON, BL = ...
local L = BL.L

-- The end of a Mythic+: a small window with everyone's loot, your gold and artifact power, the time
-- and the chests, to see at a glance what dropped and if the key was worth it. All of it comes from
-- the game's events and ids, never from the chat, so neither the client's language nor other addons'
-- messages change it: C_ChallengeMode.GetCompletionInfo and ENCOUNTER_LOOT_RECEIVED.
-- Nothing is saved: it is gone after /reload.

local W, HEAD, TOP, ROW_H = 400, 48, 170, 30
local LISTEN = 600      -- seconds after the end in which loot still counts
local ACCOLADE = 141852 -- an artifact power item, to know the others by when the game can't tell

-- The game may name the dungeon by its instance map instead of its keystone map: Tauri does, at the
-- end of the key. (Karazhan's two halves share one: for those, the map kept at the start.)
local KEYSTONE_MAP = { [1456] = 197, [1466] = 198, [1501] = 199, [1477] = 200, [1458] = 206, [1493] = 207,
  [1492] = 208, [1516] = 209, [1571] = 210, [1677] = 233, [1753] = 239 }
-- Part of the timer for +3 and for +2. (Out of time is +0: there is a chest too, but the key goes down.)
local THREE, TWO = 0.6, 0.8
local ENDS = { [0] = 0, 1 - TWO, 1 - THREE, 1 } -- where +1, +2 and +3 end in the bar of the time left
-- By chests, the colors of the tooltips' "+2" (Keys.lua): out of time red, +1 green, +2 blue, +3 gold.
local COLORS = { [0] = { 1, 0.42, 0.42 }, { 0.12, 0.9, 0.1 }, { 0.3, 0.65, 1 }, { 1, 0.79, 0.3 } }

local f              -- the window
local active         -- the keystone map of the key being played
local run            -- the last finished key
local gold, money = 0, nil -- copper earned in this key; your money at the last look

local function shortName(name) return name and (name:match('^[^-]+') or name) end

local function isArtifactPower(itemID)
  if itemID == ACCOLADE then return true end
  return IsArtifactPowerItem and IsArtifactPowerItem(itemID) or false
end

-- "Grants 1.2 million Artifact Power...", "Grants 52,500 Artifact Power...": the number, from the
-- item's own tooltip, which already has your artifact knowledge. The game gives it nowhere else, so
-- this is the only thing here read from a text: word is "Artifact Power" in the client's language, and
-- it must come right after the number or after a "million" known here. Otherwise nil, and it isn't shown.
function BL.ParsePower(text, word)
  local num, rest = tostring(text or ''):match('(%d[%d%.,]*)%s*(.*)$')
  if not num then return nil end
  num = num:gsub('[%.,]+$', '')
  rest = rest:lower()
  local factor
  for _, w in ipairs({ { 'mil mill', 1e9 }, { 'mil milh', 1e9 }, { 'billion', 1e9 }, { 'bilh', 1e9 }, { 'млрд', 1e9 },
    { 'mill', 1e6 }, { 'milh', 1e6 }, { 'млн', 1e6 }, { 'мил', 1e6 } }) do
    if rest:sub(1, #w[1]) == w[1] then factor = w[2]; break end
  end
  if not factor then
    local at = word and rest:find(word:lower(), 1, true)
    if not at or at > 5 then return nil end -- "52,500 de poder..." is fine; "1,2 milioni di..." is not
    return tonumber((num:gsub('[%.,]', '')))
  end
  -- With "million" the last mark is the decimal one.
  local whole, part = num:match('^(.*)[%.,](%d+)$')
  local n = whole and tonumber((whole:gsub('[%.,]', '')) .. '.' .. part) or tonumber(num)
  return n and n * factor
end

local scan
local function powerOf(link)
  if not scan then scan = CreateFrame('GameTooltip', 'VettedPowerScan', nil, 'GameTooltipTemplate') end
  scan:SetOwner(UIParent, 'ANCHOR_NONE')
  scan:ClearLines()
  scan:SetHyperlink(link)
  local use = ITEM_SPELL_TRIGGER_ONUSE -- "Use:", in the client's language
  for i = 2, scan:NumLines() do
    local fs = _G['VettedPowerScanTextLeft' .. i]
    local text = fs and fs:GetText()
    if text and use and text:find(use, 1, true) == 1 and text:find('%d') then return BL.ParsePower(text:sub(#use + 1), ARTIFACT_POWER) end
  end
end

function BL.PowerText(n)
  if n >= 1e9 then return ('%.2f B'):format(n / 1e9) end
  if n >= 1e6 then return ('%.1f M'):format(n / 1e6) end
  if n >= 1e4 then return ('%.0f K'):format(n / 1e3) end
  return tostring(math.floor(n))
end

local function clock(seconds)
  seconds = math.floor(seconds)
  return ('%d:%02d'):format(math.floor(seconds / 60), seconds % 60)
end

-- How close it was: what was missing for one more, what was left with +3, or how late.
local function closeness(r)
  if r.seconds > r.limit then return (L['Out of time by %s']):format(clock(r.seconds - r.limit)) end
  if r.chests >= 3 then return (L['+3 with %s to spare']):format(clock(r.limit * THREE - r.seconds)) end
  local goal = r.chests + 1
  return (L['Missed +%d by %s']):format(goal, clock(r.seconds - r.limit * (goal == 3 and THREE or TWO) + 0.999))
end

-- Rows: every item, by player (you first, then as they were in the group). The game tells of each
-- one's loot when they open the chest, and everyone gets artifact power in it: those without any
-- news have not opened it yet, and those with only that power got no loot.
local function rowsOf(r)
  local rows = {}
  for _, p in ipairs(r.players) do
    local any = false
    for _, item in ipairs(r.items) do
      if item.name == p.name then
        rows[#rows + 1] = { name = not any and p.name or '', class = p.class, item = item }
        any = true
      end
    end
    if not any then rows[#rows + 1] = { name = p.name, class = p.class, opened = p.opened } end
  end
  return rows
end

local function rowFor(i)
  local r = f.rows[i]
  if r then return r end
  r = CreateFrame('Button', nil, f)
  r:SetSize(W - 24, ROW_H); r:SetPoint('TOPLEFT', 12, -TOP - (i - 1) * ROW_H)
  local hl = r:CreateTexture(nil, 'HIGHLIGHT'); hl:SetAllPoints(); hl:SetColorTexture(1, 1, 1, 0.05)
  r.name = BL.Text(r, 13); r.name:SetPoint('LEFT', 6, 0); r.name:SetWidth(108)
  r.icon = r:CreateTexture(nil, 'ARTWORK'); r.icon:SetSize(22, 22); r.icon:SetPoint('LEFT', 120, 0)
  r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  r.ilvl = BL.Text(r, 13, nil, 'RIGHT'); r.ilvl:SetPoint('RIGHT', -6, 0)
  r.text = BL.Text(r, 13); r.text:SetPoint('LEFT', 150, 0); r.text:SetPoint('RIGHT', -44, 0)
  r:SetScript('OnEnter', function(self)
    if not self.link then return end
    GameTooltip:SetOwner(self, 'ANCHOR_RIGHT')
    GameTooltip:SetHyperlink(self.link)
    GameTooltip:Show()
  end)
  r:SetScript('OnLeave', function() GameTooltip:Hide() end)
  -- Shift-click links it in chat and Ctrl-click tries it on, as anywhere in the game.
  r:SetScript('OnClick', function(self) if self.link then HandleModifiedItemClick(self.link) end end)
  f.rows[i] = r
  return r
end

local function draw()
  if not f or not run then return end
  f.title:SetText(('%s  |cffffd100+%d|r'):format(run.dungeon, run.level))
  for i, c in ipairs(f.chests) do
    local got = i <= run.chests
    c:SetDesaturated(not got); c:SetAlpha(got and 1 or 0.25)
  end
  local color = COLORS[run.chests] or COLORS[3]
  f.count:SetText('+' .. run.chests); f.count:SetTextColor(color[1], color[2], color[3])
  f.bar:SetShown(run.limit and true or false)
  f.close:SetText(run.limit and closeness(run) or '')
  if run.limit then
    -- The whole bar is the timer and it fills with the time left, as the game's own timer in the key:
    -- fuller is better, and out of time it is empty.
    local part = math.max(0, math.min(1, 1 - run.seconds / run.limit))
    f.fill:SetShown(part > 0); f.fill:SetWidth(math.max(1, f.bar:GetWidth() * part))
    f.fill:SetColorTexture(color[1], color[2], color[3], 0.85)
    for i, z in ipairs(f.zones) do
      local c = i <= run.chests and COLORS[i] or { 0.42, 0.4, 0.42 }
      z:SetTextColor(c[1], c[2], c[3])
    end
  end
  f.time:SetText(('|cff%s%s|r%s'):format(run.inTime and '7dff8f' or 'ff5a5a', clock(run.seconds), run.limit and (' / ' .. clock(run.limit)) or ''))
  f.gold:SetText((L['Gold: %s']):format('|cffffffff' .. GetCoinTextureString(math.floor(run.gold / 10000) * 10000) .. '|r'))
  f.power:SetText(run.power > 0 and (L['Artifact power: %s']):format('|cffe5cc80' .. BL.PowerText(run.power) .. '|r') or '')
  local rows = rowsOf(run)
  for i, d in ipairs(rows) do
    local r = rowFor(i)
    r.name:SetText(d.name); r.name:SetTextColor(BL.ClassColor(d.class))
    r.link = d.item and d.item.link
    r.icon:SetShown(d.item and true or false)
    if d.item then
      r.icon:SetTexture(GetItemIcon(d.item.id))
      r.text:SetText(d.item.link:gsub('|h%[(.-)%]|h', '|h%1|h') .. (d.item.count > 1 and (' x' .. d.item.count) or ''))
      r.ilvl:SetText(d.item.ilvl or '')
    else
      r.text:SetText('|cff8a8a96' .. (d.opened and L['No loot'] or L['Has not opened the chest yet']) .. '|r')
      r.ilvl:SetText('')
    end
    r:Show()
  end
  for i = #rows + 1, #f.rows do f.rows[i]:Hide() end
  f:SetHeight(TOP + #rows * ROW_H + 14)
end

local function build()
  f = CreateFrame('Frame', 'VettedKeySummary', UIParent)
  f:SetSize(W, 200); f:SetPoint('CENTER', 0, 120)
  f:SetFrameStrata('DIALOG'); f:SetToplevel(true)
  BL.Panel(f, 14)
  f:Hide()
  tinsert(UISpecialFrames, 'VettedKeySummary') -- Esc closes it
  f:SetMovable(true); f:SetClampedToScreen(true); f:EnableMouse(true); f:RegisterForDrag('LeftButton')
  f:SetScript('OnDragStart', f.StartMoving); f:SetScript('OnDragStop', f.StopMovingOrSizing)
  local head = BL.Bar(f, HEAD, 14)
  local icon = head:CreateTexture(nil, 'ARTWORK'); icon:SetAtlas('ChallengeMode-Chest'); icon:SetSize(34, 30); icon:SetPoint('LEFT', 12, 0)
  local close = BL.CloseButton(head, function() f:Hide() end); close:SetPoint('RIGHT', -10, 0)
  f.title = BL.Text(head, 16); f.title:SetPoint('LEFT', icon, 'RIGHT', 8, 0); f.title:SetPoint('RIGHT', close, 'LEFT', -8, 0)
  f.chests = {}
  for i = 1, 3 do
    local c = f:CreateTexture(nil, 'ARTWORK'); c:SetAtlas('VignetteLoot'); c:SetSize(36, 36)
    c:SetPoint('TOPLEFT', 10 + (i - 1) * 32, -HEAD - 3)
    f.chests[i] = c
  end
  f.count = BL.Text(f, 16); f.count:SetPoint('LEFT', f.chests[3], 'RIGHT', 4, 0)
  -- The time left as a bar, at its real scale: under it, where +1, +2 and +3 are.
  f.bar = CreateFrame('Frame', nil, f); f.bar:SetSize(W - 36, 8); f.bar:SetPoint('TOPLEFT', 18, -HEAD - 44)
  local back = f.bar:CreateTexture(nil, 'BACKGROUND'); back:SetAllPoints(); back:SetColorTexture(1, 1, 1, 0.1)
  f.fill = f.bar:CreateTexture(nil, 'ARTWORK'); f.fill:SetPoint('TOPLEFT'); f.fill:SetPoint('BOTTOMLEFT')
  f.zones = {}
  for i = 1, 3 do
    local z = BL.Text(f.bar, 12, nil, 'CENTER'); z:SetPoint('TOP', f.bar, 'BOTTOMLEFT', (W - 36) * (ENDS[i - 1] + ENDS[i]) / 2, -4)
    z:SetText('+' .. i)
    f.zones[i] = z
    if i < 3 then
      local m = f.bar:CreateTexture(nil, 'OVERLAY'); m:SetSize(2, 14); m:SetColorTexture(1, 1, 1, 0.9)
      m:SetPoint('CENTER', f.bar, 'LEFT', (W - 36) * ENDS[i], 0)
      -- A dark edge, to be seen on any color.
      local edge = f.bar:CreateTexture(nil, 'ARTWORK', nil, 2); edge:SetColorTexture(0, 0, 0, 0.85)
      edge:SetPoint('TOPLEFT', m, -1, 1); edge:SetPoint('BOTTOMRIGHT', m, 1, -1)
    end
  end
  f.close = BL.Text(f, 12, BL.COLORS.sub, 'CENTER'); f.close:SetPoint('TOP', 0, -HEAD - 74)
  f.time = BL.Text(f, 15, nil, 'RIGHT'); f.time:SetPoint('TOPRIGHT', -18, -HEAD - 12)
  f.gold = BL.Text(f, 13, BL.COLORS.sub); f.gold:SetPoint('TOPLEFT', 18, -HEAD - 96)
  f.power = BL.Text(f, 13, BL.COLORS.sub, 'RIGHT'); f.power:SetPoint('TOPRIGHT', -18, -HEAD - 96)
  f.rows = {}
end

-- /vt loot: the last key again.
function BL:ShowKeySummary()
  if not run then self:Print(L['No key finished since you entered the game.']); return end
  if not f then build() end
  draw(); f:Show(); f:Raise()
end

local function playerIn(r, name, class)
  for _, p in ipairs(r.players) do if p.name == name then p.class = p.class or class; return p end end
  local p = { name = name, class = class }
  r.players[#r.players + 1] = p
  return p
end

-- Item levels, once the game has the item.
local function itemLevels(r, tries)
  local missing = false
  for _, item in ipairs(r.items) do
    if not item.ilvl then
      item.ilvl = GetDetailedItemLevelInfo and GetDetailedItemLevelInfo(item.link) or select(4, GetItemInfo(item.link))
      missing = missing or not item.ilvl
    end
  end
  if missing and tries > 0 then C_Timer.After(1, function() itemLevels(r, tries - 1); if r == run then draw() end end) end
end

local EV = {}

local function activeMap()
  local map = C_ChallengeMode.GetActiveChallengeMapID and C_ChallengeMode.GetActiveChallengeMapID()
  return map and map > 0 and (KEYSTONE_MAP[map] or map) or nil
end

function EV.CHALLENGE_MODE_START()
  gold, money, active = 0, GetMoney(), nil
  C_Timer.After(1, function() active = activeMap() or active end)
end

-- Only what comes in: repairs don't count, nor what you sell.
function EV.PLAYER_MONEY()
  local now = GetMoney()
  local earned = money and now - money or 0
  money = now
  if earned <= 0 or (MerchantFrame and MerchantFrame:IsShown()) then return end
  if run and GetTime() - run.at < LISTEN and not run.closed then
    run.gold = run.gold + earned; draw()
  else
    gold = gold + earned
  end
end

function EV.CHALLENGE_MODE_COMPLETED()
  local map, level, ms, inTime, chests = C_ChallengeMode.GetCompletionInfo()
  if not map or map == 0 then return end
  map = KEYSTONE_MAP[map] or active or activeMap() or map
  active = nil
  local _, _, limit = C_ChallengeMode.GetMapInfo(map)
  if limit and limit <= 0 then limit = nil end
  run = { dungeon = BL:MapName(map) or '', level = level or 0, seconds = (ms or 0) / 1000, limit = limit, inTime = inTime,
    chests = inTime and chests or 0, gold = gold, power = 0, items = {}, players = {}, at = GetTime() }
  gold = 0
  playerIn(run, UnitName('player'), select(2, UnitClass('player')))
  for i = 1, 4 do
    local unit = 'party' .. i
    if UnitExists(unit) then playerIn(run, (UnitName(unit)), select(2, UnitClass(unit))) end
  end
  if not BL.settings.keySummary then return end
  local r = run
  C_Timer.After(0.5, function() if r == run then BL:ShowKeySummary() end end)
end

function EV.ENCOUNTER_LOOT_RECEIVED(_, itemID, link, count, player, class)
  if not run or run.closed or GetTime() - run.at > LISTEN or type(link) ~= 'string' then return end
  local name = shortName(player)
  playerIn(run, name, class).opened = true
  if isArtifactPower(itemID) then -- each one's own business: only yours is added up
    if name == UnitName('player') then
      local ok, n = pcall(powerOf, link)
      run.power = run.power + (ok and n or 0) * (tonumber(count) or 1)
    end
  else
    run.items[#run.items + 1] = { name = name, id = itemID, link = link, count = tonumber(count) or 1 }
    itemLevels(run, 5)
  end
  draw()
end

-- Out of that dungeon: what comes next is not from the key. The window stays as it was.
function EV.PLAYER_ENTERING_WORLD()
  money = GetMoney()
  active = activeMap() or active -- after a /reload in the middle of a key
  if run then run.closed = true end
end

function BL:InstallSummary()
  local e = CreateFrame('Frame', 'VettedSummaryEvents')
  for ev in pairs(EV) do e:RegisterEvent(ev) end
  e:SetScript('OnEvent', function(_, event, ...) EV[event](...) end)
  money = GetMoney()
end
