local _, BL = ...

-- Texts in the player's language. The code asks for each text in English, L['Settings'], and gets
-- the translation, or the same English text when there is none. Each language is a file of its own,
-- Locale_xxXX.lua: BL.Locales.xxXX = { ['Settings'] = '...' }.
BL.Locales = {}
local current = {}
local L = setmetatable({}, { __index = function(_, text) return current[text] or text end })
BL.L = L
BL.language = 'enUS'
BL.DOT = ' · '

-- Clients that share a translation.
local SAME = { esES = 'esMX', ptPT = 'ptBR', enGB = 'enUS' }
-- The languages to choose in Settings, each by its own name.
local NAMES = { enUS = 'English', esMX = 'Español', ptBR = 'Português', ruRU = 'Русский' }
BL.LANGUAGES = { 'auto', 'enUS', 'esMX', 'ptBR', 'ruRU' }

local function clientLanguage()
  local c = GetLocale and GetLocale() or 'enUS'
  c = SAME[c] or c
  return BL.Locales[c] and c or 'enUS'
end

-- The font that draws a language: the game's, except for Russian in a client of another language,
-- whose font lacks those letters. The game brings its Cyrillic one in every client.
function BL:FontFor(code)
  if code == 'ruRU' and GetLocale() ~= 'ruRU' then return 'Fonts\\FRIZQT___CYR.TTF' end
  return STANDARD_TEXT_FONT
end

-- choice: a language, or 'auto' for the client's. Called when the saved settings are loaded; the
-- windows are built after it, so a change needs a /reload.
function BL:SetLanguage(choice)
  local code = (choice == 'enUS' or self.Locales[choice]) and choice or clientLanguage()
  self.language, current = code, self.Locales[code] or {}
  self.font = self:FontFor(code)
  -- Between two texts. The game draws Russian with a font that has no middle dot: it came out as "?".
  self.DOT = code == 'ruRU' and ' - ' or ' · '
end

-- Our texts in a font string of the game's: its font may lack this language's letters ("?????").
function BL:OwnFont(fs)
  if self:FontFor(self.language) == STANDARD_TEXT_FONT then return end
  local _, size, flags = fs:GetFont()
  fs:SetFont(self.font, size or 12, flags or '')
end

-- Lines of the game's tooltips. When one has Cyrillic letters the game may change to its Cyrillic font
-- and forget the line's color (it came out white, at random). The color then goes inside the text,
-- where it stays.
local function tint(text, r, g, b)
  if type(text) ~= 'string' or not r or not text:find('[\208-\211][\128-\191]') then return text end
  local code = ('|cff%02x%02x%02x'):format(math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
  return code .. text:gsub('|r', '|r' .. code) .. '|r'
end
function BL.TipLine(tip, text, r, g, b, wrap) tip:AddLine(tint(text, r, g, b), r, g, b, wrap) end
function BL.TipDouble(tip, left, right, r, g, b, r2, g2, b2)
  tip:AddDoubleLine(tint(left, r, g, b), tint(right, r2, g2, b2), r, g, b, r2, g2, b2)
end

function BL:LanguageName(choice)
  return NAMES[choice] or (L['Automatic'] .. ' (' .. NAMES[clientLanguage()] .. ')')
end

-- The font for a language's name in the list: "Русский" needs its own letters.
function BL:LanguageFont(choice)
  return self:FontFor(choice == 'ruRU' and 'ruRU' or self.language)
end

-- A dungeon's name (its English one and its keystone map) in the language of the addon, also when
-- the game is in another. In a client whose language has no translation, the game's own name.
-- (By map for the ones that open later: the data may name them in another way.)
local LATER = { [227] = 'Return to Karazhan: Lower', [234] = 'Return to Karazhan: Upper',
  [233] = 'Cathedral of Eternal Night', [239] = 'Seat of the Triumvirate' }
function BL:DungeonName(english, map)
  english = LATER[map] or english
  if current[english] then return current[english] end
  if self.settings.language == 'auto' and C_ChallengeMode and C_ChallengeMode.GetMapInfo then
    local ok, name = pcall(C_ChallengeMode.GetMapInfo, map)
    if ok and type(name) == 'string' and name ~= '' then return name end
  end
  return english
end

-- A count with its word: Amount(3, '%d day', '%d days'). Russian has a third form, for 2 to 4:
-- its translation is under '%d days|few'.
function BL.Amount(n, one, many)
  local key = n == 1 and one or many
  if BL.language == 'ruRU' then
    local d, h = n % 10, n % 100
    if d == 1 and h ~= 11 then key = one
    elseif d >= 2 and d <= 4 and (h < 12 or h > 14) and current[many .. '|few'] then key = many .. '|few'
    else key = many end
  end
  return (L[key]):format(n)
end
