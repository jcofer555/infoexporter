addon.name    = 'infoexporter'
addon.author  = 'jcofer555'
addon.version = '1.0'
addon.desc    = 'Character info window: status, skills, rank, currencies, reset timers and warps.'

require('common')
local chat = require('chat')
local imgui = require('imgui')
local struct = require('struct')

local info = {}

-- Reset timers shown on the /info Resets tab. Typing /<command> records the current time for
-- the current character. An event is Available again either after `days` earth days, or, for
-- `weekly = true`, at the next conquest tally (the reward is once per conquest cycle).
-- ASSUMPTION: the weekly tally is Sunday 00:00 JST = Saturday 15:00 UTC. Change TALLY_OFFSET if
-- your server's tally differs. (Seconds after the Unix epoch of the first Saturday 15:00 UTC.)
local TALLY_OFFSET = 226800
local ResetEvents = {
    testyourmite = { label = 'Test Your Mite', days = 5 },
    pullingthestrings = { label = 'Pulling the Strings', days = 5 },
    pullingtheplug = { label = 'Pulling the Plug', days = 5 },
    eco          = { label = 'Eco Warrior', weekly = true },
    highwind     = { label = 'Highwind', weekly = true },
}
local ResetOrder = { 'testyourmite', 'pullingthestrings', 'pullingtheplug', 'eco', 'highwind' }

-- Unix time when the event recorded at `ts` becomes available again.
local function ResetAvailableAt(def, ts)
    if (def.weekly) then
        return ts - ((ts - TALLY_OFFSET) % 604800) + 604800
    end
    return ts + def.days * 86400
end

-- ===== /info popup =====
local infoDir = AshitaCore:GetInstallPath() .. 'config\\addons\\infoexporter'
local infoFile = infoDir .. '\\char_info.lua'
local oldInfoFile = AshitaCore:GetInstallPath() .. 'config\\addons\\luashitacast\\char_info.lua'
local infoData = {}
local infoVisible = { false }
local infoSelected = nil
local lastInfoCmd = 0     -- os.clock() of the last accepted /info, used to ignore double-fires
local infoFocus = false   -- true right after opening, so the window is brought to the front
local lastAutoRefresh = 0 -- os.clock() of the last refresh; while the window is open it refreshes every 60 seconds
local AUTO_REFRESH_SECONDS = 60
local checkparam_hide_on_refresh = true -- true: the /checkparam lines from the 60 second refresh are hidden from chat (the one on /info open still prints). false: show them every time.
local checkparam_hide_on_info = true -- true: the /checkparam lines from opening /info are hidden from chat too. false: they print once on open.
local checkparam_on_info = true -- true: opening /info also runs /checkparam <me> and saves its output. Set to false to only capture when you type /checkparam yourself.

local JobNames = {
    [1]='WAR',[2]='MNK',[3]='WHM',[4]='BLM',[5]='RDM',[6]='THF',[7]='PLD',[8]='DRK',
    [9]='BST',[10]='BRD',[11]='RNG',[12]='SAM',[13]='NIN',[14]='DRG',[15]='SMN',
    [16]='BLU',[17]='COR',[18]='PUP',[19]='DNC',[20]='SCH',[21]='GEO',[22]='RUN'
}
local CombatSkills = {
    [1]='Hand-to-Hand',[2]='Dagger',[3]='Sword',[4]='Great Sword',[5]='Axe',[6]='Great Axe',
    [7]='Scythe',[8]='Polearm',[9]='Katana',[10]='Great Katana',[11]='Club',[12]='Staff',
    [25]='Archery',[26]='Marksmanship',[27]='Throwing',[28]='Guarding',[29]='Evasion',
    [30]='Shield',[31]='Parrying'
}
local MagicSkills = {
    [32]='Divine',[33]='Healing',[34]='Enhancing',[35]='Enfeebling',[36]='Elemental',
    [37]='Dark',[38]='Summoning',[39]='Ninjutsu',[40]='Singing',[41]='Stringed',
    [42]='Wind',[43]='Blue'
}
local CraftSkills = {
    [48]='Fishing',[49]='Woodworking',[50]='Smithing',[51]='Goldsmithing',[52]='Clothcraft',
    [53]='Leathercraft',[54]='Bonecraft',[55]='Alchemy',[56]='Cooking'
}
local CraftRanks = { [0]='Amateur','Recruit','Initiate','Novice','Apprentice','Journeyman','Craftsman','Artisan','Adept','Veteran' }

-- Currency layouts: { byte offset into the packet (header included), format, label }.
-- 'i' = int32, 'H' = uint16.
-- UNVERIFIED: Currencies1 is written from memory of the retail 0x113 layout. Compare it
-- against your in-game Status > Currencies menu once and report any mismatch.
-- Currencies2 (0x118) is not mapped yet; the raw packet is still saved so it can be filled in.
local Currencies1 = {
    { 0x04, 'i', 'Conquest Points (San d\'Oria)' },
    { 0x08, 'i', 'Conquest Points (Bastok)' },
    { 0x0C, 'i', 'Conquest Points (Windurst)' },
    { 0x10, 'H', 'Beastmen\'s Seals' },
    { 0x12, 'H', 'Kindred\'s Seals' },
    { 0x14, 'H', 'Kindred\'s Crests' },
    { 0x16, 'H', 'High Kindred\'s Crests' },
    { 0x18, 'H', 'Sacred Kindred\'s Crests' },
    { 0x1A, 'H', 'Ancient Beastcoins' },
    { 0x1C, 'H', 'Valor Points' },
    { 0x1E, 'H', 'Scyld' },
    { 0x20, 'i', 'Guild Points (Fishing)' },
    { 0x24, 'i', 'Guild Points (Woodworking)' },
    { 0x28, 'i', 'Guild Points (Smithing)' },
    { 0x2C, 'i', 'Guild Points (Goldsmithing)' },
    { 0x30, 'i', 'Guild Points (Weaving)' },
    { 0x34, 'i', 'Guild Points (Leathercraft)' },
    { 0x38, 'i', 'Guild Points (Bonecraft)' },
    { 0x3C, 'i', 'Guild Points (Alchemy)' },
    { 0x40, 'i', 'Guild Points (Cooking)' },
    { 0x7C, 'i', 'Imperial Standing' }, -- confirmed with /info find
}
local Currencies2 = {
    -- Add entries here once the 0x118 layout is confirmed, e.g. { 0x04, 'i', 'Bayld' },
}
local CurrencyPackets = {
    [0x113] = { key = 'c1', layout = Currencies1 },
    [0x118] = { key = 'c2', layout = Currencies2 },
}
local currencyCache = {} -- latest values captured this session, keyed 'c1' / 'c2'
local currencyRaw = {}   -- latest raw packet bytes (hex) this session, keyed 'c1' / 'c2'

local fameSeen = {} -- last level saved per region this session, so multi-page dialogue saves once
local cacheOwner = nil -- character the session caches belong to

-- The addon stays loaded when you switch characters, so drop the previous character's cached data.
local function CheckCharacter()
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '' or name == cacheOwner) then return end
    if (cacheOwner ~= nil) then
        currencyCache, currencyRaw, fameSeen = {}, {}, {}
    end
    cacheOwner = name
end

local function SortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b)
        if type(a) == type(b) then return a < b end
        return tostring(a) < tostring(b)
    end)
    return keys
end

local function Serialize(v)
    if type(v) == 'table' then
        local out = {}
        for _, k in ipairs(SortedKeys(v)) do
            local key = (type(k) == 'number') and ('[' .. k .. ']') or ('[' .. string.format('%q', k) .. ']')
            out[#out + 1] = key .. '=' .. Serialize(v[k])
        end
        return '{' .. table.concat(out, ',') .. '}'
    elseif type(v) == 'string' then
        return string.format('%q', v)
    end
    return tostring(v)
end

local infoLoadFailed = false -- true if the saved file exists but could not be read; blocks saving so it is never overwritten

local function FileExists(path)
    local f = io.open(path, 'r')
    if f then f:close() return true end
    return false
end

-- Returns the saved table, nil if the file does not exist, or false if it exists but is unreadable.
local function ReadInfo(path)
    if (not FileExists(path)) then return nil end
    local chunk = loadfile(path)
    if (chunk == nil) then return false end
    local ok, data = pcall(chunk)
    if (ok and type(data) == 'table') then return data end
    return false
end

local function LoadInfo()
    local data = ReadInfo(infoFile)
    if (data == nil or data == false) then
        -- main file missing or damaged: fall back to the backup from the previous save
        local backup = ReadInfo(infoFile .. '.bak')
        if (type(backup) == 'table') then data = backup end
    end
    if (data == false) then
        infoLoadFailed = true
        print(chat.header('InfoExporter'):append(chat.message('char_info.lua could not be read; saving is paused so it is not overwritten.')))
        return
    end
    infoLoadFailed = false
    if (type(data) == 'table') then infoData = data end
end

-- Writes to a temp file first, then swaps it in, keeping the previous save as char_info.lua.bak.
local function SaveInfo()
    if (infoLoadFailed) then return end
    ashita.fs.create_dir(infoDir)

    local tmp = infoFile .. '.tmp'
    local f = io.open(tmp, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(infoData))
    f:close()

    if (FileExists(infoFile)) then
        os.remove(infoFile .. '.bak')
        os.rename(infoFile, infoFile .. '.bak')
    end
    os.rename(tmp, infoFile)
end

local function ToHex(s)
    return (s:gsub('.', function(c) return string.format('%02X', c:byte()) end))
end

-- Saves the captured currencies into this character's entry in char_info.lua.
function info.SaveCurrencies()
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end

    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.currencies = d.currencies or {}
    d.currencyRaw = d.currencyRaw or {}
    for key, vals in pairs(currencyCache) do d.currencies[key] = vals end
    for key, hex in pairs(currencyRaw) do d.currencyRaw[key] = hex end
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
end

-- packet_in handler: the server only sends 0x113 / 0x118 when the Currencies menus are opened.
local function OnCurrencyPacket(e)
    local def = CurrencyPackets[e.id]
    if (def == nil or type(e.data) ~= 'string') then return end

    CheckCharacter()
    local ok, err = pcall(function()
        local vals = {}
        for _, f in ipairs(def.layout) do
            local v = struct.unpack(f[2], e.data, f[1] + 1)
            vals[f[3]] = v
        end
        currencyCache[def.key] = vals
        currencyRaw[def.key] = ToHex(e.data)
        info.SaveCurrencies()
    end)
    if (not ok) then
        print(chat.header('InfoExporter'):append(chat.message('Currency capture failed: ' .. tostring(err))))
    end
end

-- /info dump : prints the saved raw currency packets in chat so the layout can be checked.
function info.DumpCurrencies()
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    LoadInfo()
    local d = infoData[name]
    local raw = d and d.currencyRaw
    if (raw == nil or (raw.c1 == nil and raw.c2 == nil)) then
        print(chat.header('InfoExporter'):append(chat.message('No currency packets captured yet. Open Main Menu > Status > Currencies and Currencies 2.')))
        return
    end
    for _, key in ipairs({ 'c1', 'c2' }) do
        if (raw[key]) then
            print(chat.header('InfoExporter'):append(chat.message(key .. ' (' .. (#raw[key] / 2) .. ' bytes):')))
            for i = 1, #raw[key], 64 do
                print(raw[key]:sub(i, i + 63))
            end
        end
    end
end

-- /info find <number> : searches the saved raw currency packets for a value you can see in the
-- Status > Currencies menu (e.g. your Imperial Standing) and prints the matching byte offsets,
-- so the layout table can be filled in with the right offset.
function info.FindCurrencyValue(n)
    n = tonumber(n)
    if (n == nil) then
        print(chat.header('InfoExporter'):append(chat.message('Usage: /info find <number>')))
        return
    end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    LoadInfo()
    local d = infoData[name]
    local raw = d and d.currencyRaw
    if (raw == nil) then
        print(chat.header('InfoExporter'):append(chat.message('No currency packets captured yet. Open Status > Currencies and Currencies 2 first.')))
        return
    end
    local found = 0
    for _, key in ipairs({ 'c1', 'c2' }) do
        local hex = raw[key]
        if (hex) then
            local bytes = {}
            for i = 1, #hex, 2 do bytes[#bytes + 1] = tonumber(hex:sub(i, i + 1), 16) end
            for off = 0, #bytes - 2 do
                local u16 = bytes[off + 1] + bytes[off + 2] * 256
                if (u16 == n) then
                    found = found + 1
                    print(chat.header('InfoExporter'):append(chat.message(string.format('%s: 0x%02X as uint16', key, off))))
                end
                if (off <= #bytes - 4) then
                    local i32 = bytes[off + 1] + bytes[off + 2] * 256 + bytes[off + 3] * 65536 + bytes[off + 4] * 16777216
                    if (i32 == n) then
                        found = found + 1
                        print(chat.header('InfoExporter'):append(chat.message(string.format('%s: 0x%02X as int32', key, off))))
                    end
                end
            end
        end
    end
    if (found == 0) then
        print(chat.header('InfoExporter'):append(chat.message('Value ' .. n .. ' not found. Re-open Status > Currencies on this character and try again.')))
    end
end

-- ===== /checkparam capture =====
-- The server answers /checkparam <me> with chat lines (Accuracy, Evasion, etc.). While a short
-- capture window is open, the non-chat lines that arrive are collected, cleaned and saved for
-- the current character, then shown on the Status tab exactly as the game printed them.
local captureUntil = 0
local captureLines = {}
local captureHide = false -- true while a periodic refresh capture is running: its lines are hidden from chat
-- Player chat modes (say, shout, tell, party, linkshell, yell and their outgoing versions) are skipped.
local ChatModes = { [1]=true,[2]=true,[3]=true,[4]=true,[5]=true,[9]=true,[10]=true,[11]=true,[12]=true,[13]=true,[15]=true,[27]=true,[28]=true }
-- Labels (lowercase) from /checkparam that are not captured or shown.
local CheckparamSkip = { ['defense'] = true, ['average item level'] = true }

local function CleanLine(s)
    s = s:gsub('[\30\31].', '')      -- color codes
    s = s:gsub('\127.', '')          -- end-of-line marker the game adds (this was the stray trailing "1")
    s = s:gsub('[^\32-\126]', '')    -- anything that isn't plain printable text
    s = s:gsub('^%s+', '')
    s = s:gsub('%s+$', '')
    return s
end

function info.FinishCheckparam()
    if (#captureLines == 0) then return end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end

    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.checkparam = { lines = captureLines, updated = os.time() }
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
end

local function BeginCapture(sendCommand, hideLines)
    if (os.clock() < captureUntil) then return end -- already capturing
    captureLines = {}
    captureHide = (hideLines == true)
    captureUntil = os.clock() + 2
    info.FinishCheckparam:once(2.2)
    if (sendCommand) then
        AshitaCore:GetChatManager():QueueCommand(-1, '/checkparam <me>')
    end
end

local function OnCheckparamText(e)
    if (os.clock() >= captureUntil) then return end
    if (ChatModes[(e.mode or 0) % 256]) then return end
    local line = CleanLine(tostring(e.message or ''))
    line = line:gsub('%.$', '') -- the game ends these lines with a period

    -- /checkparam prints lines like "Primary Accuracy: 96 / Primary Attack: 120."
    -- Split on "/" and keep only "Label: number" pieces, so battle messages etc. are ignored.
    local matchedAny = false
    for seg in line:gmatch('[^/]+') do
        seg = seg:gsub('^%s+', '')
        seg = seg:gsub('%s+$', '')
        local label = seg:match('^([^:]+):')
        if (label ~= nil) then label = label:gsub('%s+$', ''):lower() end
        if (seg:match('^[%a%s\']+:%s*%-?%d')) then
            matchedAny = true
            if (not CheckparamSkip[label] and #captureLines < 30) then
                captureLines[#captureLines + 1] = seg
            end
        end
    end

    -- The "<CharacterName>:" header line that /checkparam prints before the stats.
    local isHeader = false
    do
        local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
        local bare = CleanLine(tostring(e.message or '')):gsub('%.$', '')
        if (nm ~= nil and nm ~= '' and bare:lower() == (nm .. ':'):lower()) then isHeader = true end
    end

    -- When hiding is on, the /checkparam lines are kept out of chat (they are still captured).
    if ((matchedAny or isHeader) and captureHide) then
        e.blocked = true
    end
end

-- ===== end /checkparam capture =====

-- ===== Reputation (fame) capture =====
-- The client never stores fame as a number; the only way to read it is the fame-checker NPC in
-- each city, whose dialogue changes with your level. This watches chat while you talk to them
-- and records the level that matches what they said.
local FameRegions = {
    sandoria = 'San d\'Oria', bastok = 'Bastok', windurst = 'Windurst',
    jeuno = 'Jeuno', norg = 'Norg (Tenshodo)',
}
local FameOrder = { 'sandoria', 'bastok', 'windurst', 'jeuno', 'norg' }

-- Fame-checker NPC names (lowercase) -> region. NPC chat lines start with "Name : text".
local FameNPCs = {
    ['namonutice'] = 'sandoria', ['flaco'] = 'bastok', ['zabirego-hajigo'] = 'windurst',
    ['mendi'] = 'jeuno', ['vaultimand'] = 'norg',
}

-- { region, level, lowercase fragment of what the NPC says, safe to use without knowing who is speaking }
-- Fragments avoid the player name. A false in the last column means the same wording is shared with
-- another NPC, so it only counts when the speaker's name is on the line.
local FameLines = {
    -- San d'Oria (Namonutice)
    { 'sandoria', 1, 'expect me to learn the name of every recruit', true },
    { 'sandoria', 2, 'then again, maybe not', true },
    { 'sandoria', 3, 'that is a name i often hear', true },
    { 'sandoria', 4, 'you have become well known in these parts', false },
    { 'sandoria', 5, 'of you no ill is spoken', true },
    { 'sandoria', 6, 'reputation sparkles', true },
    { 'sandoria', 7, 'practically all of the kingdom has heard of you', true },
    { 'sandoria', 8, 'every infant in his cradle knows your name', true },
    { 'sandoria', 9, 'the people of san d\'oria, i humbly ask you', true },
    -- Bastok (Flaco)
    { 'bastok', 1, 'some kind of snail', true },
    { 'bastok', 2, 'sounds familiar', false },
    { 'bastok', 3, 'the people of bastok will come to recognize your efforts', true },
    { 'bastok', 4, 'quite a few people are talking about the things', true },
    { 'bastok', 5, 'a lot of people know', false },
    { 'bastok', 6, 'everyone in this country knows your name', true },
    { 'bastok', 7, 'very proud to have someone like you', true },
    { 'bastok', 8, 'a hero to the people of bastok', true },
    { 'bastok', 9, 'since you started off here in bastok', true },
    -- Windurst (Zabirego-Hajigo)
    { 'windurst', 1, 'try doing some missions for windurst', true },
    { 'windurst', 2, 'was that the name of the', true },
    { 'windurst', 3, 'that people are starting to talk about', true },
    { 'windurst', 4, 'heard some guys talking about you', true },
    { 'windurst', 5, 'aren\'t many windurstians who don\'t know that name', true },
    { 'windurst', 6, 'bards in the land are singing', true },
    { 'windurst', 7, 'tales of your feats', true },
    { 'windurst', 8, 'a day doesn\'t go by when i fail to hear a tale', true },
    { 'windurst', 9, 'hero of windurst in my presence', true },
    -- Jeuno (Mendi). Level 4 has no known distinctive wording, so it can't be detected.
    { 'jeuno', 1, 'you call yourself', true },
    { 'jeuno', 1, 'few in this town have heard of you', true },
    { 'jeuno', 2, 'travelers in a tavern', true },
    { 'jeuno', 3, 'you have become well known in these parts', false },
    { 'jeuno', 5, 'a good deal of people here in jeuno', true },
    { 'jeuno', 6, 'growing reputation precedes you', true },
    { 'jeuno', 7, 'literally everyone in jeuno knows your name', true },
    { 'jeuno', 8, 'saintlike service to jeuno', true },
    { 'jeuno', 9, 'emerged as a hero to the people of jeuno', true },
    -- Norg / Tenshodo (Vaultimand)
    { 'norg', 1, 'never heard of ya', true },
    { 'norg', 2, 'mighta hearda somebody', true },
    { 'norg', 3, 'wait a minute, i reme', true },
    { 'norg', 4, 'measly insect', true },
    { 'norg', 5, 'me mateys', true },
    { 'norg', 6, 'hardly a soul in norg', true },
}

-- Returns region, level for a cleaned, lowercased chat line, or nil.
local function MatchFame(lower)
    local speaker = lower:match('^%s*([^:]-)%s*:')
    local region = speaker and FameNPCs[speaker] or nil

    for _, f in ipairs(FameLines) do
        local allowed
        if (region ~= nil) then
            allowed = (f[1] == region)  -- speaker known: only that city's lines count
        else
            allowed = f[4]              -- speaker unknown: only wording that is unique to one city
        end
        if (allowed and lower:find(f[3], 1, true)) then
            return f[1], f[2]
        end
    end
    return nil
end

function info.SaveFame(region, level)
    CheckCharacter()
    if (fameSeen[region] == level) then return end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end

    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.fame = d.fame or {}
    d.fame[region] = { level = level, updated = os.time() }
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
    fameSeen[region] = level
end

local function OnFameText(e)
    if (ChatModes[(e.mode or 0) % 256]) then return end
    local line = CleanLine(tostring(e.message or ''))
    if (line == '') then return end
    local region, level = MatchFame(line:lower())
    if (region ~= nil) then
        pcall(info.SaveFame, region, level)
    end
end
-- ===== end reputation capture =====

local unpackFn = table.unpack or unpack

-- Items counted from your bags and added onto the matching stored currency.
-- Item IDs are from memory (Beastmen's Seal = 1126, Kindred's Seal = 1127); verify on first run.
local BagCurrencyItems = {
    [1126] = 'Beastmen\'s Seals',
    [1127] = 'Kindred\'s Seals',
}

-- Current gil: it sits in slot 0 of the inventory container. Returns nil if unavailable.
local function GetGil()
    local it = AshitaCore:GetMemoryManager():GetInventory():GetContainerItem(0, 0)
    if (it ~= nil and type(it.Count) == 'number') then return it.Count end
    return nil
end

-- Scans every bag the client exposes and returns { [currency label] = count }.
local function CountBagCurrencies()
    local inv = AshitaCore:GetMemoryManager():GetInventory()
    local found = {}
    for container = 0, 12 do
        if (container ~= 3) then -- skip the temporary container
            local max = inv:GetContainerCountMax(container)
            for slot = 0, max do
                local it = inv:GetContainerItem(container, slot)
                if (it ~= nil) then
                    local label = BagCurrencyItems[it.Id]
                    if (label ~= nil) then
                        found[label] = (found[label] or 0) + (it.Count or 0)
                    end
                end
            end
        end
    end
    return found
end

-- Calls the first working method from `names` on obj (with any extra args) and returns its
-- numeric result, or 0 if none work. A wrong method name never throws.
local function SafeCall(obj, names, ...)
    if (obj == nil) then return 0 end
    local args = { ... }
    for _, n in ipairs(names) do
        local ok, v = pcall(function()
            local m = obj[n]
            if (type(m) == 'function') then return m(obj, unpackFn(args)) end
            return nil
        end)
        if (ok and type(v) == 'number') then return v end
    end
    return 0
end

-- Reads a value from an Ashita skill object, trying each candidate name as a
-- method first and then as a plain field. Returns 0 if none work, so a wrong
-- name never throws and unloads the addon.
local function SkillField(obj, names)
    if (obj == nil) then return 0 end
    for _, n in ipairs(names) do
        local ok, v = pcall(function()
            local m = obj[n]
            if (type(m) == 'function') then return m(obj) end
            return m
        end)
        if (ok and v ~= nil) then
            if (type(v) == 'boolean') then return v and 1 or 0 end
            if (type(v) == 'number') then return v end
        end
    end
    return 0
end

-- ===== Warps =====
-- Gate crystals (obtained by examining the Telepoint once). The game gives addons no reliable way
-- to read these, so they are marked by hand: /crystal <name> toggles one, e.g. /crystal altep.
local GateCrystals = {
    { key = 'holla', level = 36,   label = 'Teleport-Holla',   tip = 'Examine the Telepoint in La Theine Plateau (K-8) once to get the Holla gate crystal.' },
    { key = 'dem', level = 36,     label = 'Teleport-Dem',     tip = 'Examine the Telepoint in Konschtat Highlands (I-7) once to get the Dem gate crystal.' },
    { key = 'mea', level = 36,     label = 'Teleport-Mea',     tip = 'Examine the Telepoint in Tahrongi Canyon (I-5) once to get the Mea gate crystal.' },
    { key = 'altep', level = 38,   label = 'Teleport-Altep',  tip = 'Examine the Telepoint in Eastern Altepa Desert (G-6) once to get the Altepa gate crystal.' },
    { key = 'yhoat', level = 38,   label = 'Teleport-Yhoat', tip = 'Examine the Telepoint in Yhoator Jungle (F-9) once to get the Yhoator gate crystal.' },
    { key = 'vahzl', level = 42,   label = 'Teleport-Vahzl',   tip = 'Examine the Telepoint in Xarcabard (H-8) once to get the Vahzl gate crystal.' },
}

-- Outpost warps. The game gives addons no way to read which supply runs are done, so these are
-- marked by hand: /outpost <region> toggles one. Region zones are from the BG wiki outpost list.
local OutpostRegions = {
    { key = 'aragoneu',    region = 'Aragoneu',               zone = 'Meriphataud Mountains', level = '25 (Jeuno 15)' },
    { key = 'derfland',    region = 'Derfland',               zone = 'Pashhow Marshlands', level = '25 (Jeuno 15)' },
    { key = 'elshimolow',  region = 'Elshimo Lowlands',       zone = 'Yuhtunga Jungle', level = '35 (Jeuno 25)' },
    { key = 'elshimoup',   region = 'Elshimo Uplands',        zone = 'Yhoator Jungle', level = '45 (Jeuno 35)' },
    { key = 'fauregandi',  region = 'Fauregandi',             zone = 'Beaucedine Glacier', level = '35 (Jeuno 35)' },
    { key = 'gustaberg',   region = 'Gustaberg',              zone = 'North Gustaberg', level = '20 (Jeuno 10)' },
    { key = 'kolshushu',   region = 'Kolshushu',              zone = 'Buburimu Peninsula', level = '20 (Jeuno 10)' },
    { key = 'kuzotz',      region = 'Kuzotz',                 zone = 'Eastern Altepa Desert', level = '40 (Jeuno 30)' },
    { key = 'litelor',     region = 'Li\'Telor',              zone = 'The Sanctuary of Zi\'Tah', level = '35 (Jeuno 25)' },
    { key = 'norvallen',   region = 'Norvallen',              zone = 'Jugner Forest', level = '25 (Jeuno 15)' },
    { key = 'qufim',       region = 'Qufim',                  zone = 'Qufim Island', level = '25 (Jeuno 15)' },
    { key = 'ronfaure',    region = 'Ronfaure',               zone = 'West Ronfaure', level = '20 (Jeuno 10)' },
    { key = 'sarutabaruta',region = 'Sarutabaruta',           zone = 'West Sarutabaruta', level = '20 (Jeuno 10)' },
    { key = 'tavnazian',   region = 'Tavnazian Archipelago',  zone = 'Lufaise Meadows', level = '30 (Jeuno 30)',
      tip = 'The supply run needs Promathia Mission 3-5 completed. Warping from Jeuno also needs the Sheltering Doubt quest.' },
    { key = 'valdeaunia',  region = 'Valdeaunia',             zone = 'Xarcabard', level = '40 (Jeuno 40)' },
    { key = 'vollbow',     region = 'Vollbow',                zone = 'Cape Teriggan', level = '65 (Jeuno 50)' },
    { key = 'zulkheim',    region = 'Zulkheim',               zone = 'Valkurm Dunes', level = '20 (Jeuno 10)' },
}

-- /crystal <name> : toggles whether you have that gate crystal (teleport) unlocked.
function info.ToggleCrystal(words)
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    local want = table.concat(words or {}, ''):lower():gsub('[^%a]', '')
    if (want == 'all') then
        LoadInfo()
        local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
        d.warps = d.warps or {}
        for _, c in ipairs(GateCrystals) do d.warps[c.key] = true end
        infoData[name] = d
        infoSelected = infoSelected or name
        SaveInfo()
        print(chat.header('InfoExporter'):append(chat.message('All teleports marked Yes.')))
        return
    end
    local aliases = { altepa = 'altep', yhoator = 'yhoat' }
    want = aliases[want] or want
    local match
    for _, c in ipairs(GateCrystals) do
        if (want ~= '' and c.key == want) then match = c end
    end
    if (match == nil) then
        print(chat.header('InfoExporter'):append(chat.message('Usage: /crystal <holla|dem|mea|altep|yhoat|vahzl|all>')))
        return
    end
    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.warps = d.warps or {}
    d.warps[match.key] = (not d.warps[match.key]) or nil
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
    print(chat.header('InfoExporter'):append(chat.message(match.label .. ': ' .. (d.warps[match.key] and 'Yes' or 'No'))))
end

-- /outpost <region> : toggles whether you have that outpost warp unlocked.
function info.ToggleOutpost(words)
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    local want = table.concat(words or {}, ''):lower():gsub('[^%a]', '')
    if (want == 'all') then
        LoadInfo()
        local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
        d.outposts = d.outposts or {}
        for _, o in ipairs(OutpostRegions) do d.outposts[o.key] = true end
        infoData[name] = d
        infoSelected = infoSelected or name
        SaveInfo()
        print(chat.header('InfoExporter'):append(chat.message('All outpost warps marked Yes.')))
        return
    end
    local match, count = nil, 0
    for _, o in ipairs(OutpostRegions) do
        local full = o.region:lower():gsub('[^%a]', '')
        if (want ~= '' and (full == want or full:sub(1, #want) == want or o.key == want)) then
            match = match or o
            count = count + 1
            if (full == want or o.key == want) then match, count = o, 1; break end
        end
    end
    if (match == nil or count > 1) then
        print(chat.header('InfoExporter'):append(chat.message('Usage: /outpost <region>   e.g. /outpost ronfaure, /outpost elshimo lowlands')))
        return
    end
    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.outposts = d.outposts or {}
    d.outposts[match.key] = (not d.outposts[match.key]) or nil
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
    print(chat.header('InfoExporter'):append(chat.message(match.region .. ' outpost warp: ' .. (d.outposts[match.key] and 'Yes' or 'No'))))
end

function info.CollectInfo()
    CheckCharacter()
    local mem = AshitaCore:GetMemoryManager()
    local player = mem:GetPlayer()
    local name = mem:GetParty():GetMemberName(0)
    if (name == nil or name == '' or player:GetMainJobLevel() == 0) then return end

    local d = { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }

    for id in pairs(JobNames) do d.jobs[id] = player:GetJobLevel(id) end

    -- Status snapshot (stats include whatever gear/buffs are active right now).
    local st = {
        hp = SafeCall(player, { 'GetHPMax' }),
        mp = SafeCall(player, { 'GetMPMax' }),
        mainjob = SafeCall(player, { 'GetMainJob' }),
        mainlvl = SafeCall(player, { 'GetMainJobLevel' }),
        subjob = SafeCall(player, { 'GetSubJob' }),
        sublvl = SafeCall(player, { 'GetSubJobLevel' }),
        atk = SafeCall(player, { 'GetAttack' }),
        def = SafeCall(player, { 'GetDefense' }),
        exp = SafeCall(player, { 'GetExpCurrent' }),
        expmax = SafeCall(player, { 'GetExpNeeded' }),
        stats = {}, mods = {}, resist = {},
    }
    for i = 0, 6 do
        st.stats[i + 1] = SafeCall(player, { 'GetStat' }, i)
        st.mods[i + 1] = SafeCall(player, { 'GetStatsModifiers', 'GetStatModifier', 'GetStatMod' }, i)
    end
    for i = 0, 7 do
        st.resist[i + 1] = SafeCall(player, { 'GetResist' }, i)
    end
    d.status = st

    -- Home nation, rank (1-10) and rank points. Method names are from memory; see SafeCall.
    d.rank = {
        nation = SafeCall(player, { 'GetNation' }),
        rank = SafeCall(player, { 'GetRank' }),
        points = SafeCall(player, { 'GetRankPoints' }),
    }

    local okBags, bags = pcall(CountBagCurrencies)
    if (okBags) then d.bagSeals = bags end

    local okGil, gil = pcall(GetGil)
    if (okGil and type(gil) == 'number') then d.gil = gil end

    for id in pairs(CombatSkills) do
        local s = player:GetCombatSkill(id)
        d.combat[id] = { SkillField(s, { 'GetSkill', 'Skill' }), SkillField(s, { 'GetCapped', 'IsCapped', 'Capped' }) }
    end
    for id in pairs(MagicSkills) do
        local s = player:GetCombatSkill(id)
        d.magic[id] = { SkillField(s, { 'GetSkill', 'Skill' }), SkillField(s, { 'GetCapped', 'IsCapped', 'Capped' }) }
    end
    for id in pairs(CraftSkills) do
        local s = player:GetCraftSkill(id - 48)
        d.crafts[id] = { SkillField(s, { 'GetSkill', 'Skill' }), SkillField(s, { 'GetRank', 'Rank' }), SkillField(s, { 'GetCapped', 'IsCapped', 'Capped' }) }
    end

    LoadInfo() -- merge with other characters saved by other sessions

    -- Currencies only arrive via packets, so carry over whatever was saved/captured before.
    local prev = infoData[name]

    -- If the client returned empty status data (e.g. mid-zone), keep the last good snapshot.
    if (d.status.hp == 0 and prev and prev.status) then
        d.status = prev.status
    end

    -- If the bag scan failed this time, keep the last saved counts.
    if (d.bagSeals == nil and prev) then d.bagSeals = prev.bagSeals end
    if (d.gil == nil and prev) then d.gil = prev.gil end

    -- /checkparam output arrives asynchronously after this runs, so carry the last saved copy over.
    if (prev) then d.checkparam = prev.checkparam end

    -- Reputation is only learned from fame-checker NPC dialogue, so carry the saved levels over.
    if (prev) then d.fame = prev.fame end

    -- Reset timers (/testyourmite etc.) are only set by their commands, so always carry them over.
    if (prev) then d.resets = prev.resets end

    -- Outpost warps are marked by hand, so always carry them over.
    if (prev) then d.outposts = prev.outposts end

    -- Gate crystals are marked by hand, so always carry them over.
    if (prev) then d.warps = prev.warps end

    -- A rank of 0 means the lookup returned nothing, so keep the last good value.
    if (d.rank.rank == 0 and prev and prev.rank) then d.rank = prev.rank end

    d.currencies = {}
    d.currencyRaw = {}
    for _, key in ipairs({ 'c1', 'c2' }) do
        d.currencies[key] = currencyCache[key] or (prev and prev.currencies and prev.currencies[key]) or nil
        d.currencyRaw[key] = currencyRaw[key] or (prev and prev.currencyRaw and prev.currencyRaw[key]) or nil
    end

    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
end

local function DrawSkillTable(id, names, data, isCraft)
    if (imgui.BeginTable(id, isCraft and 4 or 3, ImGuiTableFlags_RowBg)) then
        imgui.TableSetupColumn('Skill')
        imgui.TableSetupColumn('Level')
        if (isCraft) then imgui.TableSetupColumn('Rank') end
        imgui.TableSetupColumn('Maxed')
        imgui.TableHeadersRow()

        for _, sid in ipairs(SortedKeys(names)) do
            local e = data and data[sid]
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0)
            imgui.Text(names[sid])
            imgui.TableSetColumnIndex(1)
            imgui.Text(e and tostring(e[1]) or '-')
            if (isCraft) then
                imgui.TableSetColumnIndex(2)
                imgui.Text(e and CraftRanks[e[2]] or '-')
            end

            -- Capped flag is the last saved value: index 2 for combat/magic, 3 for crafts.
            imgui.TableSetColumnIndex(isCraft and 3 or 2)
            if (e == nil) then
                imgui.Text('-')
            elseif ((e[isCraft and 3 or 2] or 0) ~= 0) then
                imgui.TextColored({ 0.4, 1.0, 0.4, 1.0 }, 'Yes')
            else
                imgui.Text('No')
            end
        end
        imgui.EndTable()
    end
end

local StatNames = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' }
local ResistNames = { 'Fire', 'Ice', 'Wind', 'Earth', 'Lightning', 'Water', 'Light', 'Dark' }

local function StatRow(label, value)
    imgui.TableNextRow()
    imgui.TableSetColumnIndex(0); imgui.Text(label)
    imgui.TableSetColumnIndex(1); imgui.Text(value)
end

local function DrawStatus(d)
    local s = d.status
    if (s == nil) then
        imgui.TextDisabled('No data yet. Run /info on this character.')
        return
    end

    local job = (JobNames[s.mainjob] or '?') .. ' ' .. tostring(s.mainlvl or 0)
    if ((s.subjob or 0) > 0) then
        job = job .. ' / ' .. (JobNames[s.subjob] or '?') .. ' ' .. tostring(s.sublvl or 0)
    end
    imgui.Text(job)
    if ((s.expmax or 0) > 0) then
        imgui.SameLine()
        imgui.Text('   EXP ' .. tostring(s.exp or 0) .. '/' .. tostring(s.expmax) .. '  TNL ' .. tostring(s.expmax - (s.exp or 0)))
    end
    imgui.Separator()

    -- /checkparam <me> details (accuracy, evasion, etc.), shown to the right of the stats.
    local params = {}
    local cp = d.checkparam
    if (cp ~= nil and cp.lines ~= nil) then
        for _, line in ipairs(cp.lines) do
            local label, value = line:match('^(.-)%s*:%s*(.+)$')
            if (not (label ~= nil and CheckparamSkip[label:lower()])) then
                params[#params + 1] = { label = label, value = value, line = line }
            end
        end
    end

    if (imgui.BeginTable('statuslayout', (#params > 0) and 2 or 1)) then
    imgui.TableNextRow()
    imgui.TableSetColumnIndex(0)
    if (imgui.BeginTable('status', 2, ImGuiTableFlags_RowBg)) then
        StatRow('HP', tostring(s.hp or 0))
        StatRow('MP', tostring(s.mp or 0))
        for i, n in ipairs(StatNames) do
            local base = (s.stats and s.stats[i]) or 0
            local mod = (s.mods and s.mods[i]) or 0
            local txt = tostring(base)
            if (mod ~= 0) then
                txt = txt .. (mod > 0 and ' +' or ' ') .. tostring(mod)
            end
            StatRow(n, txt)
        end
        StatRow('Attack', tostring(s.atk or 0))
        StatRow('Defense', tostring(s.def or 0))
        imgui.EndTable()
    end

    if (#params > 0) then
        imgui.TableSetColumnIndex(1)
        if (imgui.BeginTable('checkparam', 2, ImGuiTableFlags_RowBg)) then
            for _, p in ipairs(params) do
                if (p.label ~= nil and p.label ~= '' and p.value ~= nil) then
                    StatRow(p.label, p.value)
                else
                    StatRow(p.line, '')
                end
            end
            imgui.EndTable()
        end
    end
    imgui.EndTable()
    end

    imgui.Spacing()
    imgui.Text('Resistances')
    imgui.Separator()
    if (imgui.BeginTable('resist', 2, ImGuiTableFlags_RowBg)) then
        for i, n in ipairs(ResistNames) do
            StatRow(n, tostring((s.resist and s.resist[i]) or 0))
        end
        imgui.EndTable()
    end
end

-- Draws one currency table, listing only values that are not 0. Returns how many rows were shown.
local function FormatNumber(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub('(%d%d%d)', '%1,'):reverse()
    return (out:gsub('^,', ''))
end

local function DrawCurrencyTable(id, layout, values, extra, gil)
    local shown = 0
    if (imgui.BeginTable(id, 2, ImGuiTableFlags_RowBg)) then
        for _, f in ipairs(layout) do
            local stored = values and values[f[3]] or 0
            local inBags = extra and extra[f[3]] or 0
            local v = stored + inBags
            if (v ~= 0) then
                imgui.TableNextRow()
                imgui.TableSetColumnIndex(0); imgui.Text(f[3])
                imgui.TableSetColumnIndex(1)
                if (inBags ~= 0) then
                    imgui.Text(tostring(v) .. '  (' .. tostring(stored) .. ' stored + ' .. tostring(inBags) .. ' in bags)')
                else
                    imgui.Text(tostring(v))
                end
                shown = shown + 1
            end
        end
        if (gil ~= nil) then
            StatRow('Gil', FormatNumber(gil))
        end
        imgui.EndTable()
    end
    return shown
end

local function DrawCurrencies(d)
    local cur = d.currencies or {}
    local raw = d.currencyRaw or {}

    local bags = d.bagSeals or {}

    -- Currencies 1 and Currencies 2 are shown together in one list, gil last.
    local layout, values = {}, {}
    for _, f in ipairs(Currencies1) do layout[#layout + 1] = f end
    for _, f in ipairs(Currencies2) do layout[#layout + 1] = f end
    for _, key in ipairs({ 'c1', 'c2' }) do
        for label, v in pairs(cur[key] or {}) do values[label] = v end
    end
    -- Re-decode from the saved raw packets so newly added layout entries show immediately,
    -- without having to reopen the Currencies menu in game.
    local layouts = { c1 = Currencies1, c2 = Currencies2 }
    for key, lay in pairs(layouts) do
        local hex = raw[key]
        if (hex) then
            pcall(function()
                local bin = hex:gsub('%x%x', function(h) return string.char(tonumber(h, 16)) end)
                for _, f in ipairs(lay) do
                    local v = struct.unpack(f[2], bin, f[1] + 1)
                    if (v ~= nil) then values[f[3]] = v end
                end
            end)
        end
    end

    local hasData = (raw.c1 ~= nil or raw.c2 ~= nil or next(bags) ~= nil)
    if (not hasData) then
        imgui.TextDisabled('No data yet. Open Main Menu > Status > Currencies and Currencies 2 on this character.')
    else
        if (raw.c1 == nil) then
            imgui.TextDisabled('Currencies menu not opened yet: showing bag items only.')
        end
    end

    local shown = DrawCurrencyTable('cur', layout, values, bags, d.gil)
    if (hasData and shown == 0) then
        imgui.TextDisabled('Every currency is 0.')
    end

end

local NationNames = { [0] = 'San d\'Oria', [1] = 'Bastok', [2] = 'Windurst' }

local function DrawRank(d)
    local r = d.rank
    if (r == nil or (r.rank or 0) == 0) then
        imgui.TextDisabled('No rank data yet. Run /info on this character.')
    elseif (imgui.BeginTable('rank', 2, ImGuiTableFlags_RowBg)) then
        StatRow('Nation', NationNames[r.nation] or ('Unknown (' .. tostring(r.nation) .. ')'))
        StatRow('Rank', tostring(r.rank))
        StatRow('Rank points', tostring(r.points or 0))
        imgui.EndTable()
    end

    imgui.Spacing()
    imgui.Text('Reputation')
    imgui.Separator()
    local fame = d.fame or {}
    if (imgui.BeginTable('fame', 2, ImGuiTableFlags_RowBg)) then
        for _, key in ipairs(FameOrder) do
            local f = fame[key]
            StatRow(FameRegions[key], f and ('Level ' .. tostring(f.level)) or '-')
        end
        imgui.EndTable()
    end
    if (next(fame) == nil) then
        imgui.TextDisabled('Talk to each city\'s reputation NPC to record it:')
        imgui.TextDisabled('Namonutice, Flaco, Zabirego-Hajigo, Mendi, Vaultimand')
    end
end

local function DrawYesNo(v)
    if (v == true) then
        imgui.TextColored({ 0.4, 1.0, 0.4, 1.0 }, 'Yes')
    elseif (v == false) then
        imgui.Text('No')
    else
        imgui.TextDisabled('?')
    end
end

local function DrawWarps(d)
    local warps = d.warps or {}
    if (imgui.BeginTable('warps', 3, ImGuiTableFlags_RowBg)) then
        imgui.TableSetupColumn('Name')
        imgui.TableSetupColumn('Level')
        imgui.TableSetupColumn('Available')
        imgui.TableHeadersRow()
        for _, c in ipairs(GateCrystals) do
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0)
            -- A Selectable that spans every column makes the whole row hoverable for the tooltip.
            imgui.Selectable(c.label, false, ImGuiSelectableFlags_SpanAllColumns or 2)
            if (c.tip and imgui.IsItemHovered()) then imgui.SetTooltip(c.tip) end
            imgui.TableSetColumnIndex(1); imgui.Text(tostring(c.level))
            imgui.TableSetColumnIndex(2); DrawYesNo(warps[c.key] == true)
        end
        imgui.EndTable()
    end

    imgui.Spacing()
    imgui.Text('Outpost Warps')
    imgui.Separator()
    local outposts = d.outposts or {}
    if (imgui.BeginTable('outposts', 4, ImGuiTableFlags_RowBg)) then
        imgui.TableSetupColumn('Region')
        imgui.TableSetupColumn('Zone')
        imgui.TableSetupColumn('Level')
        imgui.TableSetupColumn('Available')
        imgui.TableHeadersRow()
        for _, o in ipairs(OutpostRegions) do
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0)
            if (o.tip) then
                imgui.Selectable(o.region, false, ImGuiSelectableFlags_SpanAllColumns or 2)
                if (imgui.IsItemHovered()) then imgui.SetTooltip(o.tip) end
            else
                imgui.Text(o.region)
            end
            imgui.TableSetColumnIndex(1); imgui.Text(o.zone)
            imgui.TableSetColumnIndex(2); imgui.Text(o.level or '-')
            imgui.TableSetColumnIndex(3); DrawYesNo(outposts[o.key] == true)
        end
        imgui.EndTable()
    end
end

local function DrawResets(d)
    local resets = d.resets or {}
    local rows = 0
    if (imgui.BeginTable('resets', 2, ImGuiTableFlags_RowBg)) then
        imgui.TableSetupColumn('Event')
        imgui.TableSetupColumn('Available')
        imgui.TableHeadersRow()
        for _, key in ipairs(ResetOrder) do
            local ts = resets[key]
            local def = ResetEvents[key]
            if (ts ~= nil and def ~= nil) then
                rows = rows + 1
                local stamp = os.date('%m/%d/%Y %I:%M%p', ts):gsub(' 0(%d:)', ' %1')
                local availableAt = ResetAvailableAt(def, ts)
                local ready = os.time() >= availableAt
                imgui.TableNextRow()
                imgui.TableSetColumnIndex(0); imgui.Text(def.label .. ' - ' .. stamp)
                imgui.TableSetColumnIndex(1)
                if (ready) then
                    imgui.TextColored({ 0.4, 1.0, 0.4, 1.0 }, 'Yes')
                else
                    imgui.Text('No')
                end
            end
        end
        imgui.EndTable()
    end
    if (rows == 0) then
        imgui.TextDisabled('Nothing recorded yet. Type /testyourmite, /pullingthestrings, /pullingtheplug, /eco or /highwind when you do one.')
    end
end

-- Records the time an event was done for the current character.
-- /<command> reset : removes the entry from the Resets tab for the current character.
function info.ClearReset(key)
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    LoadInfo()
    local d = infoData[name]
    local def = ResetEvents[key]
    if (d == nil or d.resets == nil or d.resets[key] == nil) then
        print(chat.header('InfoExporter'):append(chat.message(def.label .. ' has no entry to clear.')))
        return
    end
    d.resets[key] = nil
    SaveInfo()
    print(chat.header('InfoExporter'):append(chat.message(def.label .. ' entry cleared.')))
end

local lastResetCmd = 0
function info.RecordReset(key, force)
    -- Ignore a second identical command arriving within 0.4s (the same double-fire /info guards against).
    local now = os.clock()
    if (now - lastResetCmd < 0.4) then return end
    lastResetCmd = now

    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.resets = d.resets or {}

    -- An entry that is still on cooldown is never overwritten or removed by typing the command again.
    -- Use "/<command> now" to deliberately re-stamp it with the current time.
    local def0 = ResetEvents[key]
    local old = d.resets[key]
    if (old ~= nil and not force and os.time() < ResetAvailableAt(def0, old)) then
        local left = ResetAvailableAt(def0, old) - os.time()
        print(chat.header('InfoExporter'):append(chat.message(def0.label .. ' is already recorded. Available in ' .. math.floor(left / 3600) .. 'h. Use /' .. key .. ' now to re-stamp it.')))
        return
    end
    d.resets[key] = os.time()
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
    local def = ResetEvents[key]
    local hrs = math.floor((ResetAvailableAt(def, d.resets[key]) - os.time()) / 3600)
    print(chat.header('InfoExporter'):append(chat.message(def.label .. ' recorded. Available again in about ' .. hrs .. ' hours.')))
end

-- True only while a character is actually in the world (false at the character select screen).
local function IsLoggedIn()
    local ok, res = pcall(function()
        local mem = AshitaCore:GetMemoryManager()
        -- Login status 2 means in the world; anything else (character select, logging out) is closed.
        -- The party name and job level can linger in memory after logging out, so check this first.
        local status = mem:GetPlayer():GetLoginStatus()
        if (type(status) == 'number' and status ~= 2) then return false end
        local name = mem:GetParty():GetMemberName(0)
        return name ~= nil and name ~= '' and mem:GetPlayer():GetMainJobLevel() > 0
    end)
    return ok and res == true
end

local function DrawInfoWindow()
    if (not infoVisible[1]) then return end

    -- Close the window if we're back at character select so it doesn't stay on screen.
    if (not IsLoggedIn()) then
        infoVisible[1] = false
        return
    end

    -- Refresh the current character's data every 60 seconds, but only while this window is open.
    local nowClock = os.clock()
    if (nowClock - lastAutoRefresh >= AUTO_REFRESH_SECONDS) then
        lastAutoRefresh = nowClock
        pcall(info.CollectInfo)
        if (checkparam_on_info) then
            pcall(BeginCapture, true, checkparam_hide_on_refresh)
        end
    end

    if (infoFocus) then
        infoFocus = false
        if (imgui.SetNextWindowFocus ~= nil) then imgui.SetNextWindowFocus() end
    end
    imgui.SetNextWindowSize({ 480, 420 }, ImGuiCond_FirstUseEver)
    if (imgui.Begin('Character Info', infoVisible)) then
        if (imgui.BeginCombo('Character', infoSelected or 'none')) then
            for _, n in ipairs(SortedKeys(infoData)) do
                if (imgui.Selectable(n, n == infoSelected)) then infoSelected = n end
            end
            imgui.EndCombo()
        end

        local d = infoSelected and infoData[infoSelected]
        if (d) then
            imgui.TextDisabled('Last updated: ' .. os.date('%Y-%m-%d %H:%M', d.updated))

            -- Total gil across every saved character.
            local totalGil = 0
            for _, c in pairs(infoData) do totalGil = totalGil + (c.gil or 0) end
            imgui.SameLine()
            imgui.Text('   Total gil: ' .. FormatNumber(totalGil))
            if (imgui.BeginTabBar('infotabs')) then
                if (imgui.BeginTabItem('Status')) then
                    DrawStatus(d)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Jobs')) then
                    if (imgui.BeginTable('jobs', 2, ImGuiTableFlags_RowBg)) then
                        for _, id in ipairs(SortedKeys(JobNames)) do
                            imgui.TableNextRow()
                            imgui.TableSetColumnIndex(0); imgui.Text(JobNames[id])
                            imgui.TableSetColumnIndex(1); imgui.Text(tostring(d.jobs[id] or 0))
                        end
                        imgui.EndTable()
                    end
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Combat')) then
                    DrawSkillTable('combat', CombatSkills, d.combat, false)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Crafting')) then
                    DrawSkillTable('crafts', CraftSkills, d.crafts, true)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Magic')) then
                    DrawSkillTable('magic', MagicSkills, d.magic, false)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Rank')) then
                    DrawRank(d)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Currencies')) then
                    DrawCurrencies(d)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Resets')) then
                    DrawResets(d)
                    imgui.EndTabItem()
                end
                if (imgui.BeginTabItem('Warps')) then
                    DrawWarps(d)
                    imgui.EndTabItem()
                end
                imgui.EndTabBar()
            end
        else
            imgui.Text('No data saved yet.')
        end
    end
    imgui.End()
end
-- ===== end /info popup =====

-- ===== addon events =====
ashita.events.register('load', 'infoexporter_load_cb', function()
    -- First run: bring over the data previously saved by the LuAshitacast version.
    if (not FileExists(infoFile) and not FileExists(infoFile .. '.bak')) then
        local old = ReadInfo(oldInfoFile)
        if (type(old) == 'table') then
            infoData = old
            SaveInfo()
            print(chat.header('InfoExporter'):append(chat.message('Imported your saved data from the luashitacast folder.')))
        end
    end
    LoadInfo()
end)

ashita.events.register('command', 'infoexporter_command_cb', function(e)
    local args = e.command:args()
    if (#args == 0 or args[1]:sub(1, 1) ~= '/') then return end
    local cmd = args[1]:sub(2):lower()
    local arg = args[2] and args[2]:lower() or nil

    -- Also capture when you type /checkparam yourself (not blocked, the game still needs it).
    if (cmd == 'checkparam') then
        BeginCapture(false)
        return
    end

    if (cmd ~= 'info' and cmd ~= 'crystal' and cmd ~= 'outpost' and ResetEvents[cmd] == nil) then return end
    e.blocked = true

    if (cmd == 'outpost') then
        info.ToggleOutpost({ unpackFn(args, 2) })
    elseif (cmd == 'crystal') then
        info.ToggleCrystal({ unpackFn(args, 2) })
    elseif (ResetEvents[cmd] ~= nil) then
        if (arg == 'reset') then
            info.ClearReset(cmd)
        else
            info.RecordReset(cmd, arg == 'now')
        end
    elseif (arg == 'dump') then
        info.DumpCurrencies()
    elseif (arg == 'find') then
        info.FindCurrencyValue(args[3])
    else
        -- Ignore a second /info arriving within 0.4s (it would just close the window again).
        local now = os.clock()
        if (now - lastInfoCmd > 0.4) then
            lastInfoCmd = now
            -- pcall so a collection error can never stop the window from toggling.
            pcall(info.CollectInfo)
            pcall(LoadInfo)
            local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
            if (nm ~= nil and nm ~= '') then infoSelected = nm end
            infoVisible[1] = not infoVisible[1]
            infoFocus = infoVisible[1]
            lastAutoRefresh = os.clock() -- /info just refreshed, so the 60 second timer starts now
            if (infoVisible[1] and checkparam_on_info) then
                pcall(BeginCapture, true, checkparam_hide_on_info)
            end
        end
    end
end)

ashita.events.register('d3d_present', 'infoexporter_present_cb', DrawInfoWindow)
ashita.events.register('packet_in', 'infoexporter_packet_cb', OnCurrencyPacket)
ashita.events.register('text_in', 'infoexporter_checkparam_cb', OnCheckparamText)
ashita.events.register('text_in', 'infoexporter_fame_cb', OnFameText)