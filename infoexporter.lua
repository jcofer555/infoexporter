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

-- Eco Warrior is recorded per nation with /ecobastok, /ecosandoria or /ecowindurst. All three
-- share the one 'eco' timer above; the nation list under the Resets tab tracks the rotation.
local EcoCommands = { ecobastok = 'bastok', ecosandoria = 'sandoria', ecowindurst = 'windurst' }
local EcoOrder = { 'bastok', 'sandoria', 'windurst' }
local EcoNames = { bastok = 'Bastok', sandoria = 'San d\'Oria', windurst = 'Windurst' }
-- Note shown to the right of each nation.
local EcoNotes = { bastok = 'Ifrit with 2hr', sandoria = 'Ifrit no 2hr', windurst = 'Shiva with 2hr' }
local EcoSneak = { bastok = 'Silent only', sandoria = 'Silent and Invisible', windurst = 'Silent and Invisible' }

local function EcoAllDone(done)
    for _, n in ipairs(EcoOrder) do
        if (not done[n]) then return false end
    end
    return true
end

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
local CraftRanks = { [0]='Amateur','Recruit','Initiate','Novice','Apprentice','Journeyman','Craftsman','Artisan','Adept','Veteran','Expert' }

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
    info.captureSent = (sendCommand == true) -- true when this addon sent the /checkparam itself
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

    -- The game refuses /checkparam while one of its menus or the chat log is open, or "at this
    -- time" (e.g. during a cutscene or zoning). When this
    -- addon sent the command, hide that refusal and quietly try again in 10 seconds (up to 6 times in a row).
    local lower = line:lower()
    if (info.captureSent and (lower:find('close the currently open window', 1, true)
        or lower:find('while viewing the chat log', 1, true)
        or lower:find('cannot use that command at this time', 1, true))) then
        e.blocked = true
        captureUntil = 0
        info.checkparamRetries = (info.checkparamRetries or 0) + 1
        if (info.checkparamRetries <= 6) then
            (function() pcall(BeginCapture, true, true) end):once(10)
        else
            info.checkparamRetries = 0
        end
        return
    end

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
            info.checkparamRetries = 0 -- it went through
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
-- Labels note which other areas each fame covers (HorizonXI wiki, Reputation page): San d'Oria and
-- Bastok fame both feed Selbina/Rabao (one shared fame), Windurst fame equals Mhaura and Kazham,
-- Jeuno is about the average of the three nations, and Norg is Tenshodo fame only.
local FameRegions = {
    sandoria = 'San d\'Oria (also Selbina, Rabao)', bastok = 'Bastok (also Selbina, Rabao)',
    windurst = 'Windurst (also Mhaura, Kazham)', jeuno = 'Jeuno (avg of the 3 nations)',
    norg = 'Norg (Tenshodo)',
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

-- Clamming skill (HorizonXI custom skill, same as the HXIClam addon reads it): the server only
-- reports it in chat, "Your clamming skill has increased by 0.1 raising it to 0.6." It is saved per
-- character as d.clamming and shown on the Crafting tab. /info clamming <value> sets it by hand.
function info.SaveClamming(value)
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '' or value == nil) then return end
    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.clamming = { skill = value, updated = os.time() }
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
end

local function OnFameText(e)
    if (ChatModes[(e.mode or 0) % 256]) then return end
    local line = CleanLine(tostring(e.message or ''))
    if (line == '') then return end
    local clam = line:lower():match('your clamming skill has increased by [%d%.]+ raising it to ([%d%.]+)')
    if (clam ~= nil) then
        local v = tonumber((clam:gsub('%.+$', ''))) -- "raising it to 1." keeps the sentence's period
        if (v ~= nil) then pcall(info.SaveClamming, v) end
        return
    end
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
    { key = 'aragoneu', index = 7,    region = 'Aragoneu',               zone = 'Meriphataud Mountains', level = '25 (Jeuno 15)' },
    { key = 'derfland', index = 4,    region = 'Derfland',               zone = 'Pashhow Marshlands', level = '25 (Jeuno 15)' },
    { key = 'elshimolow', index = 14,  region = 'Elshimo Lowlands',       zone = 'Yuhtunga Jungle', level = '35 (Jeuno 25)' },
    { key = 'elshimoup', index = 15,   region = 'Elshimo Uplands',        zone = 'Yhoator Jungle', level = '45 (Jeuno 35)' },
    { key = 'fauregandi', index = 8,  region = 'Fauregandi',             zone = 'Beaucedine Glacier', level = '35 (Jeuno 35)' },
    { key = 'gustaberg', index = 3,   region = 'Gustaberg',              zone = 'North Gustaberg', level = '20 (Jeuno 10)' },
    { key = 'kolshushu', index = 6,   region = 'Kolshushu',              zone = 'Buburimu Peninsula', level = '20 (Jeuno 10)' },
    { key = 'kuzotz', index = 12,      region = 'Kuzotz',                 zone = 'Eastern Altepa Desert', level = '40 (Jeuno 30)' },
    { key = 'litelor', index = 11,     region = 'Li\'Telor',              zone = 'The Sanctuary of Zi\'Tah', level = '35 (Jeuno 25)' },
    { key = 'norvallen', index = 2,   region = 'Norvallen',              zone = 'Jugner Forest', level = '25 (Jeuno 15)' },
    { key = 'qufim', index = 10,       region = 'Qufim',                  zone = 'Qufim Island', level = '25 (Jeuno 15)' },
    { key = 'ronfaure', index = 0,    region = 'Ronfaure',               zone = 'West Ronfaure', level = '20 (Jeuno 10)' },
    { key = 'sarutabaruta', index = 5,region = 'Sarutabaruta',           zone = 'West Sarutabaruta', level = '20 (Jeuno 10)' },
    { key = 'tavnazian', index = 18,   region = 'Tavnazian Archipelago',  zone = 'Lufaise Meadows', level = '30 (Jeuno 30)',
      tip = 'The supply run needs Promathia Mission 3-5 completed. Warping from Jeuno also needs the Sheltering Doubt quest.' },
    { key = 'valdeaunia', index = 9,  region = 'Valdeaunia',             zone = 'Xarcabard', level = '40 (Jeuno 40)' },
    { key = 'vollbow', index = 13,     region = 'Vollbow',                zone = 'Cape Teriggan', level = '65 (Jeuno 50)' },
    { key = 'zulkheim', index = 1,    region = 'Zulkheim',               zone = 'Valkurm Dunes', level = '20 (Jeuno 10)' },
}

-- ===== Conquest control =====
-- Who controls each region arrives in packet 0x05E (the map's Region Info). It is the same for
-- every character, so it is saved in its own file rather than in a character's entry.
local conquestFile = infoDir .. '\\conquest.lua'
local conquest = { owners = {}, updated = 0 }
local ControlNames = { [0] = 'Neutral', 'San d\'Oria', 'Bastok', 'Windurst', 'Beastmen', [255] = 'Jeuno' }

local function LoadConquest()
    local saved = ReadInfo(conquestFile)
    if (type(saved) == 'table' and type(saved.owners) == 'table') then conquest = saved end
end

local function SaveConquest()
    ashita.fs.create_dir(infoDir)
    local f = io.open(conquestFile, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(conquest))
    f:close()
end

local function OnConquestPacket(e)
    if (e.id ~= 0x05E or type(e.data) ~= 'string') then return end
    local owners, changed = {}, false
    for _, o in ipairs(OutpostRegions) do
        -- Region entries are 4 bytes each from 0x1A; the owner is the 4th byte.
        local v = e.data:byte(0x1A + o.index * 4 + 3 + 1)
        if (v == nil) then return end -- packet too short
        owners[o.key] = v
        if (conquest.owners[o.key] ~= v) then changed = true end
    end
    local now = os.time()
    -- This packet can repeat often, so only write when something changed or the save is 5 minutes old.
    local write = changed or (now - (conquest.updated or 0) > 300)
    if (write) then
        conquest = { owners = owners, updated = now }
        SaveConquest()
    end
end
-- ===== end conquest control =====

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

local ScanKeyItems = nil -- defined with the Key Items tab below; CollectInfo calls it to save key items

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
        subjob = info.HasSubJob(player) and SafeCall(player, { 'GetSubJob' }) or 0,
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

    -- Which job the skill levels below were read on (the Maxed flag depends on the job).
    d.skillsJob = { main = st.mainjob, mainlvl = st.mainlvl, sub = st.subjob, sublvl = st.sublvl, time = d.updated }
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

    -- Which Eco Warrior nations are done is also only set by commands.
    if (prev) then d.eco = prev.eco end

    -- The EXP boost tracker is filled from packets, so carry it over.
    if (prev) then d.dedication = prev.dedication end

    -- Outpost warps are marked by hand, so always carry them over.
    if (prev) then d.outposts = prev.outposts end

    -- Clamming skill only arrives in chat, so always carry it over.
    if (prev) then d.clamming = prev.clamming end

    -- Gate crystals are marked by hand, so always carry them over.
    if (prev) then d.warps = prev.warps end

    -- Quest/mission logs arrive by packet, so always carry them over.
    if (prev) then d.logFlags = prev.logFlags end

    -- Key items: scan now. If the scan finds nothing (client not ready yet), keep the last saved list.
    local okKi, kiIds = false, nil
    if (ScanKeyItems ~= nil) then okKi, kiIds = pcall(ScanKeyItems) end
    if (okKi and type(kiIds) == 'table' and #kiIds > 0) then
        d.keyitems = { ids = kiIds, updated = os.time() }
    elseif (prev) then
        d.keyitems = prev.keyitems
    end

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

-- "Captured on WAR 30 / NIN 15" line for the Combat, Crafting and Magic tabs.
function info.DrawSkillsJob(d)
    local j = d.skillsJob
    if (j == nil) then
        imgui.TextDisabled('Job these were captured on: unknown (run /info to record it)')
        return
    end
    imgui.Text('Captured on: ' .. info.JobText(j.main, j.mainlvl, (info.SubUnlocked(d) ~= false) and j.sub or 0, j.sublvl))
    if (j.time ~= nil) then
        imgui.SameLine()
        imgui.TextDisabled('  ' .. os.date('%Y-%m-%d %H:%M', j.time))
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Skill levels and the Maxed column are from when you were on this job.')
    end
end

-- "Always on top" (Settings tab): our windows ask imgui to put them in front every frame, so they
-- stay above other addons' windows (XIUI and the like). Skipped while the mouse is held or any
-- widget is in use, so other windows can still be clicked, dragged and typed into.
function info.KeepOnTop()
    if (not (info.windowSettings and info.windowSettings.onTop)) then return end
    if (imgui.SetNextWindowFocus == nil or imgui.IsMouseDown(0) or imgui.IsMouseDown(1)) then return end
    if (imgui.IsAnyItemActive ~= nil and imgui.IsAnyItemActive()) then return end
    -- Focusing a window closes every popup above it, so an open dropdown (combo) or other popup
    -- anywhere means: leave focus alone this frame.
    local any = (ImGuiPopupFlags_AnyPopupId or 128) + (ImGuiPopupFlags_AnyPopupLevel or 256)
    local ok, open = pcall(imgui.IsPopupOpen, '', any)
    if (not ok or open) then return end
    -- Already in front (one of ours was focused last frame): nothing to do.
    if (info.ourFocus) then return end
    imgui.SetNextWindowFocus()
end

-- Called inside each of our windows: remembers whether one of them has focus.
function info.NoteFocus()
    if (imgui.IsWindowFocused ~= nil) then
        local ok, f = pcall(imgui.IsWindowFocused, ImGuiFocusedFlags_RootAndChildWindows or 3)
        if (ok and f) then info.ourFocusNext = true end
    end
end

-- BeginChild that works on every imgui build Ashita ships: newer builds take child flags (a
-- number) as the third argument, older ones a border boolean; a wrong type throws. The first form
-- that works is remembered. Borders are dropped only if neither form is accepted.
function info.BeginChild(id, size, border)
    if (border and info.childArg ~= false) then
        local arg = info.childArg
        if (arg == nil) then
            for _, try in ipairs({ ImGuiChildFlags_Borders or ImGuiChildFlags_Border or 1, true }) do
                local ok, r = pcall(imgui.BeginChild, id, size, try)
                if (ok) then info.childArg = try; return r end
            end
            info.childArg = false
        else
            return imgui.BeginChild(id, size, arg)
        end
    end
    return imgui.BeginChild(id, size)
end

-- ===== Sortable table headers =====
-- A header row whose labels can be clicked: the first click sorts that column ascending, the
-- next descending, and so on. Drawn by hand (Selectables in a header row) so it works on any
-- imgui build. State per table id lives in info.sorts until the addon is reloaded.
info.sorts = {}
function info.SortHeader(id, labels)
    local st = info.sorts[id]
    if (st == nil) then st = {}; info.sorts[id] = st end
    imgui.TableNextRow(ImGuiTableRowFlags_Headers or 1)
    for i, label in ipairs(labels) do
        imgui.TableSetColumnIndex(i - 1)
        local mark = (st.col == i) and (st.asc and ' ^' or ' v') or ''
        if (imgui.Selectable(label .. mark .. '##' .. id .. '_h' .. i)) then
            if (st.col == i) then st.asc = not st.asc else st.col, st.asc = i, true end
        end
        if (imgui.IsItemHovered()) then imgui.SetTooltip('Click to sort by ' .. label .. ' (again to reverse)') end
    end
    return st
end
-- Sorts rows in place by st.col using keys[col](row). Numbers come before text, missing values
-- last; ties keep the original order. With no column picked the order is left alone.
function info.SortRows(rows, st, keys)
    local f = st and st.col and keys[st.col]
    if (f == nil) then return rows end
    local function rank(v)
        if (type(v) == 'number') then return 0 end
        if (v == nil) then return 2 end
        return 1
    end
    local k = {}
    for i, r in ipairs(rows) do
        local v = f(r)
        if (type(v) == 'string') then v = v:lower() end
        if (type(v) == 'boolean') then v = v and 1 or 0 end
        k[r] = { v, i }
    end
    table.sort(rows, function(a, b)
        local x, y = k[a], k[b]
        local rx, ry = rank(x[1]), rank(y[1])
        if (rx ~= ry) then return rx < ry end
        if (rx == 2 or x[1] == y[1]) then return x[2] < y[2] end
        if (st.asc) then return x[1] < y[1] end
        return x[1] > y[1]
    end)
    return rows
end
-- ===== end Sortable table headers =====

local function DrawSkillTable(id, names, data, isCraft)
    if (imgui.BeginTable(id, isCraft and 4 or 3, ImGuiTableFlags_RowBg)) then
        local labels = isCraft and { 'Skill', 'Level', 'Rank', 'Maxed' } or { 'Skill', 'Level', 'Maxed' }
        for _, l in ipairs(labels) do imgui.TableSetupColumn(l) end
        local st = info.SortHeader(id, labels)

        -- Alphabetical by default; a clicked header sorts by that column.
        local order = SortedKeys(names)
        table.sort(order, function(x, y) return names[x] < names[y] end)
        local capIdx = isCraft and 3 or 2
        local function cell(sid, i) local e = data and data[sid]; return e and e[i] end
        local keys = {
            function(sid) return names[sid] end,
            function(sid) return cell(sid, 1) end,
        }
        if (isCraft) then keys[3] = function(sid) return cell(sid, 2) end end
        keys[#keys + 1] = function(sid) local v = cell(sid, capIdx); if (v == nil) then return nil end return (v ~= 0) and 1 or 0 end
        info.SortRows(order, st, keys)

        for _, sid in ipairs(order) do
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
            imgui.TableSetColumnIndex(capIdx)
            if (e == nil) then
                imgui.Text('-')
            elseif ((e[capIdx] or 0) ~= 0) then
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

local function FormatNumber(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub('(%d%d%d)', '%1,'):reverse()
    return (out:gsub('^,', ''))
end

-- ===== EXP boost (Dedication) tracker =====
-- Works the same way as the Metrics addon (github.com/RaraProjects/metrics): the game does not
-- say how much bonus is left, so the item is noticed when you use it, and the bonus part of each
-- EXP / limit point message is added up until the item's cap. Item values are Metrics' values.
local DEDICATION_BUFF = 249
local DedicationItems = {
    [8191]  = { name = 'Tales', rate = 75,  max = 10000 },
    [15761] = { name = 'Chariot',     rate = 100, max = 4000 },
    [15762] = { name = 'Empress',     rate = 50,  max = 1000 },
    [15763] = { name = 'Emperor',     rate = 75,  max = 2250 },
    [15793] = { name = 'Anniversary', rate = 100, max = 3000 },
}
local ExpScrolls = { [4247] = true, [4248] = true, [4249] = true } -- scroll EXP is never boosted
local ExpMessages = { [8] = true, [253] = true, [371] = true, [372] = true }
local skipExpUntil = 0

-- EXP/hr for the bottom bar: everything gained since the streak began. A streak ends after
-- 10 minutes without a gain, or when you switch characters.
local rate = { total = 0, first = 0, last = 0, name = nil }

local function RecordExpGain(xp)
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    local now = os.time()
    if (rate.name ~= name or now - rate.last > 600) then
        rate.total, rate.first, rate.name = 0, now, name
    end
    rate.total = rate.total + xp
    rate.last = now
end

local function ExpPerHour()
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    local now = os.time()
    if (rate.name ~= name or now - rate.last > 600) then return 0 end
    return math.floor(rate.total / math.max(now - rate.first, 60) * 3600)
end
local buffMissingSince = nil
local lastBuffCheck = 0
local buffSettledAt = os.clock() + 60 -- buffs are not trusted until this time (load, login, zoning)

local function HasDedication()
    local ok, res = pcall(function()
        for _, b in pairs(AshitaCore:GetMemoryManager():GetPlayer():GetBuffs()) do
            if (b == DEDICATION_BUFF) then return true end
        end
        return false
    end)
    return ok and res == true
end

-- Reads `len` bits, least significant first, starting `pos` bits into the packet.
local function ReadBits(data, pos, len)
    local v = 0
    for i = 0, len - 1 do
        local p = pos + i
        local byte = data:byte(math.floor(p / 8) + 1) or 0
        if (math.floor(byte / 2 ^ (p % 8)) % 2 == 1) then v = v + 2 ^ i end
    end
    return v
end

-- Loads the file and returns the current character's entry and name.
local function CurrentEntry()
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return nil end
    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    return d, name
end

-- 0x028 = action (tells us which item you used), 0x02D = EXP / limit points gained.
local function OnExpBoostPacket(e)
    if (e.id == 0x00A or e.id == 0x00B) then -- zoning: give the buffs time to come back
        buffSettledAt = os.clock() + 60
        buffMissingSince = nil
        return
    end
    if ((e.id ~= 0x028 and e.id ~= 0x02D) or type(e.data) ~= 'string') then return end
    pcall(function()
        local me = AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0)
        if (e.id == 0x028) then
            if (ReadBits(e.data, 40, 32) ~= me or ReadBits(e.data, 82, 4) ~= 5) then return end -- 5 = item used
            local itemId = ReadBits(e.data, 86, 32)
            if (ExpScrolls[itemId]) then skipExpUntil = os.clock() + 5 end
            local item = DedicationItems[itemId]
            if (item == nil) then return end
            local d, name = CurrentEntry()
            if (d == nil) then return end
            d.dedication = { name = item.name, rate = item.rate, max = item.max, got = 0 }
            infoData[name] = d
            buffMissingSince = nil
            SaveInfo()
            return
        end

        if (ReadBits(e.data, 32, 32) ~= me and ReadBits(e.data, 64, 32) ~= me) then return end
        if (not ExpMessages[ReadBits(e.data, 192, 16)]) then return end
        if (os.clock() < skipExpUntil) then skipExpUntil = 0 return end
        local xp = ReadBits(e.data, 128, 32)
        RecordExpGain(xp)
        local d = CurrentEntry()
        local boost = d and d.dedication
        if (boost == nil) then return end
        local bonus = xp - math.floor(xp / (1 + boost.rate / 100))
        boost.got = math.min(boost.got + bonus, boost.max)
        SaveInfo()
    end)
end

-- The tracked item is saved in char_info.lua, so it is still there after logging off. It is only
-- forgotten when you have been fully in the world and the buff has stayed gone. Nothing is
-- forgotten at character select, while zoning, or in the first minute after logging in.
local function CheckDedicationBuff()
    if (os.clock() - lastBuffCheck < 1) then return end
    lastBuffCheck = os.clock()

    local mem = AshitaCore:GetMemoryManager()
    local ok, inWorld = pcall(function()
        return mem:GetPlayer():GetLoginStatus() == 2 and mem:GetPlayer():GetMainJobLevel() > 0
    end)
    if (not ok or not inWorld) then
        buffSettledAt = os.clock() + 60
        buffMissingSince = nil
        return
    end

    local name = mem:GetParty():GetMemberName(0)
    local d = name and infoData[name]
    if (os.clock() < buffSettledAt or d == nil or d.dedication == nil or HasDedication()) then
        buffMissingSince = nil
        return
    end
    if (buffMissingSince == nil or buffMissingSince.name ~= name) then
        buffMissingSince = { name = name, at = os.clock() }
    elseif (os.clock() - buffMissingSince.at > 30) then
        local cur = CurrentEntry()
        if (cur ~= nil and cur.dedication ~= nil) then
            cur.dedication = nil
            SaveInfo()
        end
        buffMissingSince = nil
    end
end

local DedicationShortNames = { tales = 8191, chariot = 15761, empress = 15762, emperor = 15763, anniversary = 15793 }

-- /info exp <item> <amount left> : sets the tracker by hand. /info exp clear : removes it.
function info.SetExpBoost(which, left)
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    which = (which or ''):lower()
    local item = DedicationItems[DedicationShortNames[which] or 0]
    local amount = tonumber(((left or ''):gsub(',', '')))
    if (which ~= 'clear' and (item == nil or amount == nil or amount < 0 or amount > item.max)) then
        if (item ~= nil) then
            say('Amount left for ' .. item.name .. ' must be from 0 to ' .. item.max .. '.')
        else
            say('Usage: /info exp <tales|chariot|empress|emperor|anniversary> <amount left>   or   /info exp clear')
        end
        return
    end
    local d, name = CurrentEntry()
    if (d == nil) then return end
    if (which == 'clear') then
        d.dedication = nil
    else
        d.dedication = { name = item.name, rate = item.rate, max = item.max, got = item.max - math.floor(amount) }
    end
    infoData[name] = d
    infoSelected = infoSelected or name
    buffMissingSince = nil
    SaveInfo()
    say(which == 'clear' and 'EXP boost tracker cleared.' or (item.name .. ' set: ' .. math.floor(amount) .. ' bonus EXP left.'))
end

-- Drawn on the Status tab under the job and level.
local function DrawExpBoost(d)
    local isMe = (infoSelected == AshitaCore:GetMemoryManager():GetParty():GetMemberName(0))
    local boost = d.dedication
    if (boost == nil) then
        if (isMe and HasDedication()) then
            imgui.TextDisabled('EXP boost active, item unknown (used while the addon was not loaded).')
        end
        return
    end
    imgui.TextUnformatted(string.format('%s (+%d%% EXP)', boost.name, boost.rate))
    imgui.ProgressBar(boost.got / boost.max, { -1, 0 }, string.format('%s / %s bonus used, %s left',
        FormatNumber(boost.got), FormatNumber(boost.max), FormatNumber(boost.max - boost.got)))
end
-- ===== end EXP boost tracker =====

-- "WAR 30 / NIN 15" from saved job ids and levels.
-- True if the character has a sub job: one of the sub job quests is completed (see
-- info.SubUnlocked) and the game reports one set (job 0 / level 0 means none).
function info.HasSubJob(player)
    local ok, has = pcall(function()
        if (player:GetSubJob() <= 0 or player:GetSubJobLevel() <= 0) then return false end
        local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
        return info.SubUnlocked(name and infoData[name]) ~= false
    end)
    return ok and has == true
end

function info.JobText(main, mainlvl, sub, sublvl)
    local job = (JobNames[main] or '?') .. ' ' .. tostring(mainlvl or 0)
    if ((sub or 0) > 0 and (sublvl or 0) > 0) then -- no sub job: just the main job
        job = job .. ' / ' .. (JobNames[sub] or '?') .. ' ' .. tostring(sublvl or 0)
    end
    return job
end

-- Job, level, EXP / TNL and the EXP boost line. Drawn above the tabs so it shows on every tab.
function info.DrawJobHeader(d)
    local s = d.status
    if (s == nil) then
        imgui.TextDisabled('No data yet. Run /info on this character.')
        return
    end
    local subOk = info.SubUnlocked(d) ~= false
    imgui.Text(info.JobText(s.mainjob, s.mainlvl, subOk and s.subjob or 0, s.sublvl))
    if ((s.expmax or 0) > 0) then
        imgui.SameLine()
        imgui.Text('   EXP ' .. tostring(s.exp or 0) .. '/' .. tostring(s.expmax) .. '  TNL ' .. tostring(s.expmax - (s.exp or 0)))
    end
    DrawExpBoost(d)
end

local function DrawStatus(d)
    local s = d.status
    if (s == nil) then
        imgui.TextDisabled('No data yet. Run /info on this character.')
        return
    end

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
        local st = info.SortHeader('warps', { 'Name', 'Level', 'Available' })
        local list = {}
        for i, c in ipairs(GateCrystals) do list[i] = c end
        info.SortRows(list, st, {
            function(c) return c.label end,
            function(c) return c.level end,
            function(c) return warps[c.key] == true end,
        })
        for _, c in ipairs(list) do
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
    if (imgui.BeginTable('outposts', 5, ImGuiTableFlags_RowBg)) then
        imgui.TableSetupColumn('Region')
        imgui.TableSetupColumn('Zone')
        imgui.TableSetupColumn('Control')
        imgui.TableSetupColumn('Level')
        imgui.TableSetupColumn('Available')
        local st = info.SortHeader('outposts', { 'Region', 'Zone', 'Control', 'Level', 'Available' })
        local list = {}
        for i, o in ipairs(OutpostRegions) do list[i] = o end
        info.SortRows(list, st, {
            function(o) return o.region end,
            function(o) return o.zone end,
            function(o) local w = conquest.owners[o.key]; return w and (ControlNames[w] or tostring(w)) end,
            function(o) return tonumber(tostring(o.level or ''):match('%d+')) end,
            function(o) return outposts[o.key] == true end,
        })
        for _, o in ipairs(list) do
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0)
            if (o.tip) then
                imgui.Selectable(o.region, false, ImGuiSelectableFlags_SpanAllColumns or 2)
                if (imgui.IsItemHovered()) then imgui.SetTooltip(o.tip) end
            else
                imgui.Text(o.region)
            end
            imgui.TableSetColumnIndex(1); imgui.Text(o.zone)
            imgui.TableSetColumnIndex(2)
            local owner = conquest.owners[o.key]
            if (owner == nil) then
                imgui.TextDisabled('?')
            else
                imgui.Text(ControlNames[owner] or ('Unknown (' .. owner .. ')'))
            end
            imgui.TableSetColumnIndex(3); imgui.Text(o.level or '-')
            imgui.TableSetColumnIndex(4); DrawYesNo(outposts[o.key] == true)
        end
        imgui.EndTable()
    end
    if (next(conquest.owners) == nil) then
        imgui.TextDisabled('Control unknown. Open the map and choose Region Info.')
    elseif (os.time() >= ResetAvailableAt({ weekly = true }, conquest.updated)) then
        imgui.TextDisabled('Control is from before the last tally. Open Region Info to update it.')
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
                local ready = os.time() >= availableAt or (key == 'eco' and d.eco ~= nil and d.eco.ready == true)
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
        imgui.TextDisabled('Nothing recorded yet. Type /testyourmite, /pullingthestrings, /pullingtheplug, /ecobastok, /ecosandoria, /ecowindurst or /highwind when you do one.')
    end

    -- Eco Warrior nations: bright = still to do, dark = done. The moment all three are recorded
    -- they all turn bright again.
    local done = (d.eco and d.eco.done) or {}
    if (EcoAllDone(done)) then done = {} end
    imgui.Spacing()
    imgui.Text('Eco Warrior Nations')
    imgui.Separator()
    for _, n in ipairs(EcoOrder) do
        if (done[n]) then
            imgui.TextDisabled(EcoNames[n])
            imgui.SameLine(120)
            imgui.TextDisabled(EcoNotes[n])
            imgui.SameLine(250)
            imgui.TextDisabled(EcoSneak[n])
        else
            imgui.Text(EcoNames[n])
            imgui.SameLine(120)
            imgui.Text(EcoNotes[n])
            imgui.SameLine(250)
            imgui.Text(EcoSneak[n])
        end
    end
end

-- Records the time an event was done for the current character.
-- /eco reset : keeps the Eco Warrior line and its date but shows it as available again.
-- The nation list is not changed.
function info.MakeEcoAvailable()
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    LoadInfo()
    local d = infoData[name]
    if (d == nil or d.resets == nil or d.resets.eco == nil) then
        print(chat.header('InfoExporter'):append(chat.message('Eco Warrior has no entry to reset.')))
        return
    end
    d.eco = d.eco or { done = {} }
    d.eco.ready = true
    SaveInfo()
    print(chat.header('InfoExporter'):append(chat.message('Eco Warrior is marked available again.')))
end

-- /<command> reset : removes the entry from the Resets tab for the current character.
-- For Eco Warrior, `nation` is the one whose command was typed; it turns bright again.
function info.ClearReset(key, nation)
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    LoadInfo()
    local d = infoData[name]
    local def = ResetEvents[key]
    if (nation ~= nil) then
        if (d == nil or d.eco == nil or not d.eco.done[nation]) then
            -- An entry saved by the old /eco command has no nation, so any eco reset clears it.
            if (d == nil or d.resets == nil or d.resets[key] == nil or d.eco ~= nil) then
                print(chat.header('InfoExporter'):append(chat.message(def.label .. ' (' .. EcoNames[nation] .. ') has no entry to clear.')))
                return
            end
            d.resets[key] = nil
        else
            d.eco.done[nation] = nil
            -- Only drop the timer if this nation is the one that started it.
            if (d.eco.last == nation) then
                d.eco.last = nil
                if (d.resets ~= nil) then d.resets[key] = nil end
            end
        end
    else
        if (d == nil or d.resets == nil or d.resets[key] == nil) then
            print(chat.header('InfoExporter'):append(chat.message(def.label .. ' has no entry to clear.')))
            return
        end
        d.resets[key] = nil
    end
    SaveInfo()
    print(chat.header('InfoExporter'):append(chat.message(def.label .. ' entry cleared.')))
end

local lastResetCmd = 0
function info.RecordReset(key, force, nation)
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
    local madeReady = (key == 'eco' and d.eco ~= nil and d.eco.ready == true)
    if (old ~= nil and not force and not madeReady and os.time() < ResetAvailableAt(def0, old)) then
        local left = ResetAvailableAt(def0, old) - os.time()
        print(chat.header('InfoExporter'):append(chat.message(def0.label .. ' is already recorded. Available in ' .. math.floor(left / 3600) .. 'h. Use /' .. (nation and ('eco' .. nation) or key) .. ' now to re-stamp it.')))
        return
    end
    if (nation ~= nil) then
        d.eco = d.eco or { done = {} }
        -- A finished rotation starts over on the next eco. (The full set stays saved until then so
        -- "reset" can undo the third one; re-stamping that same one with "now" keeps the set.)
        local restamp = (not madeReady and d.eco.last == nation and old ~= nil and os.time() < ResetAvailableAt(def0, old))
        if (EcoAllDone(d.eco.done) and not restamp) then
            d.eco.done = {}
        end
        d.eco.done[nation] = true
        d.eco.last = nation
        d.eco.ready = nil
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

-- ===== Key Items tab =====
-- Lists each character's key items, split into Temporary and Permanent, with a search box.
-- Ownership is scanned from the client and saved in char_info.lua (see ScanKeyItems); names come
-- from Ashita's resource files.
-- ASSUMPTION: the client stores key items in tables of 512 ids, and ids from TEMP_KI_FIRST up to
-- TEMP_KI_LAST are the temporary ones. If an item shows in the wrong section, tell me its name
-- and I will fix the range (or add it to KeyItemOverride below as 'temp' or 'perm').
local KI_MAX_ID = 3583
local TEMP_KI_FIRST, TEMP_KI_LAST = 512, 1023
local KeyItemOverride = {} -- e.g. [1234] = 'temp'
local kiSearch = { '' }

local function KeyItemName(id)
    local ok, name = pcall(function()
        return AshitaCore:GetResourceManager():GetString('keyitems.names', id)
    end)
    if (ok and type(name) == 'string' and name ~= '') then return name end
    return nil
end

-- Name-based fixes, checked before the id range. Each entry is { lowercase name fragment, section }.
-- Add a line here for any key item that lands in the wrong section.
local KeyItemNameOverride = {
    { 'ferry ticket', 'temp' },
    { 'sealed dagger', 'temp' },
    { 'tuning fork', 'temp' },
    { 'cursed orb', 'temp' },
    { 'crimson orb', 'perm' },
    { 'boarding permit', 'perm' },
    { 'clamming kit', 'temp' },
}

local function KeyItemIsTemp(id)
    local o = KeyItemOverride[id]
    if (o ~= nil) then return o == 'temp' end
    local name = KeyItemName(id)
    if (name ~= nil) then
        local lower = name:lower()
        if (lower:find('supplies%s*$')) then return true end -- conquest "... supplies" are temporary
        for _, p in ipairs(KeyItemNameOverride) do
            if (lower:find(p[1], 1, true)) then return p[2] == 'temp' end
        end
    end
    return id >= TEMP_KI_FIRST and id <= TEMP_KI_LAST
end

-- Returns the ids of every key item the logged-in character has. CollectInfo saves them into
-- char_info.lua (on /info open and every 60 seconds while the window is open), so the tab shows
-- the last saved list for any character.
local kiLastError = nil -- last error the scan hit, shown by /info ki

-- The client's own HasKeyItem lookup returned nothing on this server, so key items are also read
-- from packet 0x055 (the server's key item list). Each packet holds one table of 512 ids: the
-- table number is the byte at 0x84 and the owned-bits are the 64 bytes starting at 0x04. The
-- server sends these at login/zone and when a key item changes, so it is only filled in after that.
local kiTables, kiTablesOwner = {}, nil

local function OnKeyItemPacket(e)
    if (e.id ~= 0x055 or type(e.data) ~= 'string' or #e.data < 0x85) then return end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == '') then name = nil end
    if (name ~= nil and kiTablesOwner == nil) then
        kiTablesOwner = name
    elseif (name ~= kiTablesOwner) then
        kiTables, kiTablesOwner = {}, name -- a different character is logging in
    end
    kiTables[e.data:byte(0x84 + 1)] = e.data:sub(5, 68)
end

local function PacketKeyItemIds(name)
    local ids = {}
    if (kiTablesOwner ~= nil and kiTablesOwner ~= name) then return ids end
    for tableIndex, bytes in pairs(kiTables) do
        for i = 1, #bytes do
            local b = bytes:byte(i)
            if (b ~= 0) then
                for k = 0, 7 do
                    if (bit.band(b, bit.lshift(1, k)) ~= 0) then
                        ids[#ids + 1] = tableIndex * 512 + (i - 1) * 8 + k
                    end
                end
            end
        end
    end
    table.sort(ids)
    return ids
end

ScanKeyItems = function()
    local mem = AshitaCore:GetMemoryManager()
    local name = mem:GetParty():GetMemberName(0)
    local fromPackets = PacketKeyItemIds(name)
    if (#fromPackets > 0) then return fromPackets end

    local player = mem:GetPlayer()
    local ids = {}
    kiLastError = nil
    for id = 0, KI_MAX_ID do
        local okHas, has = pcall(player.HasKeyItem, player, id)
        if (not okHas) then
            kiLastError = tostring(has)
        elseif (has == true or has == 1) then
            ids[#ids + 1] = id
        end
    end
    return ids
end

-- /info ki : scans now and prints what was found, to find out why the tab is empty.
function info.KeyItemDiag()
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    local ok, ids = pcall(ScanKeyItems)
    if (not ok) then
        say('Key item scan failed: ' .. tostring(ids))
        return
    end
    say('Key items found: ' .. #ids .. (kiLastError and ('  (last error: ' .. kiLastError .. ')') or ''))
    local count, list = 0, {}
    for t in pairs(kiTables) do count = count + 1; list[#list + 1] = tostring(t) end
    table.sort(list)
    say('Packet 0x055 tables captured this session: ' .. count .. (count > 0 and (' (' .. table.concat(list, ',') .. ')') or ' (zone or log in again to receive them)'))
    local player = AshitaCore:GetMemoryManager():GetPlayer()
    local okT, v = pcall(player.HasKeyItem, player, 0)
    say('HasKeyItem(0) returned: ' .. tostring(v) .. ' (' .. type(v) .. ')' .. (okT and '' or '  [call failed]'))
    local sample = {}
    for i = 1, math.min(#ids, 5) do sample[#sample + 1] = tostring(ids[i]) .. '=' .. (KeyItemName(ids[i]) or '?') end
    if (#sample > 0) then say('First ids: ' .. table.concat(sample, ', ')) end
end

-- /info ki dump : writes key_items.txt (id, name, section) for the current character, so the real
-- temporary / permanent boundary can be worked out from the ids.
function info.KeyItemDump()
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    LoadInfo()
    local ki = name and infoData[name] and infoData[name].keyitems
    if (ki == nil or ki.ids == nil) then
        say('No saved key items for this character yet. Run /info first.')
        return
    end
    ashita.fs.create_dir(infoDir)
    local path = infoDir .. '\\key_items.txt'
    local f = io.open(path, 'w')
    if (not f) then say('Could not write ' .. path) return end
    for _, id in ipairs(ki.ids) do
        f:write(id .. '\t' .. (KeyItemName(id) or '?') .. '\t' .. (KeyItemIsTemp(id) and 'temp' or 'perm') .. '\n')
    end
    f:close()
    say('Wrote ' .. #ki.ids .. ' key items to ' .. path)
end

local function DrawKeyItemSection(title, list, filter)
    local shown = {}
    for _, n in ipairs(list) do
        if (filter == '' or n:lower():find(filter, 1, true)) then shown[#shown + 1] = n end
    end
    imgui.Spacing()
    imgui.Text(title .. ' (' .. #shown .. ')')
    imgui.Separator()
    if (#shown == 0) then
        imgui.TextDisabled(filter ~= '' and 'No matches.' or 'None.')
    else
        for _, n in ipairs(shown) do
            -- Double-click lists the quests and missions that name this key item.
            if (info.guides.DoubleClickRow(n, 'ki' .. title .. n)) then info.guides.OpenKI(n) end
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Double-click to see which quests and missions use it') end
        end
    end
end

local function DrawKeyItems(d)
    local ki = d.keyitems
    if (ki == nil or ki.ids == nil) then
        imgui.TextDisabled('No key item data yet. Run /info on this character.')
        return
    end
    imgui.InputText('Search', kiSearch, 64)
    local filter = (kiSearch[1] or ''):lower()
    local show = { info.kiShowMissing == true }
    if (imgui.Checkbox('Also list key items I don\'t have (named by quests and missions)', show)) then info.kiShowMissing = show[1] end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Adds a "Not owned" list at the bottom. Double-click any key item for its quests and missions.') end

    local temp, perm = {}, {}
    for _, id in ipairs(ki.ids) do
        local name = KeyItemName(id) or ('Key item #' .. id)
        -- Map key items (e.g. "Map of the Valkurm Dunes") are left out of the lists.
        if (not name:lower():find('%f[%a]map%f[%A]')) then
            local list = KeyItemIsTemp(id) and temp or perm
            list[#list + 1] = name
        end
    end
    -- A-Z, ignoring upper/lower case.
    local function ByName(a, b) return a:lower() < b:lower() end
    table.sort(temp, ByName)
    table.sort(perm, ByName)
    DrawKeyItemSection('Temporary', temp, filter)
    DrawKeyItemSection('Permanent', perm, filter)

    -- Key items you don't have yet that a quest or mission page names (search works here too).
    if (info.kiShowMissing) then
        DrawKeyItemSection('Not owned', info.guides.MissingKIs(d), filter)
    end
end
-- ===== end Key Items tab =====

-- ===== Quests / Missions tabs =====
-- Packet 0x056 holds one area's log: 32 bytes of "ongoing" bits at 0x04, 32 bytes of "completed"
-- bits at 0x24, and the area's type word (uint16) at 0x84. It is sent at login and zoning, so zone
-- once after loading the addon. The raw bytes are saved per character in d.logFlags[typeWord].
-- UNVERIFIED: the type words below are from memory (quests 0x80+, missions are a guess). Run
-- /info log and tell me which type words show up if a list is empty or in the wrong area.
-- Type words from the server's 0x056 packets: each quest area has one packet for quests in
-- progress (cur) and one for completed quests (done). Missions are different: completed nation and
-- Zilart missions come in packet 0xD0 (64 bits each), ToAU and WotG in 0xD8, and the current
-- missions are numbers in packet 0xFFFF.
local QuestAreas = {
    { key = 'sandoria', label = 'San d\'Oria', cur = 0x50,  done = 0x90 },
    { key = 'bastok',   label = 'Bastok',      cur = 0x58,  done = 0x98 },
    { key = 'windurst', label = 'Windurst',    cur = 0x60,  done = 0xA0 },
    { key = 'jeuno',    label = 'Jeuno',       cur = 0x68,  done = 0xA8 },
    { key = 'other',    label = 'Other Areas', cur = 0x70,  done = 0xB0 },
    { key = 'outlands', label = 'Outlands',    cur = 0x78,  done = 0xB8 },
    { key = 'toau',     label = 'Aht Urhgan',  cur = 0x80,  done = 0xC0, maxId = 127 },
    { key = 'wotg',     label = 'Crystal War', cur = 0x88,  done = 0xC8 },
    { key = 'abyssea',  label = 'Abyssea',     cur = 0xE0,  done = 0xE8 },
    { key = 'adoulin',  label = 'Adoulin',     cur = 0xF0,  done = 0xF8 },
    { key = 'coalition',label = 'Coalition',   cur = 0x100, done = 0x108 },
}
local MissionAreas = {
    { key = 'sandoria', label = 'San d\'Oria',          doneType = 0xD0, base = 0,   nation = 0 },
    { key = 'bastok',   label = 'Bastok',               doneType = 0xD0, base = 64,  nation = 1 },
    { key = 'windurst', label = 'Windurst',             doneType = 0xD0, base = 128, nation = 2 },
    { key = 'zilart',   label = 'Rise of the Zilart',   doneType = 0xD0, base = 192 },
    { key = 'cop',      label = 'Chains of Promathia' },
    { key = 'toau',     label = 'Treasures of Aht Urhgan', doneType = 0xD8, base = 0 },
    { key = 'wotg',     label = 'Wings of the Goddess',    doneType = 0xD8, base = 64 },
    { key = 'acp',      label = 'A Crystalline Prophecy' },
    { key = 'amk',      label = 'A Moogle Kupo d\'Etat' },
    { key = 'asa',      label = 'A Shantotto Ascension' },
    { key = 'soa',      label = 'Seekers of Adoulin' },
    { key = 'rov',      label = 'Rhapsodies of Vana\'diel' },
}

-- Optional names file: config\addons\infoexporter\log_names.lua, in this form:
--   return { quests = { sandoria = { [0] = 'Name of quest 0', [1] = '...' } }, missions = { ... } }
local logNames = { quests = {}, missions = {} }
local function LoadLogNames()
    -- log_names.lua can sit in config\\addons\\infoexporter or beside infoexporter.lua.
    local paths = { infoDir .. '\\log_names.lua' }
    if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'log_names.lua' end
    for _, path in ipairs(paths) do
        local saved = ReadInfo(path)
        if (type(saved) == 'table') then
            logNames.quests = saved.quests or {}
            logNames.missions = saved.missions or {}
            return
        end
    end
end

local logCache, logOwner, logSavePending = {}, nil, false

function info.SaveLogs()
    logSavePending = false
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name == nil or name == '') then return end
    LoadInfo()
    local d = infoData[name] or { jobs = {}, combat = {}, magic = {}, crafts = {}, updated = os.time() }
    d.logFlags = d.logFlags or {}
    for t, hex in pairs(logCache) do d.logFlags[t] = hex end
    infoData[name] = d
    infoSelected = infoSelected or name
    SaveInfo()
end

local logPackets = {} -- one summary line per 0x056 packet received this session (see /info log)

-- Counts set bits in bytes [from, to] (0-based, inclusive) of a packet string.
local function CountBitsRange(data, from, to)
    local n = 0
    for i = from, math.min(to, #data - 1) do
        local b = data:byte(i + 1)
        while (b > 0) do n = n + (b % 2); b = math.floor(b / 2) end
    end
    return n
end

local function HexRange(data, from, to)
    local parts = {}
    for i = from, math.min(to, #data - 1) do parts[#parts + 1] = string.format('%02X', data:byte(i + 1)) end
    return table.concat(parts, ' ')
end

local function OnLogPacket(e)
    if (e.id ~= 0x056 or type(e.data) ~= 'string') then return end
    if (#logPackets < 60 and #e.data >= 0x26) then
        logPackets[#logPackets + 1] = string.format('#%d type=0x%04X  bits=%d  flags[04-0B]=%s',
            #logPackets + 1, e.data:byte(0x24 + 1) + e.data:byte(0x25 + 1) * 256,
            CountBitsRange(e.data, 0x04, 0x23), HexRange(e.data, 0x04, 0x0B))
    end
    if (#e.data < 0x26) then return end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (name ~= nil and name ~= '') then
        if (logOwner ~= nil and logOwner ~= name) then logCache = {} end
        logOwner = name
    end
    -- Each packet is 32 bytes of flags (0x04-0x23) for one log; the type word is at 0x24.
    local t = e.data:byte(0x24 + 1) + e.data:byte(0x25 + 1) * 256
    logCache[t] = ToHex(e.data:sub(5, 0x24))
    if (not logSavePending) then
        logSavePending = true
        info.SaveLogs:once(2) -- one save after the burst of log packets
    end
end

-- Returns the ids of the set bits in one 32-byte section (0 = ongoing, 1 = completed).
local function LogBits(hex, section)
    local ids = {}
    for i = 0, 31 do
        local p = (section * 32 + i) * 2 + 1
        local b = tonumber(hex:sub(p, p + 1), 16) or 0
        if (b ~= 0) then
            for k = 0, 7 do
                if (bit.band(b, bit.lshift(1, k)) ~= 0) then ids[#ids + 1] = i * 8 + k end
            end
        end
    end
    return ids
end

-- /info log : prints every log type word captured for this character, to check the tables above.
function info.LogDiag()
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    LoadInfo()
    say('Packets 0x056 received this session: ' .. #logPackets)
    for _, line in ipairs(logPackets) do say(line) end
    local raw = infoData[name] and infoData[name].logFlags
    if (raw == nil or next(raw) == nil) then
        say('No quest/mission logs captured yet. Zone or log in again.')
        return
    end
    for _, t in ipairs(SortedKeys(raw)) do
        say(string.format('type 0x%04X: %d bits set', t, #LogBits(raw[t], 0)))
    end
end

-- Sub job unlock: completing either sub job quest ("The Old Lady" = Other Areas quest 10, "Elder
-- Memories" = Other Areas quest 24) unlocks it. Returns true / false from the saved quest log, or
-- nil when the log hasn't been received yet (then the game's own report is used).
function info.SubUnlocked(d)
    local hex = d and d.logFlags and d.logFlags[0xB0] -- Other Areas, completed
    if (hex == nil) then return nil end
    for _, id in ipairs(LogBits(hex, 0)) do
        if (id == 10 or id == 24) then return true end
    end
    return false
end

local LogFilter = { quests = { status = 1, area = 1 }, missions = { status = 1, area = 1 } }
local LogSearch = { quests = { '' }, missions = { '' } }
local StatusOptions = { 'All', 'Current', 'Completed', 'Not started' }

local function DrawFilterCombo(label, options, current)
    local picked = current
    if (imgui.BeginCombo(label, options[current])) then
        for i, o in ipairs(options) do
            if (imgui.Selectable(o, i == current)) then picked = i end
        end
        imgui.EndCombo()
    end
    return picked
end

-- Reads values out of a saved log (hex of packet bytes 0x04-0x23). `off` is the packet offset.
local function LogU32(hex, off)
    if (hex == nil) then return nil end
    local v = 0
    for i = 3, 0, -1 do
        local p = (off - 4 + i) * 2 + 1
        local b = tonumber(hex:sub(p, p + 1), 16)
        if (b == nil) then return nil end
        v = v * 256 + b
    end
    return v
end

-- The current mission (a number) for one mission area, or nil if there isn't one.
-- Layout of packet 0xFFFF: nation 0x04, nation mission 0x08, Zilart 0x0C, CoP 0x10, ACP/AMK/ASA
-- (4 bits each) 0x18, SoA 0x1C, RoV 0x20. ToAU and WotG come in the ToAU quest packet (0x80).
local function CurrentMission(raw, area, hasDone)
    local m = raw[0xFFFF]
    local v
    if (area.key == 'toau' or area.key == 'wotg') then
        local q = raw[0x80]
        v = q and LogU32(q, area.key == 'toau' and 0x18 or 0x1C)
        if (v == nil or v == 0xFFFF or (v == 0 and not hasDone)) then return nil end
        return v
    end
    if (m == nil) then return nil end
    if (area.nation ~= nil) then
        if (LogU32(m, 0x04) ~= area.nation) then return nil end -- only your home nation has one
        v = LogU32(m, 0x08)
        if (v == nil or v == 0xFFFF) then return nil end
        return v
    elseif (area.key == 'zilart') then
        v = LogU32(m, 0x0C)
        if (v == nil or v == 0xFFFF or (v == 0 and not hasDone)) then return nil end
        return v
    elseif (area.key == 'cop') then
        v = LogU32(m, 0x10)
    elseif (area.key == 'acp' or area.key == 'amk' or area.key == 'asa') then
        local w = LogU32(m, 0x18)
        if (w == nil) then return nil end
        local shift = (area.key == 'acp') and 1 or ((area.key == 'amk') and 16 or 256)
        v = math.floor(w / shift) % 16
    elseif (area.key == 'soa') then
        v = LogU32(m, 0x1C)
        if (v ~= nil and v >= 0x6E) then v = math.floor((v - 0x6E) / 2) else v = nil end
        return v
    elseif (area.key == 'rov') then
        v = LogU32(m, 0x20)
        if (v ~= nil and v >= 0x6C) then v = v - 0x6C else v = nil end
        return v
    end
    if (v == nil or v == 0 or v == 0xFFFF) then return nil end
    return v
end

-- Returns the list of { name, done } for one area, following the Status filter (1 all, 2 current,
-- 3 completed, 4 not started).
local function AreaEntries(kind, area, raw, status)
    if (status == 4) then
        -- Not started: every named entry that isn't current or completed and has a HorizonXI wiki
        -- page (entries without one are from expansions that aren't on HorizonXI).
        local inLog = {}
        for _, en in ipairs(AreaEntries(kind, area, raw, 1)) do inLog[en.name] = true end
        local out, seen = {}, {}
        for _, n in pairs(logNames[kind][area.key] or {}) do
            if (n ~= 'None' and not inLog[n] and not seen[n] and info.guides.Find(kind, area.key, n) ~= nil) then
                seen[n] = true
                out[#out + 1] = { name = n, done = false, notStarted = true }
            end
        end
        table.sort(out, function(x, y) return x.name:lower() < y.name:lower() end)
        return out
    end
    local ids = {}
    local names = logNames[kind][area.key] or {}
    local prefix = (kind == 'quests') and 'Quest #' or 'Mission #'
    local function Add(id, done) ids[#ids + 1] = { name = names[id] or (prefix .. id), done = done } end

    if (kind == 'quests') then
        if (status ~= 3 and raw[area.cur]) then
            for _, id in ipairs(LogBits(raw[area.cur], 0)) do
                if (area.maxId == nil or id <= area.maxId) then Add(id, false) end
            end
        end
        if (status ~= 2 and raw[area.done]) then
            for _, id in ipairs(LogBits(raw[area.done], 0)) do
                if (area.maxId == nil or id <= area.maxId) then Add(id, true) end
            end
        end
    else
        local doneIds, hasDone = {}, false
        if (area.doneType ~= nil and raw[area.doneType]) then
            for _, bitIndex in ipairs(LogBits(raw[area.doneType], 0)) do
                if (bitIndex >= area.base and bitIndex < area.base + 64) then
                    doneIds[bitIndex - area.base] = true
                    hasDone = true
                end
            end
        end
        local cur = CurrentMission(raw, area, hasDone)
        if (status ~= 3 and cur ~= nil and not doneIds[cur]) then Add(cur, false) end
        if (status ~= 2) then
            for _, id in ipairs(SortedKeys(doneIds)) do Add(id, true) end
        end
    end
    table.sort(ids, function(x, y) return x.name:lower() < y.name:lower() end)
    return ids
end

local function DrawLog(d, kind, areas)
    info.guides.TakeJump(kind)
    local raw = {}
    for t, hex in pairs(d.logFlags or {}) do raw[t] = hex end
    if (next(raw) == nil) then
        imgui.TextDisabled('No data yet. Open Main Menu > Quests / Missions on this character to receive the logs.')
        return
    end
    local f = LogFilter[kind]
    local areaOptions = { 'All' }
    for _, a in ipairs(areas) do areaOptions[#areaOptions + 1] = a.label end

    f.status = DrawFilterCombo('Status##' .. kind, StatusOptions, f.status)
    f.area = DrawFilterCombo('Nation / Area##' .. kind, areaOptions, f.area)
    imgui.InputText('Search##' .. kind, LogSearch[kind], 64)
    local filter = (LogSearch[kind][1] or ''):lower()
    imgui.Separator()

    local total = 0
    for i, a in ipairs(areas) do
        if (f.area == 1 or f.area - 1 == i) then
            local entries = AreaEntries(kind, a, raw, f.status)
            if (filter ~= '') then
                local kept = {}
                for _, en in ipairs(entries) do
                    if (en.name:lower():find(filter, 1, true)) then kept[#kept + 1] = en end
                end
                entries = kept
            end
            if (#entries > 0) then
                total = total + #entries
                if (f.area == 1) then
                    imgui.Spacing()
                    imgui.Text(a.label .. ' (' .. #entries .. ')')
                    imgui.Separator()
                end
                for _, en in ipairs(entries) do
                    -- Double-click opens the walkthrough from the HorizonXI wiki.
                    if (info.guides.DoubleClickRow(en.name, kind .. a.key .. en.name, info.guides.IsHighlighted(kind, en.name))) then
                        info.guides.OpenEntry(kind, a.key, en.name)
                    end
                    if (imgui.IsItemHovered()) then imgui.SetTooltip('Double-click for the walkthrough') end
                    imgui.SameLine()
                    if (en.notStarted) then
                        imgui.TextDisabled('[Not started]')
                    elseif (en.done) then
                        imgui.TextColored({ 0.4, 1.0, 0.4, 1.0 }, '[Completed]')
                    else
                        imgui.TextColored({ 1.0, 0.65, 0.1, 1.0 }, '[Current]')
                    end
                end
            end
        end
    end
    if (total == 0) then imgui.TextDisabled(filter ~= '' and 'No matches.' or 'Nothing to show for this filter.') end
end
-- ===== end Quests / Missions tabs =====

-- ===== Quest / mission walkthroughs =====
-- Double-click a quest or mission to open its walkthrough (from the HorizonXI wiki, bundled in
-- log_guides.lua). Double-click a key item to see the quests and missions that name it, and click
-- one to jump to it in the Quests or Missions tab. Wrapped in a function to stay under the
-- main chunk's local limit.
info.guides = (function()
    local G = { data = nil, title = nil, missing = nil, ki = nil, jump = nil, highlight = nil,
        lines = {}, logMap = nil, logMapFor = nil, logMapAt = 0, kiIndex = nil }

    local function Load()
        if (G.data ~= nil) then return G.data end
        local paths = {}
        if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'log_guides.lua' end
        paths[#paths + 1] = AshitaCore:GetInstallPath() .. 'addons\\infoexporter\\log_guides.lua'
        for _, path in ipairs(paths) do
            local chunk = loadfile(path)
            if (chunk ~= nil) then
                local ok, t = pcall(chunk)
                if (ok and type(t) == 'table' and type(t.pages) == 'table') then
                    G.data = t
                    return t
                end
            end
        end
        G.data = false
        return false
    end

    -- Lowercase letters and digits only, so "A Sentrys Peril" matches "A Sentry's Peril".
    local function Squash(s) return (tostring(s or ''):lower():gsub('[^%w]', '')) end
    -- Key item names also drop a trailing "(...)" such as "Letter to the Consuls (Bastok)".
    local function SquashKI(s) return Squash((tostring(s or ''):gsub('%s*%b()%s*$', ''))) end

    -- Wiki page title for a log entry, or nil.
    local NATIONS = { sandoria = true, bastok = true, windurst = true }
    local function Find(kind, areaKey, name)
        local g = Load()
        if (not g) then return nil end
        local n = Squash(name)
        local cands = {}
        if (kind == 'quests' and NATIONS[areaKey]) then cands[#cands + 1] = n .. areaKey end
        cands[#cands + 1] = n
        cands[#cands + 1] = (n:gsub('%d+$', ''))
        for nat in pairs(NATIONS) do cands[#cands + 1] = (n:gsub(nat .. '%d*$', '')) end
        local prim = g.keys[kind == 'missions' and 'm' or 'q'] or {}
        local sec = g.keys[kind == 'missions' and 'q' or 'm'] or {}
        for _, c in ipairs(cands) do if (c ~= '' and prim[c]) then return prim[c] end end
        for _, c in ipairs(cands) do if (c ~= '' and sec[c]) then return sec[c] end end
        return nil
    end

    -- Squashed names of the key items this character has.
    local ownedFor, owned = nil, {}
    local function Owned(d)
        local ki = d and d.keyitems
        if (ownedFor ~= ki) then
            ownedFor, owned = ki, {}
            for _, id in ipairs((ki and ki.ids) or {}) do
                local n = KeyItemName(id)
                if (n ~= nil) then owned[SquashKI(n)] = true end
            end
        end
        return owned
    end

    -- One walkthrough window and one key item window: opening another quest / key item replaces
    -- what the window shows. Both can be resized (drag an edge or the corner).
    G.wins, G.kiWins, G.nextId = {}, {}, 0
    local MAX_WINDOWS = 1
    local function Open(title, wantedName)
        local missing = (title == nil) and wantedName or nil
        for _, w in ipairs(G.wins) do
            if (w.title == title and w.missing == missing) then w.focus = true; return end
        end
        local w = { id = 1, title = title, missing = missing, lines = {}, focus = true }
        local g = Load()
        local p = g and title and g.pages[title]
        if (p and p.b) then
            for line in (p.b .. '\n'):gmatch('(.-)\n') do w.lines[#w.lines + 1] = line end
        end
        table.insert(G.wins, w)
        if (#G.wins > MAX_WINDOWS) then table.remove(G.wins, 1) end
    end
    local function OpenKI(name)
        for _, w in ipairs(G.kiWins) do
            if (w.ki == name) then w.focus = true; return end
        end
        table.insert(G.kiWins, { id = 2, ki = name, focus = true })
        if (#G.kiWins > MAX_WINDOWS) then table.remove(G.kiWins, 1) end
    end
    -- New windows open a little down and right of the last one; any window can be resized.
    local function PlaceNext(w, sizeW, sizeH)
        local k = (w.id - 1) % 8
        imgui.SetNextWindowPos({ 120 + k * 30, 90 + k * 30 }, ImGuiCond_FirstUseEver)
        imgui.SetNextWindowSize({ sizeW, sizeH }, ImGuiCond_FirstUseEver)
        if (imgui.SetNextWindowSizeConstraints ~= nil) then
            pcall(imgui.SetNextWindowSizeConstraints, { 260, 160 }, { 4000, 4000 })
        end
        if (w.focus) then
            w.focus = false
            if (imgui.SetNextWindowFocus ~= nil) then imgui.SetNextWindowFocus() end
        end
    end

    -- Page title for a Previous / Next name (a page title, mission name or quest name), or nil.
    local function Resolve(name)
        local g = Load()
        if (not g or name == nil) then return nil end
        if (g.pages[name]) then return name end
        local n = Squash(name)
        for _, c in ipairs({ n, (n:gsub('^the', '')), 'the' .. n }) do
            if (g.keys.q[c]) then return g.keys.q[c] end
            if (g.keys.m[c]) then return g.keys.m[c] end
        end
        return nil
    end

    -- Called by the Quests / Missions list when an entry is double-clicked.
    local function OpenEntry(kind, areaKey, name)
        Open(Find(kind, areaKey, name), name)
    end

    -- Every quest and mission in this character's log: page title -> { kind, name, done }.
    local function LogMap(d, areaLists)
        if (G.logMapFor == d and os.clock() - G.logMapAt < 2 and G.logMap) then return G.logMap end
        local map = {}
        local raw = d and d.logFlags or {}
        if (next(raw) ~= nil) then
            for kind, areas in pairs(areaLists) do
                for _, a in ipairs(areas) do
                    for _, en in ipairs(AreaEntries(kind, a, raw, 1)) do
                        local t = Find(kind, a.key, en.name)
                        if (t ~= nil and (map[t] == nil or en.done)) then
                            map[t] = { kind = kind, name = en.name, done = en.done }
                        end
                    end
                end
            end
        end
        G.logMap, G.logMapFor, G.logMapAt = map, d, os.clock()
        return map
    end

    -- Key item (squashed) -> list of { title, reward }.
    local function KIIndex()
        if (G.kiIndex ~= nil) then return G.kiIndex end
        local idx = {}
        local g = Load()
        if (g) then
            for title, p in pairs(g.pages) do
                for _, k in ipairs(p.k or {}) do
                    local key = SquashKI(k[1])
                    G.kiNames = G.kiNames or {}
                    G.kiNames[key] = G.kiNames[key] or (k[1]:gsub('%s*%b()%s*$', ''):gsub('^"(.*)"$', '%1'))
                    idx[key] = idx[key] or {}
                    table.insert(idx[key], { title = title, reward = k[2] == true })
                end
            end
            for _, list in pairs(idx) do table.sort(list, function(x, y) return x.title < y.title end) end
        end
        G.kiIndex = idx
        return idx
    end

    local function Green(t) imgui.TextColored({ 0.4, 1.0, 0.4, 1.0 }, t) end
    local function Orange(t) imgui.TextColored({ 1.0, 0.65, 0.1, 1.0 }, t) end

    -- A list row that reacts to a double click. Returns true when double-clicked.
    local function DoubleClickRow(label, id, selected)
        local w = imgui.CalcTextSize(label)
        if (type(w) == 'table') then w = w.x or w[1] end
        imgui.Selectable(label .. '##' .. id, selected == true, ImGuiSelectableFlags_AllowDoubleClick or 4, { (w or 100) + 4, 0 })
        return imgui.IsItemHovered() and imgui.IsMouseDoubleClicked(0)
    end

    local function DrawOneGuide(d, w)
        G.title, G.missing, G.lines = w.title, w.missing, w.lines
        PlaceNext(w, 560, 520)
        local open = { true }
        local name = 'Walkthrough##infoguide'
        info.KeepOnTop()
        if (imgui.Begin(name, open)) then
            info.NoteFocus()
          local okB, errB = pcall(function()
            local g = Load()
            if (not g) then
                imgui.TextWrapped('log_guides.lua was not found next to infoexporter.lua.')
            elseif (G.title == nil) then
                imgui.TextWrapped('No HorizonXI wiki walkthrough found for "' .. tostring(G.missing) .. '".')
            else
                local p = g.pages[G.title] or {}
                imgui.TextColored({ 1.0, 0.85, 0.4, 1.0 }, G.title .. (p.n and (': ' .. p.n) or ''))
                imgui.TextDisabled('horizonffxi.wiki/' .. G.title:gsub(' ', '_'))
                imgui.Separator()
                if (p.h and #p.h > 0 and imgui.BeginTable('guidehdr', 2, ImGuiTableFlags_RowBg)) then
                    imgui.TableSetupColumn('Field', ImGuiTableColumnFlags_WidthFixed or 16, 110)
                    imgui.TableSetupColumn('Value')
                    local goTo = nil
                    for fi, f in ipairs(p.h) do
                        imgui.TableNextRow()
                        imgui.TableSetColumnIndex(0); imgui.TextDisabled(f[1])
                        imgui.TableSetColumnIndex(1)
                        -- Previous / Next: each linked page is a button-like row that opens it.
                        local links = (f[1] == 'Previous' and p.pv) or (f[1] == 'Next' and p.nx) or nil
                        local shown = false
                        if (links ~= nil) then
                            for li, name in ipairs(links) do
                                local t = Resolve(name)
                                if (t ~= nil) then
                                    local lp = g.pages[t]
                                    local label = t .. ((lp and lp.n) and (': ' .. lp.n) or '')
                                    if (DoubleClickRow(label .. '  >', 'gl' .. fi .. '_' .. li)) then goTo = t end
                                    if (imgui.IsItemHovered()) then imgui.SetTooltip('Double-click to open this walkthrough') end
                                    shown = true
                                end
                            end
                        end
                        if (not shown) then imgui.TextWrapped(f[2]) end
                    end
                    imgui.EndTable()
                    if (goTo ~= nil) then Open(goTo, goTo) end
                end
                if (p.k and #p.k > 0) then
                    imgui.Spacing()
                    imgui.Text('Key items')
                    imgui.Separator()
                    local have = Owned(d)
                    for i, k in ipairs(p.k) do
                        imgui.Bullet()
                        imgui.SameLine()
                        if (DoubleClickRow(k[1], 'gki' .. i)) then OpenKI(k[1]) end
                        if (imgui.IsItemHovered()) then imgui.SetTooltip('Double-click for every quest and mission that names this key item.') end
                        imgui.SameLine()
                        if (have[SquashKI(k[1])]) then Green('[You have it]') else imgui.TextDisabled('[Not owned]') end
                        if (k[2]) then imgui.SameLine(); imgui.TextDisabled('(reward)') end
                    end
                end
                imgui.Spacing()
                for _, line in ipairs(G.lines) do
                    if (line:sub(1, 1) == '#') then
                        imgui.Spacing()
                        imgui.TextColored({ 0.55, 0.8, 1.0, 1.0 }, line:sub(2))
                        imgui.Separator()
                    else
                        local sp = #(line:match('^( *)') or '')
                        local depth = math.floor(sp / 2)
                        if (depth > 0) then imgui.Indent(depth * 14) end
                        imgui.TextWrapped(line:sub(sp + 1))
                        if (depth > 0) then imgui.Unindent(depth * 14) end
                    end
                end
                imgui.Spacing()
                imgui.TextDisabled('Text from the HorizonXI wiki (CC BY-SA 4.0).')
            end
          end)
          if (not okB) then imgui.TextWrapped('Error: ' .. tostring(errB)) end
        end
        imgui.End()
        return open[1]
    end
    local function DrawGuideWindow(d)
        local keep = {}
        for _, w in ipairs(G.wins) do
            if (DrawOneGuide(d, w)) then keep[#keep + 1] = w end
        end
        -- Windows opened while drawing (Previous / Next) were added to G.wins; keep them too.
        for _, w in ipairs(G.wins) do
            local found = false
            for _, k in ipairs(keep) do if (k == w) then found = true end end
            if (not found and w.focus) then keep[#keep + 1] = w end
        end
        G.wins = keep
        while (#keep > MAX_WINDOWS) do table.remove(keep, 1) end
    end

    local function DrawOneKI(d, w, areaLists)
        G.ki = w.ki
        PlaceNext(w, 460, 320)
        local open = { true }
        info.KeepOnTop()
        if (imgui.Begin('Key item##infokipop', open)) then
            info.NoteFocus()
          local okB, errB = pcall(function()
            imgui.TextColored({ 1.0, 0.85, 0.4, 1.0 }, G.ki)
            local have = Owned(d)[SquashKI(G.ki)]
            imgui.SameLine()
            if (have) then Green('[You have it]') else imgui.TextDisabled('[Not owned]') end
            imgui.Separator()
            local list = (Load() and KIIndex()[SquashKI(G.ki)]) or {}
            if (#list == 0) then
                imgui.TextWrapped('No quest or mission page on the HorizonXI wiki names this key item.')
            else
                imgui.TextDisabled('Click one to find it in the Quests / Missions tab.')
                local map = LogMap(d, areaLists)
                if (imgui.BeginTable('kiquests', 2, ImGuiTableFlags_RowBg)) then
                    imgui.TableSetupColumn('Quest / mission')
                    imgui.TableSetupColumn('Status', ImGuiTableColumnFlags_WidthFixed or 16, 110)
                    for i, e in ipairs(list) do
                        local m = map[e.title]
                        local pg = Load().pages[e.title]
                        local label = e.title .. ((pg and pg.n) and (': ' .. pg.n) or '')
                        imgui.TableNextRow()
                        imgui.TableSetColumnIndex(0)
                        if (imgui.Selectable(label .. (e.reward and '  (reward)' or '') .. '##kiq' .. i)) then
                            if (m ~= nil) then
                                G.jump = { kind = m.kind, name = m.name }
                                G.highlight = { kind = m.kind, name = m.name }
                            end
                            Open(e.title, e.title) -- show its walkthrough too
                        end
                        imgui.TableSetColumnIndex(1)
                        if (m == nil) then imgui.TextDisabled('Not started')
                        elseif (m.done) then Green('Completed')
                        else Orange('Current') end
                    end
                    imgui.EndTable()
                end
            end
          end)
          if (not okB) then imgui.TextWrapped('Error: ' .. tostring(errB)) end
        end
        imgui.End()
        return open[1]
    end
    local function DrawKIWindow(d, areaLists)
        local keep = {}
        for _, w in ipairs(G.kiWins) do
            if (DrawOneKI(d, w, areaLists)) then keep[#keep + 1] = w end
        end
        for _, w in ipairs(G.kiWins) do
            local found = false
            for _, k in ipairs(keep) do if (k == w) then found = true end end
            if (not found and w.focus) then keep[#keep + 1] = w end
        end
        G.kiWins = keep
        while (#keep > MAX_WINDOWS) do table.remove(keep, 1) end
    end

    -- Tab flag for the Quests / Missions tab: selected once after a jump.
    local function TabFlags(kind)
        if (G.jump ~= nil and G.jump.kind == kind) then return ImGuiTabItemFlags_SetSelected or 2 end
        return 0
    end
    -- Called at the top of DrawLog: applies a pending jump to the filters.
    local function TakeJump(kind)
        if (G.jump == nil or G.jump.kind ~= kind) then return end
        LogSearch[kind][1] = G.jump.name
        LogFilter[kind].status, LogFilter[kind].area = 1, 1
        G.jump = nil
    end
    local function IsHighlighted(kind, name)
        return G.highlight ~= nil and G.highlight.kind == kind and G.highlight.name == name
    end

    return { OpenEntry = OpenEntry, DrawGuideWindow = DrawGuideWindow, DrawKIWindow = DrawKIWindow,
        OpenKI = OpenKI, TabFlags = TabFlags, TakeJump = TakeJump,
        IsHighlighted = IsHighlighted, DoubleClickRow = DoubleClickRow, Find = Find,
        Has = function(name) return Load() and KIIndex()[SquashKI(name)] ~= nil end,
        -- Key items named by quest / mission pages that this character doesn't have (display names).
        MissingKIs = function(d)
            if (not Load()) then return {} end
            local idx, have, out = KIIndex(), Owned(d), {}
            for key, name in pairs(G.kiNames or {}) do
                if (idx[key] ~= nil and not have[key]) then out[#out + 1] = name end
            end
            table.sort(out, function(x, y) return x:lower() < y:lower() end)
            return out
        end }
end)()
-- ===== end Quest / mission walkthroughs =====

-- ===== Items tab =====
-- Wrapped in its own function so its locals do not count toward the 200 local limit of the main chunk.
local Items = (function()
-- Works like the Find addon: every character's bags are saved to their own file (under
-- config\addons\infoexporter\items\) and this tab searches them. The saved list is refreshed a few
-- seconds after your inventory changes and after zoning. Items stored on storage slips are listed
-- too, using the slips.lua that ships next to infoexporter.lua.
local ITEMS_LANG = 1
local ITEMS_ALL = 'All Characters'
local ITEMS_SAVE_DELAY = 3  -- seconds without inventory packets before saving
local ITEMS_ZONE_DELAY = 15 -- seconds to let containers load after zoning
local ItemsStorages = {
    { id = 0, name = 'Inventory' }, { id = 1, name = 'Safe' }, { id = 2, name = 'Storage' },
    { id = 3, name = 'Temporary' }, { id = 4, name = 'Locker' }, { id = 5, name = 'Satchel' },
    { id = 6, name = 'Sack' }, { id = 7, name = 'Case' }, { id = 8, name = 'Wardrobe' },
    { id = 9, name = 'Safe 2' }, { id = 10, name = 'Wardrobe 2' }, { id = 11, name = 'Wardrobe 3' },
    { id = 12, name = 'Wardrobe 4' }, { id = 13, name = 'Wardrobe 5' }, { id = 14, name = 'Wardrobe 6' },
    { id = 15, name = 'Wardrobe 7' }, { id = 16, name = 'Wardrobe 8' },
}
local itemsDirBare = infoDir .. '\\items'
local itemsDir = itemsDirBare .. '\\'
local itemsIndexFile = itemsDir .. 'characters.txt'
local itemsSaveAt = nil -- os.clock() time of the next pending save

local ItemsUI = {
    search = { '' }, useDesc = { false }, job = 0, character = nil, slot = 0, level = { '' },
    characters = {}, cache = {}, results = {}, total = 0, dirty = true,
}

local itemSlips = nil -- table from slips.lua, or false if it could not be found
-- slips.lua ships in infoexporter's own folder (no Find addon needed).
local function ItemsLoadSlips()
    if (itemSlips ~= nil) then return itemSlips end
    local paths = {}
    if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'slips.lua' end
    paths[#paths + 1] = AshitaCore:GetInstallPath() .. 'addons\\infoexporter\\slips.lua'
    for _, path in ipairs(paths) do
        local chunk = loadfile(path)
        if (chunk ~= nil) then
            local ok, t = pcall(chunk)
            if (ok and type(t) == 'table' and type(t.items) == 'table') then
                itemSlips = t
                return itemSlips
            end
        end
    end
    itemSlips = false
    return itemSlips
end

-- Returns the logged in character's name, or nil if not fully in game.
local function ItemsPlayerName()
    local ok, name = pcall(function()
        local mem = AshitaCore:GetMemoryManager()
        local player = mem:GetPlayer()
        if (player:GetLoginStatus() ~= 2 or player:GetIsZoning() ~= 0) then return nil end
        return mem:GetParty():GetMemberName(0)
    end)
    if (not ok or name == nil or name == '') then return nil end
    return name
end

local function ItemsReadCharacters()
    local list = {}
    local f = io.open(itemsIndexFile, 'r')
    if (f == nil) then return list end
    for line in f:lines() do
        if (line ~= '') then list[#list + 1] = line end
    end
    f:close()
    table.sort(list)
    return list
end

local function ItemsWriteFile(path, lines)
    local tmp = path .. '.tmp'
    local f = io.open(tmp, 'w')
    if (f == nil) then return false end
    f:write(table.concat(lines, '\n'), '\n')
    f:close()
    os.remove(path)
    return os.rename(tmp, path) ~= nil
end

local function ItemsRegisterCharacter(name)
    local list = ItemsReadCharacters()
    for _, v in ipairs(list) do
        if (v == name) then return end
    end
    list[#list + 1] = name
    table.sort(list)
    ItemsWriteFile(itemsIndexFile, list)
end

-- Byte `idx` (1-based) of an item's extra data, whether the client gives a string or a table.
local function ItemsExtraByte(extra, idx)
    if (type(extra) == 'string') then return extra:byte(idx) end
    if (type(extra) == 'table') then return extra[idx] or extra[idx - 1] end
    return nil
end

-- Reads every container (and storage slip) into a flat list of { location, id, count, name }.
local function ItemsScan()
    local inventory = AshitaCore:GetMemoryManager():GetInventory()
    local resources = AshitaCore:GetResourceManager()
    local slips = ItemsLoadSlips()
    local items, lookup, storageSlips = {}, {}, {}

    local function add(location, item, count)
        local key = location .. ':' .. item.Id
        if (lookup[key] == nil) then
            lookup[key] = { location = location, id = item.Id, count = 0, name = item.Name[ITEMS_LANG] or ('Item #' .. item.Id) }
            items[#items + 1] = lookup[key]
        end
        lookup[key].count = lookup[key].count + count
    end

    for _, v in ipairs(ItemsStorages) do
        for j = 0, inventory:GetContainerCountMax(v.id), 1 do
            local entry = inventory:GetContainerItem(v.id, j)
            if (entry ~= nil and entry.Id ~= 0 and entry.Id ~= 65535) then
                local item = resources:GetItemById(entry.Id)
                if (item ~= nil) then
                    local count = 1
                    if (entry.Count ~= nil and item.StackSize > 1) then count = entry.Count end
                    add(v.name, item, count)
                    if (slips and slips.items[item.Id] ~= nil) then
                        storageSlips[#storageSlips + 1] = { item = item, extra = entry.Extra, location = v.name }
                    end
                end
            end
        end
    end

    -- Items stored on slips are flagged as bits in the slip's extra data.
    for _, s in ipairs(storageSlips) do
        for i, slipItemID in ipairs(slips.items[s.item.Id]) do
            local byte = ItemsExtraByte(s.extra, math.floor((i - 1) / 8) + 1)
            if (byte ~= nil) then
                if (byte < 0) then byte = byte + 256 end
                if (math.floor(byte / 2 ^ ((i - 1) % 8)) % 2 == 1) then
                    local slipItem = resources:GetItemById(slipItemID)
                    if (slipItem ~= nil) then
                        add(string.format('%s (%s)', s.item.Name[ITEMS_LANG] or 'Slip', s.location), slipItem, 1)
                    end
                end
            end
        end
    end
    return items
end

-- File format: first line is the timestamp, then tab separated location, item id, count, item name.
local function ItemsSave()
    local name = ItemsPlayerName()
    if (name == nil) then return false end

    local ok, items = pcall(ItemsScan)
    -- Never overwrite a good file with an unloaded inventory.
    if (not ok or #items == 0) then return false end

    local lines = { '#updated\t' .. os.date('%Y-%m-%d %H:%M') }
    for _, v in ipairs(items) do
        lines[#lines + 1] = string.format('%s\t%d\t%d\t%s', v.location, v.id, v.count, v.name)
    end

    ashita.fs.create_dir(infoDir)
    ashita.fs.create_dir(itemsDirBare)
    if (not ItemsWriteFile(itemsDir .. name .. '.txt', lines)) then return false end
    ItemsRegisterCharacter(name)

    ItemsUI.cache[name] = nil
    ItemsUI.characters = ItemsReadCharacters()
    ItemsUI.dirty = true
    return true
end

local function ItemsLoadCharacter(name)
    if (ItemsUI.cache[name] ~= nil) then return ItemsUI.cache[name] end
    local data = { updated = 'never', items = {} }
    local f = io.open(itemsDir .. name .. '.txt', 'r')
    if (f ~= nil) then
        for line in f:lines() do
            local updated = line:match('^#updated\t(.*)$')
            if (updated ~= nil) then
                data.updated = updated
            else
                local location, id, count, itemName = line:match('^([^\t]*)\t(%d+)\t(%d+)\t(.*)$')
                if (location ~= nil) then
                    data.items[#data.items + 1] = { location = location, id = tonumber(id), count = tonumber(count), name = itemName }
                end
            end
        end
        f:close()
    end
    ItemsUI.cache[name] = data
    return data
end

-- ----- search -----
local function ItemsMatches(entry, query, useDescription)
    if (query == '') then return true end
    if (entry.name:lower():find(query, 1, true)) then return true end

    local item = AshitaCore:GetResourceManager():GetItemById(entry.id)
    if (item == nil) then return false end

    local fields = { item.LogNameSingular, item.LogNamePlural }
    if (useDescription) then fields[#fields + 1] = item.Description end
    for _, field in pairs(fields) do
        local ok, text = pcall(function() return field[ITEMS_LANG] end)
        if (ok and text ~= nil and text:lower():find(query, 1, true)) then return true end
    end
    return false
end

local ItemJobs = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG',
    'SAM', 'NIN', 'DRG', 'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' }
local ItemSlots = { 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet',
    'Neck', 'Waist', 'Ear', 'Ear', 'Ring', 'Ring', 'Back' }
local ItemElements = { 'Fire', 'Ice', 'Wind', 'Earth', 'Lightning', 'Water', 'Light', 'Dark' }

-- True if the item is equipment the given job can use (0 = no filter).
local function ItemsMatchesJob(entry, job)
    if (job == 0) then return true end
    local item = AshitaCore:GetResourceManager():GetItemById(entry.id)
    if (item == nil or item.Slots == 0) then return false end
    return bit.band(item.Jobs, bit.lshift(1, job)) ~= 0
end

-- Equipment slot filter: { label, slot bit mask } (bits match ItemSlots). 0 = no filter.
local ItemSlotFilters = {
    { 'Any equipment', 0xFFFF }, { 'Main', 0x1 }, { 'Sub', 0x2 }, { 'Range', 0x4 }, { 'Ammo', 0x8 },
    { 'Head', 0x10 }, { 'Body', 0x20 }, { 'Hands', 0x40 }, { 'Legs', 0x80 }, { 'Feet', 0x100 },
    { 'Neck', 0x200 }, { 'Waist', 0x400 }, { 'Ear', 0x1800 }, { 'Ring', 0x6000 }, { 'Back', 0x8000 },
}

-- Level range box: "30-40" or "75". Returns lo, hi, or nil when empty or unreadable.
local function ItemsLevelRange()
    local t = ItemsUI.level[1]
    local a, b = t:match('^%s*(%d+)%s*%-%s*(%d+)%s*$')
    if (a) then
        a, b = tonumber(a), tonumber(b)
        if (a > b) then a, b = b, a end
        return a, b
    end
    a = t:match('^%s*(%d+)%s*$')
    if (a) then return tonumber(a), tonumber(a) end
    return nil
end

-- True if the item passes the slot and level filters (both off = everything passes).
local function ItemsMatchesGear(entry, slot, lo, hi)
    if (slot == 0 and lo == nil) then return true end
    local item = AshitaCore:GetResourceManager():GetItemById(entry.id)
    if (item == nil or item.Slots == 0) then return false end
    if (slot ~= 0 and bit.band(item.Slots, ItemSlotFilters[slot][2]) == 0) then return false end
    if (lo ~= nil and (item.Level < lo or item.Level > hi)) then return false end
    return true
end

local function ItemsUpdateResults()
    local query = ItemsUI.search[1]:lower()
    local names = (ItemsUI.character == ITEMS_ALL) and ItemsUI.characters or { ItemsUI.character }
    local lo, hi = ItemsLevelRange()

    ItemsUI.results = {}
    ItemsUI.total = 0
    for _, name in ipairs(names) do
        for _, entry in ipairs(ItemsLoadCharacter(name).items) do
            if (ItemsMatchesJob(entry, ItemsUI.job) and ItemsMatchesGear(entry, ItemsUI.slot, lo, hi)
                and ItemsMatches(entry, query, ItemsUI.useDesc[1])) then
                ItemsUI.results[#ItemsUI.results + 1] = { character = name, entry = entry }
                ItemsUI.total = ItemsUI.total + entry.count
            end
        end
    end

    table.sort(ItemsUI.results, function(a, b)
        if (a.entry.name ~= b.entry.name) then return a.entry.name < b.entry.name end
        if (a.character ~= b.character) then return a.character < b.character end
        return a.entry.location < b.entry.location
    end)
    ItemsUI.dirty = false
end

local function ItemsRefresh()
    ItemsSave()
    ItemsUI.cache = {}
    ItemsUI.characters = ItemsReadCharacters()
    ItemsUI.dirty = true
end

-- ----- item tooltip -----
-- Replaces the game's element icons and strips bytes ImGui cannot draw.
local function ItemsCleanText(text)
    text = text:gsub('\239([\31-\38])', function(c) return ItemElements[c:byte() - 30] end)
    text = text:gsub('\129\96', '~')
    text = text:gsub('[\128-\255]+', '')
    return text
end

local ITEM_JOB_COLOR = { 0.30, 1.00, 0.35, 1.0 } -- your current job
local ITEM_RARE_COLOR = { 0.20, 0.72, 0.28, 1.0 }
local ITEM_EX_COLOR = { 0.90, 0.72, 0.10, 1.0 }

-- Lists the jobs for an item, lighting up your current main job.
local function ItemsDrawJobs(mask)
    local current = AshitaCore:GetMemoryManager():GetPlayer():GetMainJob()
    local list = {}
    for i, name in ipairs(ItemJobs) do
        if (bit.band(mask, bit.lshift(1, i)) ~= 0) then list[#list + 1] = { id = i, name = name } end
    end
    if (#list == #ItemJobs) then
        imgui.TextColored(ITEM_JOB_COLOR, 'All Jobs')
        return
    end

    -- Each job is its own text item, so wrap the line by hand.
    local maxWidth = imgui.GetFontSize() * 25
    local space = imgui.CalcTextSize(' ')
    local used = 0
    for _, job in ipairs(list) do
        local width = imgui.CalcTextSize(job.name)
        if (used > 0 and used + space + width <= maxWidth) then
            imgui.SameLine(0, space)
            used = used + space + width
        else
            used = width
        end
        if (job.id == current) then
            imgui.TextColored(ITEM_JOB_COLOR, job.name)
        else
            imgui.TextUnformatted(job.name)
        end
    end
end

local function ItemsSlotText(mask)
    local list, seen = {}, {}
    for i, name in ipairs(ItemSlots) do
        if (bit.band(mask, bit.lshift(1, i - 1)) ~= 0 and not seen[name]) then
            list[#list + 1] = name
            seen[name] = true
        end
    end
    return table.concat(list, ' / ')
end

-- Draws a round, glossy icon with a short label in the middle.
local function ItemsDrawOrb(label, color)
    local size = imgui.GetFontSize() + 5
    local radius = size / 2
    local x, y = imgui.GetCursorScreenPos()
    local cx, cy = x + radius, y + radius
    local draw = imgui.GetWindowDrawList()
    local rim = { color[1] * 0.45, color[2] * 0.45, color[3] * 0.45, 1.0 }

    draw:AddCircleFilled({ cx, cy }, radius, imgui.GetColorU32(rim), 24)
    draw:AddCircleFilled({ cx, cy }, radius - 1.5, imgui.GetColorU32(color), 24)
    draw:AddCircleFilled({ cx - radius * 0.2, cy - radius * 0.35 }, radius * 0.4, imgui.GetColorU32({ 1.0, 1.0, 1.0, 0.30 }), 16)

    local w, h = imgui.CalcTextSize(label)
    local tx, ty = math.floor(cx - w / 2 + 0.5), math.floor(cy - h / 2 + 0.5)
    draw:AddText({ tx + 1, ty + 1 }, imgui.GetColorU32({ 0.0, 0.0, 0.0, 0.9 }), label)
    draw:AddText({ tx, ty }, imgui.GetColorU32({ 1.0, 1.0, 1.0, 1.0 }), label)

    -- Reserve the space so the next line does not overlap the icon.
    imgui.Dummy({ size, size })
end

-- TextUnformatted is used so '%' in descriptions is shown as is.
local function ItemsDrawTooltip(entry)
    local item = AshitaCore:GetResourceManager():GetItemById(entry.id)
    if (item == nil) then return end

    imgui.BeginTooltip()
    imgui.PushTextWrapPos(imgui.GetFontSize() * 25)
    imgui.TextColored({ 1.0, 0.85, 0.4, 1.0 }, entry.name)

    local isRare = (bit.band(item.Flags, 0x8000) ~= 0)
    local isEx = (bit.band(item.Flags, 0x4000) ~= 0)
    if (isRare) then ItemsDrawOrb('R', ITEM_RARE_COLOR) end
    if (isEx) then
        if (isRare) then imgui.SameLine() end
        ItemsDrawOrb('Ex', ITEM_EX_COLOR)
    end

    local isEquipment = (item.Slots ~= 0 and item.Jobs ~= 0)
    if (isEquipment) then imgui.TextUnformatted('Slot: ' .. ItemsSlotText(item.Slots)) end

    local description = item.Description ~= nil and item.Description[ITEMS_LANG] or nil
    if (description ~= nil and description ~= '') then
        imgui.Separator()
        imgui.TextUnformatted(ItemsCleanText(description))
    end

    if (isEquipment) then
        imgui.Separator()
        local level = string.format('Lv.%d', item.Level)
        if (item.ItemLevel ~= nil and item.ItemLevel > 0) then
            level = level .. string.format('  Item Level %d', item.ItemLevel)
        end
        imgui.TextUnformatted(level)
        ItemsDrawJobs(item.Jobs)
    elseif (item.StackSize > 1) then
        imgui.TextUnformatted(string.format('Stack size: %d', item.StackSize))
    end

    imgui.PopTextWrapPos()
    imgui.EndTooltip()
end

local function ItemsDrawResults()
    local showCharacter = (ItemsUI.character == ITEMS_ALL)
    local columns = showCharacter and 4 or 3
    local flags = bit.bor(ImGuiTableFlags_ScrollY, ImGuiTableFlags_RowBg, ImGuiTableFlags_Borders, ImGuiTableFlags_Resizable)

    -- Separate ids so each layout keeps its own column widths.
    if (imgui.BeginTable('##items_results' .. columns, columns, flags, { 0, 0 })) then
        imgui.TableSetupScrollFreeze(0, 1)
        imgui.TableSetupColumn('Item')
        if (showCharacter) then imgui.TableSetupColumn('Character') end
        imgui.TableSetupColumn('Location')
        imgui.TableSetupColumn('Qty', ImGuiTableColumnFlags_WidthFixed, 40)
        imgui.TableHeadersRow()

        for i, row in ipairs(ItemsUI.results) do
            imgui.TableNextRow()
            imgui.TableNextColumn()
            imgui.Selectable(string.format('%s##itemrow%d', row.entry.name, i), false, ImGuiSelectableFlags_SpanAllColumns)
            if (imgui.IsItemHovered()) then pcall(ItemsDrawTooltip, row.entry) end
            if (showCharacter) then
                imgui.TableNextColumn()
                imgui.Text(row.character)
            end
            imgui.TableNextColumn()
            imgui.Text(row.entry.location)
            imgui.TableNextColumn()
            imgui.Text(tostring(row.entry.count))
        end
        imgui.EndTable()
    end
end

local function DrawItems()
    if (ItemsUI.character == nil) then
        ItemsUI.characters = ItemsReadCharacters()
        ItemsUI.character = ItemsPlayerName() or ITEMS_ALL
        ItemsUI.dirty = true
    end

    imgui.SetNextItemWidth(200)
    if (imgui.BeginCombo('Character##itemschar', ItemsUI.character)) then
        if (imgui.Selectable(ITEMS_ALL, ItemsUI.character == ITEMS_ALL)) then ItemsUI.character = ITEMS_ALL; ItemsUI.dirty = true end
        for _, name in ipairs(ItemsUI.characters) do
            if (imgui.Selectable(name, ItemsUI.character == name)) then ItemsUI.character = name; ItemsUI.dirty = true end
        end
        imgui.EndCombo()
    end
    imgui.SameLine()
    if (imgui.Button('Refresh##items')) then ItemsRefresh() end

    imgui.SetNextItemWidth(200)
    if (imgui.InputText('Search##items', ItemsUI.search, 256)) then ItemsUI.dirty = true end
    imgui.SameLine()
    if (imgui.Checkbox('Descriptions##items', ItemsUI.useDesc)) then ItemsUI.dirty = true end

    imgui.SetNextItemWidth(200)
    if (imgui.BeginCombo('Job##items', ItemJobs[ItemsUI.job] or 'All')) then
        if (imgui.Selectable('All', ItemsUI.job == 0)) then ItemsUI.job = 0; ItemsUI.dirty = true end
        for id, name in ipairs(ItemJobs) do
            if (imgui.Selectable(name, ItemsUI.job == id)) then ItemsUI.job = id; ItemsUI.dirty = true end
        end
        imgui.EndCombo()
    end
    -- Slot and item level sit on their own row under Job.
    imgui.SetNextItemWidth(140)
    if (imgui.BeginCombo('Slot##items', ItemsUI.slot == 0 and 'All items' or ItemSlotFilters[ItemsUI.slot][1])) then
        if (imgui.Selectable('All items##itemslotall', ItemsUI.slot == 0)) then ItemsUI.slot = 0; ItemsUI.dirty = true end
        for i, sf in ipairs(ItemSlotFilters) do
            if (imgui.Selectable(sf[1] .. '##itemslot' .. i, ItemsUI.slot == i)) then ItemsUI.slot = i; ItemsUI.dirty = true end
        end
        imgui.EndCombo()
    end
    imgui.SameLine()
    imgui.SetNextItemWidth(70)
    if (imgui.InputText('Item level##items', ItemsUI.level, 16)) then ItemsUI.dirty = true end
    imgui.SameLine()
    if (ItemsUI.level[1]:gsub('%s', '') ~= '' and ItemsLevelRange() == nil) then
        imgui.TextColored({ 1.0, 0.5, 0.4, 1.0 }, 'type like 30-40 or 75')
    else
        imgui.TextDisabled('like 30-40 or 75')
    end

    if (#ItemsUI.characters == 0) then
        imgui.TextDisabled('No item data saved yet. Click Refresh while logged in on a character.')
        return
    end
    if (ItemsUI.dirty) then ItemsUpdateResults() end

    local status = string.format('%d entries, %d items', #ItemsUI.results, ItemsUI.total)
    if (ItemsUI.character ~= ITEMS_ALL) then
        status = status .. '  |  saved ' .. ItemsLoadCharacter(ItemsUI.character).updated
    end
    imgui.Text(status)
    if (ItemsLoadSlips() == false) then
        imgui.TextDisabled('Items on storage slips are not listed: slips.lua was not found (it should be next to infoexporter.lua).')
    end
    imgui.Separator()
    ItemsDrawResults()
end

-- ----- saving -----
local function ItemsOnLoad()
    ItemsUI.characters = ItemsReadCharacters()
    itemsSaveAt = os.clock() + ITEMS_SAVE_DELAY
end

local function ItemsOnPacket(e)
    if (e.id == 0x00A) then
        itemsSaveAt = os.clock() + ITEMS_ZONE_DELAY -- zone in
    elseif (e.id == 0x00B) then
        itemsSaveAt = nil -- zone out / logout: containers are about to be cleared
    elseif (e.id == 0x01D or e.id == 0x01E or e.id == 0x01F or e.id == 0x020) then
        -- Inventory changed. Never shorten a pending zone delay.
        itemsSaveAt = math.max(itemsSaveAt or 0, os.clock() + ITEMS_SAVE_DELAY)
    end
end

local function ItemsTick()
    if (itemsSaveAt ~= nil and os.clock() >= itemsSaveAt) then
        local ok, saved = pcall(ItemsSave)
        if (ok and saved) then itemsSaveAt = nil else itemsSaveAt = os.clock() + ITEMS_SAVE_DELAY end
    end
end

local function ItemsOnUnload()
    pcall(ItemsSave)
end

local function ItemsSetSearch(text)
    ItemsUI.search[1] = text or ''
    ItemsUI.dirty = true
end

return { Draw = DrawItems, SetSearch = ItemsSetSearch, OnLoad = ItemsOnLoad, OnPacket = ItemsOnPacket, Tick = ItemsTick, OnUnload = ItemsOnUnload }
end)()
-- ===== end Items tab =====

-- ===== Auto-translate =====
-- Auto-translate phrases for LFP messages, done the same way as xmacro: the game stores a phrase
-- as 6 bytes, 0xFD 0x02 0x02 <id high> <id low> 0xFD, and atlist.lua (the same file xmacro ships,
-- from Windower's public resource data) lists every English phrase with its id. In a message,
-- {Phrase} is sent as that phrase (case doesn't matter; {jobs} and {main} are filled in first).
info.autotrans = (function()
    local T = { list = nil, map = nil, cats = {}, search = { '' }, cat = 0, failed = nil }

    local function Code(id) return string.char(0xFD, 0x02, 0x02, math.floor(id / 256), id % 256, 0xFD) end

    local function Load()
        if (T.list ~= nil) then return T.list end
        T.list, T.map = {}, {}
        local paths = {}
        if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'atlist.lua' end
        paths[#paths + 1] = AshitaCore:GetInstallPath() .. 'addons\\infoexporter\\atlist.lua'
        for _, path in ipairs(paths) do
            local chunk = loadfile(path)
            if (chunk ~= nil) then
                local ok, data = pcall(chunk)
                if (ok and type(data) == 'table' and type(data.phrases) == 'table') then
                    T.cats = data.categories or {}
                    for _, e in ipairs(data.phrases) do
                        -- A low byte of 0 would end the chat text early, so those phrases are skipped.
                        if (e[1] % 256 ~= 0) then
                            T.list[#T.list + 1] = e
                            T.map[e[2]:lower()] = T.map[e[2]:lower()] or Code(e[1])
                        end
                    end
                    return T.list
                end
            end
        end
        T.failed = 'atlist.lua was not found next to infoexporter.lua.'
        return T.list
    end

    -- Replaces each known {Phrase} with its auto-translate code. Unknown tags are left as typed.
    local function Convert(msg)
        if (not msg:find('{', 1, true)) then return msg end
        Load()
        return (msg:gsub('{([^{}\r\n]+)}', function(n)
            return T.map[n:lower():gsub('^%s+', ''):gsub('%s+$', '')]
        end))
    end

    -- Phrase picker for the LFP tab: pick a category and/or search, click a phrase to add it.
    local function DrawPicker(target)
        Load()
        imgui.Text('Auto-translate')
        imgui.SameLine()
        imgui.TextDisabled('(click a phrase to add it as {Phrase}; it is sent as auto-translate)')
        if (T.failed) then imgui.TextDisabled(T.failed) return end
        imgui.SetNextItemWidth(170)
        if (imgui.BeginCombo('##lfpatcat', T.cat == 0 and 'All categories' or (T.cats[T.cat] or '?'))) then
            if (imgui.Selectable('All categories', T.cat == 0)) then T.cat = 0 end
            for _, k in ipairs(SortedKeys(T.cats)) do
                if (imgui.Selectable(T.cats[k] .. '##lfpatc' .. k, T.cat == k)) then T.cat = k end
            end
            imgui.EndCombo()
        end
        imgui.SameLine()
        imgui.SetNextItemWidth(200)
        imgui.InputText('Search phrases##lfpat', T.search, 64)
        local q = (T.search[1] or ''):lower()
        if (q == '' and T.cat == 0) then
            imgui.TextDisabled('Pick a category or type to search, e.g. "party", "looking", "level".')
            return
        end
        local shown = 0
        if (info.BeginChild('lfpatlist', { 0, 120 }, true)) then
            for _, e in ipairs(T.list) do
                if ((T.cat == 0 or e[3] == T.cat) and (q == '' or e[2]:lower():find(q, 1, true))) then
                    shown = shown + 1
                    if (imgui.Selectable(e[2] .. '##lfpat' .. e[1])) then
                        local cur = target[1] or ''
                        target[1] = cur .. ((cur ~= '' and not cur:find('%s$')) and ' ' or '') .. '{' .. e[2] .. '}'
                    end
                    if (shown >= 80) then break end
                end
            end
            if (shown == 0) then imgui.TextDisabled('No phrases match.') end
        end
        imgui.EndChild()
    end

    return { Convert = Convert, DrawPicker = DrawPicker }
end)()
-- ===== end Auto-translate =====

-- ===== Looking for Party tab =====
-- Builds a "looking for party" message from the jobs you pick (with their real levels) and sends it
-- to the chat channels you tick. A message is only ever sent when you click Send: there is no
-- auto-repeat or timer, so it stays within HorizonXI's rules against automation. Saved sets are kept
-- per character in lfp_settings.lua. Kept inside one table (not new locals) because the main chunk
-- is close to Lua's 200 local limit.
info.lfp = (function()
local LFP_FILE = infoDir .. '\\lfp_settings.lua'

-- Default common messages (you can add, edit and remove your own in the tab; those are saved
-- under '__templates' in lfp_settings.lua). {jobs} becomes the picked jobs with levels (e.g. WAR75/NIN37), {main} your current main job.
local TEMPLATES = {
    '{jobs} LFP',
    '{jobs} looking for party, can join now',
    '{jobs} LFG for exp party, ready to go',
    'LFP {jobs}, send me a /tell!',
    '{jobs} LFG for missions / quests / NMs',
    '{jobs} LFG, can travel to you',
    'Hi! {jobs} here, do you have room in your party?',
    'Hello, do you need a {main}? Can join right away',
}

-- Separators to put between jobs in {jobs}: { label shown, text used }. The pick is saved under
-- '__separator' in lfp_settings.lua.
local SEPARATORS = {
    { 'Slash  (NIN28/THF16)', '/' }, { 'Space  (NIN28 THF16)', ' ' }, { 'Dash  (NIN28-THF16)', '-' },
    { 'Comma + or  (NIN28, THF16, or WAR75)', ', ', true }, { 'Spaced slash  (NIN28 / THF16)', ' / ' },
}

-- { label, command, key }
local CHANNELS = {
    { 'Say', '/s', 'say' }, { 'Party', '/p', 'party' }, { 'Linkshell', '/l', 'ls' },
    { 'Linkshell2', '/l2', 'ls2' }, { 'Shout', '/sh', 'shout' }, { 'Yell', '/yell', 'yell' },
    { 'Tell', '/t', 'tell' },
}

local S = {
    loaded = false, all = {},
    jobs = {},                -- [jobId] = true
    channels = {},            -- [key] = true
    template = 1,
    message = { TEMPLATES[1] },
    tellTarget = { '' },
    setName = { '' },
    lastSend = 0, -- os.clock() time when the next send is allowed
    status = nil,
}

local function CharName()
    local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (nm == nil or nm == '') then return nil end
    return nm
end

local function Load()
    S.loaded = true
    local saved = ReadInfo(LFP_FILE)
    S.all = (type(saved) == 'table') and saved or {}
end

local function Save()
    ashita.fs.create_dir(infoDir)
    local f = io.open(LFP_FILE, 'w')
    if (not f) then S.status = 'Could not save lfp_settings.lua'; return end
    f:write('return ' .. Serialize(S.all))
    f:close()
end

-- The template list in use: your saved list, or a copy of the defaults.
local function Templates()
    if (type(S.all.__templates) ~= 'table') then
        local t = {}
        for i, v in ipairs(TEMPLATES) do t[i] = v end
        return t, false
    end
    return S.all.__templates, true
end

local function SetTemplates(t)
    S.all.__templates = t
    Save()
end

local function CharSets(name)
    S.all[name] = S.all[name] or {}
    S.all[name].sets = S.all[name].sets or {}
    return S.all[name].sets
end

local function Levels()
    local player = AshitaCore:GetMemoryManager():GetPlayer()
    local out = {}
    for id in pairs(JobNames) do
        local ok, lv = pcall(function() return player:GetJobLevel(id) end)
        out[id] = (ok and tonumber(lv)) or 0
    end
    return out, player:GetMainJob()
end

-- Other saved characters whose jobs can go in the message too: S.altOn[name] = true when that
-- character is included, S.alts[name][jobId] = true for its ticked jobs. Their levels come from
-- their last /info save.
local function AltList()
    S.alts, S.altOn = S.alts or {}, S.altOn or {}
    local out = {}
    for _, n in ipairs(SortedKeys(S.altOn)) do
        local d = infoData[n]
        if (d ~= nil and type(d.jobs) == 'table' and n ~= CharName()) then out[#out + 1] = n end
    end
    return out
end

local function BuildMessage(levels, mainId)
    local parts = {}
    for _, id in ipairs(SortedKeys(JobNames)) do
        if (S.jobs[id] and (levels[id] or 0) > 0) then parts[#parts + 1] = JobNames[id] .. tostring(levels[id]) end
    end
    -- Then each included character's ticked jobs.
    for _, n in ipairs(AltList()) do
        local picks, jl = S.alts[n] or {}, infoData[n].jobs
        for _, id in ipairs(SortedKeys(JobNames)) do
            local lv = tonumber(jl[id]) or 0
            if (picks[id] and lv > 0) then parts[#parts + 1] = JobNames[id] .. tostring(lv) end
        end
    end
    local sep = SEPARATORS[tonumber(S.all.__separator) or 1] or SEPARATORS[1]
    local jobs
    if (sep[3] and #parts == 2) then
        jobs = parts[1] .. ' or ' .. parts[2]           -- two jobs: "NIN28 or THF16"
    elseif (sep[3] and #parts > 2) then
        -- three or more: "NIN28, THF16, or WAR75"
        jobs = table.concat(parts, ', ', 1, #parts - 1) .. ', or ' .. parts[#parts]
    else
        jobs = table.concat(parts, sep[2])
    end
    local main = (JobNames[mainId] or '?') .. tostring(levels[mainId] or '')
    local msg = S.message[1]:gsub('{jobs}', function() return jobs end):gsub('{main}', function() return main end)
    return msg, #parts
end

-- Seconds between messages when one click sends to several channels, so the game doesn't drop
-- the later ones. Still one click = one message per channel: nothing repeats.
local SEND_GAP = 2

local function Send(msg)
    if (os.clock() < S.lastSend) then S.status = 'Wait a moment before sending again.'; return end
    if (msg == '') then S.status = 'The message is empty.'; return end
    msg = info.autotrans.Convert(msg) -- {Phrase} -> auto-translate phrase
    local cmds, sent, tellErr = {}, {}, false
    for _, c in ipairs(CHANNELS) do
        if (S.channels[c[3]]) then
            if (c[3] == 'tell') then
                local who = S.tellTarget[1]:gsub('%s', '')
                if (who == '') then
                    tellErr = true
                else
                    cmds[#cmds + 1] = '/t ' .. who .. ' ' .. msg
                    sent[#sent + 1] = 'Tell ' .. who
                end
            else
                cmds[#cmds + 1] = c[2] .. ' ' .. msg
                sent[#sent + 1] = c[1]
            end
        end
    end
    if (#cmds > 0) then
        for i, cmd in ipairs(cmds) do
            if (i == 1) then
                AshitaCore:GetChatManager():QueueCommand(1, cmd)
            else
                (function() AshitaCore:GetChatManager():QueueCommand(1, cmd) end):once((i - 1) * SEND_GAP)
            end
        end
        -- Block another send until these have gone out, plus 3 seconds.
        S.lastSend = os.clock() + (#cmds - 1) * SEND_GAP + 3
        S.status = 'Sending to ' .. table.concat(sent, ', ') .. (#cmds > 1 and (' (' .. SEND_GAP .. 's apart)') or '') .. ' at ' .. os.date('%H:%M:%S')
        if (tellErr) then S.status = S.status .. ' (no tell: type a name to send it to)' end
    else
        S.status = tellErr and 'Type a name to send the tell to.' or 'Tick at least one channel.'
    end
end

local function ApplySet(set)
    S.jobs, S.channels = {}, {}
    for _, id in ipairs(set.jobs or {}) do S.jobs[id] = true end
    for _, k in ipairs(set.channels or {}) do S.channels[k] = true end
    S.message[1] = set.message or TEMPLATES[1]
    S.tellTarget[1] = set.tellTarget or ''
    -- Other characters' jobs in the set.
    S.alts, S.altOn = {}, {}
    for n, ids in pairs(set.alts or {}) do
        S.altOn[n] = true
        S.alts[n] = {}
        for _, id in ipairs(ids) do S.alts[n][id] = true end
    end
    S.template = 0
    for i, t in ipairs((Templates())) do if (t == S.message[1]) then S.template = i end end
end

local function MakeSet()
    local set = { jobs = {}, channels = {}, message = S.message[1], tellTarget = S.tellTarget[1], alts = {} }
    for _, n in ipairs(AltList()) do
        local ids = {}
        for _, id in ipairs(SortedKeys(S.alts[n] or {})) do ids[#ids + 1] = id end
        set.alts[n] = ids
    end
    for _, id in ipairs(SortedKeys(JobNames)) do if (S.jobs[id]) then set.jobs[#set.jobs + 1] = id end end
    for _, c in ipairs(CHANNELS) do if (S.channels[c[3]]) then set.channels[#set.channels + 1] = c[3] end end
    return set
end

local function Draw()
    if (not S.loaded) then Load() end
    local name = CharName()
    if (name == nil) then imgui.Text('Log in to use this tab.'); return end
    local levels, mainId = Levels()

    local function JobGrid(lvOf, picks, tag)
        local col = 0
        for _, id in ipairs(SortedKeys(JobNames)) do
            local lv = lvOf(id)
            if (lv > 0) then
                if (col > 0) then imgui.SameLine(col * 110) end
                local v = { picks[id] == true }
                if (imgui.Checkbox(string.format('%s %d##lfpjob%s%d', JobNames[id], lv, tag, id), v)) then picks[id] = v[1] or nil end
                col = (col + 1) % 5
            end
        end
    end

    imgui.Text('Jobs (' .. name .. ')')
    imgui.Separator()
    JobGrid(function(id) return levels[id] or 0 end, S.jobs, 'me')

    -- Other saved characters: tick one to add its jobs (levels from its last /info save).
    S.alts, S.altOn = S.alts or {}, S.altOn or {}
    local others = {}
    for _, n in ipairs(SortedKeys(infoData)) do
        if (n ~= name and type(infoData[n].jobs) == 'table') then others[#others + 1] = n end
    end
    if (#others > 0) then
        imgui.Spacing()
        imgui.Text('Also include jobs from')
        imgui.SameLine()
        for i, n in ipairs(others) do
            if (i > 1) then imgui.SameLine() end
            local v = { S.altOn[n] == true }
            if (imgui.Checkbox(n .. '##lfpalt' .. n, v)) then S.altOn[n] = v[1] or nil end
        end
        for _, n in ipairs(AltList()) do
            S.alts[n] = S.alts[n] or {}
            imgui.Text('Jobs (' .. n .. ')')
            imgui.SameLine()
            imgui.TextDisabled('levels as of ' .. os.date('%Y-%m-%d', infoData[n].updated or 0))
            imgui.Separator()
            local jl = infoData[n].jobs
            JobGrid(function(id) return tonumber(jl[id]) or 0 end, S.alts[n], n)
        end
    end

    imgui.Spacing()
    imgui.Text('Message')
    imgui.Separator()
    local tpls = Templates()
    if (S.template > #tpls) then S.template = 0 end
    imgui.SetNextItemWidth(360)
    if (imgui.BeginCombo('Template##lfp', tpls[S.template] or 'Custom')) then
        for i, t in ipairs(tpls) do
            if (imgui.Selectable(t .. '##lfptpl' .. i, i == S.template)) then S.template = i; S.message[1] = t end
        end
        imgui.EndCombo()
    end
    imgui.SetNextItemWidth(360)
    imgui.InputText('Text##lfpmsg', S.message, 256)
    -- Template editing: add the text as a new template, overwrite the picked one, or remove it.
    if (imgui.Button('Add as template##lfp')) then
        local txt = S.message[1]
        if (txt:gsub('%s', '') == '') then
            S.status = 'Type the template text first.'
        else
            local t = Templates()
            t[#t + 1] = txt
            SetTemplates(t)
            S.template = #t
            S.status = 'Template added.'
        end
    end
    if (S.template > 0) then
        imgui.SameLine()
        if (imgui.Button('Save changes to template##lfp')) then
            local t = Templates()
            t[S.template] = S.message[1]
            SetTemplates(t)
            S.status = 'Template updated.'
        end
        imgui.SameLine()
        if (imgui.Button('Remove template##lfp')) then
            local t = Templates()
            table.remove(t, S.template)
            SetTemplates(t)
            S.template = 0
            S.status = 'Template removed.'
        end
    end
    local _, custom = Templates()
    if (custom) then
        imgui.SameLine()
        if (imgui.Button('Reset templates##lfp')) then
            SetTemplates(nil)
            S.template = 0
            S.status = 'Templates reset to the defaults.'
        end
    end
    local sepIdx = tonumber(S.all.__separator) or 1
    imgui.SetNextItemWidth(360)
    if (imgui.BeginCombo('Job separator##lfp', (SEPARATORS[sepIdx] or SEPARATORS[1])[1])) then
        for i, sp in ipairs(SEPARATORS) do
            if (imgui.Selectable(sp[1] .. '##lfpsep' .. i, i == sepIdx)) then
                S.all.__separator = (i ~= 1) and i or nil
                Save()
            end
        end
        imgui.EndCombo()
    end
    imgui.TextDisabled('{jobs} = picked jobs with levels, {main} = your main job, {Phrase} = auto-translate')
    info.autotrans.DrawPicker(S.message)
    local msg, njobs = BuildMessage(levels, mainId)
    imgui.TextWrapped('Preview: ' .. msg)
    if (njobs == 0 and S.message[1]:find('{jobs}', 1, true)) then imgui.TextDisabled('Pick at least one job above.') end

    imgui.Spacing()
    imgui.Text('Send to')
    imgui.Separator()
    for i, c in ipairs(CHANNELS) do
        if (i > 1) then imgui.SameLine() end
        local v = { S.channels[c[3]] == true }
        if (imgui.Checkbox(c[1] .. '##lfpch', v)) then S.channels[c[3]] = v[1] or nil end
    end
    if (S.channels.tell) then
        imgui.SetNextItemWidth(200)
        imgui.InputText('Tell name##lfptell', S.tellTarget, 32)
    end
    if (imgui.Button('Send##lfp')) then Send(msg) end
    imgui.SameLine()
    imgui.TextDisabled('Sends once per click, to each ticked channel.')
    if (S.status) then imgui.Text(S.status) end

    imgui.Spacing()
    imgui.Text('Saved sets')
    imgui.Separator()
    imgui.SetNextItemWidth(200)
    imgui.InputText('##lfpsetname', S.setName, 48)
    imgui.SameLine()
    if (imgui.Button('Save set##lfp')) then
        local sn = S.setName[1]:gsub('^%s+', ''):gsub('%s+$', '')
        if (sn == '') then
            S.status = 'Type a name for the set first.'
        else
            CharSets(name)[sn] = MakeSet()
            Save()
            S.status = 'Saved set "' .. sn .. '".'
        end
    end
    local sets = CharSets(name)
    local removeName = nil
    for _, sn in ipairs(SortedKeys(sets)) do
        -- Send: loads the set and sends its message once (one click = one send, like the main Send button).
        if (imgui.Button('Send##lfpsend' .. sn)) then
            ApplySet(sets[sn]); S.setName[1] = sn
            Send((BuildMessage(levels, mainId)))
        end
        imgui.SameLine()
        if (imgui.Button('Load##lfpload' .. sn)) then ApplySet(sets[sn]); S.setName[1] = sn; S.status = 'Loaded set "' .. sn .. '".' end
        imgui.SameLine()
        if (imgui.Button('Delete##lfpdel' .. sn)) then removeName = sn end
        imgui.SameLine()
        imgui.Text(sn)
    end
    if (removeName) then
        sets[removeName] = nil
        Save()
        S.status = 'Deleted set "' .. removeName .. '".'
    end
    if (next(sets) == nil) then imgui.TextDisabled('No saved sets yet. Pick jobs, a message and channels, name it and click Save set.') end
end

return { Draw = Draw }
end)()
-- ===== end Looking for Party tab =====

-- ===== Exp Camps tab =====
-- Lists EXP camps from the HorizonXI wiki (https://horizonffxi.wiki/EXP_Camps, plus BST burn and solo
-- camps from https://horizonffxi.wiki/Beastmaster_Leveling_Guide). The data lives in
-- exp_camps.lua next to this file (loaded on first use). Kept in the `info` table, not a new local.
info.expcamps = (function()
local C = { data = nil, err = nil, ctype = nil, section = 0, zone = nil, zones = nil, search = { '' }, range = { '' }, myLevel = { false } }

local function Load()
    local paths = {}
    if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'exp_camps.lua' end
    paths[#paths + 1] = AshitaCore:GetInstallPath() .. 'addons\\infoexporter\\exp_camps.lua'
    for _, p in ipairs(paths) do
        local chunk = loadfile(p)
        if (chunk ~= nil) then
            local ok, t = pcall(chunk)
            if (ok and type(t) == 'table') then C.data = t; return end
        end
    end
    C.data = {}
    C.err = 'exp_camps.lua was not found (it should be next to infoexporter.lua).'
end

-- "28-32" -> 28, 32; "75+" -> 75, 99; anything else -> nil
local function LevelRange(s)
    local lo, hi = tostring(s or ''):match('(%d+)%s*%-%s*(%d+)')
    if (lo) then return tonumber(lo), tonumber(hi) end
    lo = tostring(s or ''):match('(%d+)%s*%+')
    if (lo) then return tonumber(lo), 99 end
    return nil
end

-- Camp types in the order the data first uses them (Party, Mana burn, Undead / cure burn, BST burn, BST solo).
local function Types()
    if (C.types) then return C.types end
    local seen, list = {}, {}
    for _, s in ipairs(C.data or {}) do
        local t = s.type or 'Party'
        if (not seen[t]) then seen[t] = true; list[#list + 1] = t end
    end
    C.types = list
    return list
end

local function TypeOk(s) return C.ctype == nil or (s.type or 'Party') == C.ctype end

-- Sorted list of every zone in the data, for the Zone dropdown.
local function Zones()
    if (C.zones) then return C.zones end
    local seen, list = {}, {}
    for _, s in ipairs(C.data or {}) do
        for _, row in ipairs(s.rows or {}) do
            local z = tostring(row.zone or '')
            if (z ~= '' and not seen[z]) then seen[z] = true; list[#list + 1] = z end
        end
    end
    table.sort(list, function(a, b) return a:lower() < b:lower() end)
    C.zones = list
    return list
end

-- Typed level range: "30-35" or a single level "30". Returns lo, hi or nil when empty/invalid.
local function TypedRange()
    local t = C.range[1]
    local a, b = t:match('^%s*(%d+)%s*%-%s*(%d+)%s*$')
    if (a) then
        a, b = tonumber(a), tonumber(b)
        if (a > b) then a, b = b, a end
        return a, b
    end
    a = t:match('^%s*(%d+)%s*$')
    if (a) then return tonumber(a), tonumber(a) end
    return nil
end

local function Matches(row, q, lvl, rlo, rhi)
    if (C.zone and row.zone ~= C.zone) then return false end
    if (rlo) then
        -- keep camps whose level range overlaps the typed range
        local lo, hi = LevelRange(row.level)
        if (lo == nil or lo > rhi or hi < rlo) then return false end
    end
    if (lvl) then
        local lo, hi = LevelRange(row.level)
        if (lo == nil or lvl < lo or lvl > hi) then return false end
    end
    if (q == '') then return true end
    for _, k in ipairs({ 'level', 'zone', 'camp', 'mobs', 'notes' }) do
        if (tostring(row[k] or ''):lower():find(q, 1, true)) then return true end
    end
    return false
end

local function Draw()
    if (C.data == nil) then Load() end
    if (C.err) then imgui.Text(C.err); return end
    local sections = C.data

    -- Filters, one per row with its label on the left so each box is easy to tell apart.
    local player = AshitaCore:GetMemoryManager():GetPlayer()
    local mainId = player:GetMainJob()
    local mainLvl = player:GetMainJobLevel()
    local LX = 130 -- x where every filter control starts

    imgui.Text('Camp type:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(300)
    if (imgui.BeginCombo('##campstype', C.ctype or 'All types')) then
        if (imgui.Selectable('All types##campstall', C.ctype == nil)) then C.ctype = nil end
        for i, t in ipairs(Types()) do
            if (imgui.Selectable(t .. '##campst' .. i, C.ctype == t)) then
                C.ctype = t
                if (C.section > 0 and sections[C.section] and not TypeOk(sections[C.section])) then C.section = 0 end
            end
        end
        imgui.EndCombo()
    end

    imgui.Text('Section:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(300)
    local label = (C.section > 0 and sections[C.section]) and sections[C.section].title or 'All sections'
    if (imgui.BeginCombo('##campssection', label)) then
        if (imgui.Selectable('All sections##campsall', C.section == 0)) then C.section = 0 end
        for i, s in ipairs(sections) do
            if (TypeOk(s) and imgui.Selectable(s.title .. '##campsec' .. i, C.section == i)) then C.section = i end
        end
        imgui.EndCombo()
    end

    imgui.Text('Zone:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(300)
    if (imgui.BeginCombo('##campszone', C.zone or 'All zones')) then
        if (imgui.Selectable('All zones##campszall', C.zone == nil)) then C.zone = nil end
        for i, z in ipairs(Zones()) do
            if (imgui.Selectable(z .. '##campz' .. i, C.zone == z)) then C.zone = z end
        end
        imgui.EndCombo()
    end

    imgui.Text('Text search:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(300)
    imgui.InputText('##campssearch', C.search, 64)
    imgui.SameLine(); imgui.TextDisabled('zone, camp, mob or notes')

    imgui.Text('Level range:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(80)
    imgui.InputText('##campsrange', C.range, 16)
    imgui.SameLine()
    if (C.range[1]:gsub('%s', '') ~= '' and TypedRange() == nil) then
        imgui.TextColored({ 1.0, 0.5, 0.4, 1.0 }, 'type like 30-35 or 30')
    else
        imgui.TextDisabled('like 30-35 or 30')
    end

    imgui.Text('My level:'); imgui.SameLine(LX)
    imgui.Checkbox(string.format('Only camps for %s %d##campsmine', JobNames[mainId] or '?', mainLvl or 0), C.myLevel)

    if (imgui.Button('Clear filters##camps')) then
        C.ctype, C.section, C.zone, C.search[1], C.range[1], C.myLevel[1] = nil, 0, nil, '', '', false
    end
    imgui.Separator()

    if (C.section > 0 and sections[C.section] and (sections[C.section].intro or '') ~= '') then
        imgui.PushTextWrapPos(0)
        imgui.TextDisabled(sections[C.section].intro)
        imgui.PopTextWrapPos()
    end

    local q = C.search[1]:lower()
    local lvl = C.myLevel[1] and tonumber(mainLvl) or nil
    local rlo, rhi = TypedRange()
    local flags = bit.bor(ImGuiTableFlags_ScrollY, ImGuiTableFlags_RowBg, ImGuiTableFlags_Borders, ImGuiTableFlags_Resizable)
    local shown = 0
    if (imgui.BeginTable('##expcamps', 5, flags, { 0, -22 })) then
        imgui.TableSetupScrollFreeze(0, 1)
        imgui.TableSetupColumn('Level', ImGuiTableColumnFlags_WidthFixed, 50)
        imgui.TableSetupColumn('Zone')
        imgui.TableSetupColumn('Camp')
        imgui.TableSetupColumn('Mobs')
        imgui.TableSetupColumn('Notes')
        imgui.TableHeadersRow()
        for i, s in ipairs(sections) do
            if ((C.section == 0 or C.section == i) and TypeOk(s)) then
                local header = false
                for _, row in ipairs(s.rows or {}) do
                    if (Matches(row, q, lvl, rlo, rhi)) then
                        -- In "All sections", a gold row names each section before its camps.
                        if (C.section == 0 and not header) then
                            header = true
                            imgui.TableNextRow()
                            imgui.TableNextColumn()
                            imgui.TableNextColumn()
                            imgui.TextColored({ 1.0, 0.8, 0.3, 1.0 }, s.title)
                        end
                        shown = shown + 1
                        imgui.TableNextRow()
                        for _, k in ipairs({ 'level', 'zone', 'camp', 'mobs', 'notes' }) do
                            imgui.TableNextColumn()
                            imgui.TextWrapped(tostring(row[k] or ''))
                        end
                    end
                end
            end
        end
        imgui.EndTable()
    end
    imgui.TextDisabled(string.format('%d camps. From the HorizonXI wiki (EXP Camps and Beastmaster Leveling Guide), player guides: check camps in game.', shown))
end

return { Draw = Draw }
end)()
-- ===== Gil History tab =====
-- Every change to this character's gil is saved as a row: date and time, how much came in or went
-- out, the new balance, and where it came from or went to. The source is worked out from what
-- happened just before the change: a finished trade (with the other player's name), an NPC shop,
-- the Auction House, a bazaar (buyer or seller name), the delivery box, an NPC event, or a gil
-- drop in chat. Saved per character in gil_history.lua. Only changes seen while the addon runs.
info.gilhist = (function()
local FILE = infoDir .. '\\gil_history.lua'
local MAX_ROWS = 3000       -- per character; the oldest rows drop off past this
local CONTEXT_SECS = 20     -- how long a trade / shop / AH action can explain a gil change
local H = {
    all = nil,              -- { [char] = { last = balance, rows = { {t, d, b, src, who}, ... } } }
    seen = nil,             -- last committed balance this session
    seenChar = nil,
    pending = nil, pendingAt = 0,
    nextCheck = 0,
    zoning = false, zoneInAt = 0,
    ctx = {},               -- [kind] = { at = clock, src = 'Trade', who = 'Name' }
    lastKill = nil,         -- { at, name } from "X defeats the Y."
    -- filters
    fChar = nil, fDir = 0, fSrc = nil, fWho = nil, fDate = 0, fMonth = nil,
    search = { '' },
}
local DIRS = { 'All', 'Received', 'Sent' }
local DATES = { 'All dates', 'Today', 'Yesterday', 'Last 7 days', 'Last 30 days' }

local function Load()
    local saved = ReadInfo(FILE)
    H.all = (type(saved) == 'table') and saved or {}
end

local function Save()
    ashita.fs.create_dir(infoDir)
    local f = io.open(FILE, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(H.all))
    f:close()
end

local function CharName()
    local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (nm == nil or nm == '') then return nil end
    return nm
end

local function EntityName(idx)
    if (idx == nil or idx <= 0) then return nil end
    local ok, nm = pcall(function() return AshitaCore:GetMemoryManager():GetEntity():GetName(idx) end)
    if (ok and type(nm) == 'string' and nm ~= '') then return nm end
    return nil
end

local function TargetName()
    local ok, idx = pcall(function() return AshitaCore:GetMemoryManager():GetTarget():GetTargetIndex(0) end)
    if (ok) then return EntityName(idx) end
    return nil
end

local function PacketName(data, offset)
    local s = data:sub(offset + 1, offset + 16):gsub('%z.*$', '')
    if (s == '') then return nil end
    return s
end

local function SetCtx(kind, src, who)
    H.ctx[kind] = { at = os.clock(), src = src, who = who }
end

-- What explains a gil change right now: the most recent action within CONTEXT_SECS. A gil drop or
-- reward line in chat, then an NPC event, only count when nothing more specific happened.
local function Explain()
    local now = os.clock()
    local best
    for kind, c in pairs(H.ctx) do
        if (now - c.at <= CONTEXT_SECS) then
            local weight = (kind == 'event') and 1 or ((kind == 'chat') and 2 or 3)
            if (best == nil or weight > best.w or (weight == best.w and c.at > best.c.at)) then
                best = { w = weight, c = c }
            end
        end
    end
    if (best == nil) then return 'Other', nil end
    return best.c.src, best.c.who
end

local function Record(char, old, new)
    local src, who = Explain()
    local e = H.all[char]
    e.rows = e.rows or {}
    e.rows[#e.rows + 1] = { t = os.time(), d = new - old, b = new, src = src, who = who }
    while (#e.rows > MAX_ROWS) do table.remove(e.rows, 1) end
    -- A trade or purchase only explains one change.
    for kind, c in pairs(H.ctx) do
        if (kind ~= 'event') then H.ctx[kind] = nil end
    end
end

-- Called every frame: reads gil twice a second and commits a change once it has held steady
-- for a moment (a 0 must hold 5 seconds, since bags read empty for a moment while zoning).
local function Tick()
    local now = os.clock()
    if (now < H.nextCheck) then return end
    H.nextCheck = now + 0.5
    if (H.zoning or now - H.zoneInAt < 3) then return end
    local char = CharName()
    if (char == nil) then return end
    local ok, gil = pcall(GetGil)
    if (not ok or type(gil) ~= 'number') then return end
    if (H.all == nil) then Load() end
    local e = H.all[char]
    if (e == nil) then e = { rows = {} }; H.all[char] = e end

    if (H.seenChar ~= char) then
        -- Logged in or switched characters: start from the current balance.
        H.seenChar, H.seen, H.pending = char, gil, nil
        if (e.last ~= gil) then e.last = gil; Save() end
        return
    end
    if (gil == H.seen) then H.pending = nil; return end
    if (H.pending ~= gil) then H.pending, H.pendingAt = gil, now; return end
    local hold = (gil == 0) and 5 or 1
    if (now - H.pendingAt < hold) then return end
    Record(char, H.seen, gil)
    H.seen, H.pending = gil, nil
    e.last = gil
    Save()
end

local function OnPacketIn(e)
    local id = e.id
    if (id == 0x00B) then H.zoning = true; return end
    if (id == 0x00A) then H.zoning = false; H.zoneInAt = os.clock(); return end
    local ok = pcall(function()
        if (id == 0x021) then
            -- Someone asked to trade with you.
            H.tradeWith = EntityName(struct.unpack('H', e.data, 0x08 + 1))
        elseif (id == 0x022) then
            local kind = struct.unpack('I', e.data, 0x08 + 1)
            local who = EntityName(struct.unpack('H', e.data, 0x0C + 1)) or H.tradeWith
            if (who) then H.tradeWith = who end
            if (kind == 9) then SetCtx('trade', 'Trade', H.tradeWith) end
        elseif (id == 0x106) then
            -- Your purchase from someone's bazaar went through.
            if (struct.unpack('I', e.data, 0x04 + 1) == 0) then
                SetCtx('bazaar', 'Bazaar', PacketName(e.data, 0x08) or H.bazaarOf)
            end
        elseif (id == 0x109) then
            -- Someone bought from your bazaar.
            SetCtx('bazaar', 'Bazaar', PacketName(e.data, 0x10))
        elseif (id == 0x04C) then
            SetCtx('ah', 'Auction House', nil)
        elseif (id == 0x04B) then
            SetCtx('dbox', 'Delivery box', nil)
        elseif (id == 0x032 or id == 0x033 or id == 0x034) then
            SetCtx('event', 'NPC', TargetName())
        end
    end)
    return ok
end

local function OnPacketOut(e)
    local id = e.id
    pcall(function()
        if (id == 0x032) then
            H.tradeWith = EntityName(struct.unpack('H', e.data, 0x08 + 1))
        elseif (id == 0x036) then
            SetCtx('npctrade', 'NPC trade', EntityName(struct.unpack('H', e.data, 0x3A + 1)) or TargetName())
        elseif (id == 0x083 or id == 0x085) then
            SetCtx('shop', 'NPC shop', TargetName())
        elseif (id == 0x04E) then
            SetCtx('ah', 'Auction House', nil)
        elseif (id == 0x04D) then
            SetCtx('dbox', 'Delivery box', nil)
        elseif (id == 0x105) then
            H.bazaarOf = EntityName(struct.unpack('H', e.data, 0x08 + 1))
        elseif (id == 0x106) then
            SetCtx('bazaar', 'Bazaar', H.bazaarOf)
        end
    end)
end

-- Gil drops and rewards in chat: "You obtain 120 gil." / "Name obtains 40 gil."
local function OnText(e)
    if (ChatModes[(e.mode or 0) % 256]) then return end -- players talking
    local line = CleanLine(tostring(e.message or ''))
    if (line == '') then return end
    local low = line:lower()
    local mob = line:match(' defeats the (.-)%.') or line:match(' defeat the (.-)%.')
    if (mob ~= nil) then H.lastKill = { at = os.clock(), name = mob }; return end
    if (low:find('obtains? [%d,]+ gil')) then
        local ev = H.ctx.event
        if (ev and os.clock() - ev.at <= CONTEXT_SECS) then
            SetCtx('chat', 'Quest / NPC reward', ev.who)
        elseif (H.lastKill and os.clock() - H.lastKill.at <= 120) then
            SetCtx('chat', 'Monster drop', H.lastKill.name)
        else
            SetCtx('chat', 'Found / reward', nil)
        end
    end
end

-- ---------- Drawing ----------
local function DayStart(t)
    local d = os.date('*t', t)
    d.hour, d.min, d.sec = 0, 0, 0
    return os.time(d)
end

local function DateOk(S, t)
    if (S.fMonth) then return os.date('%Y-%m', t) == S.fMonth end
    if (S.fDate == 0) then return true end
    local today = DayStart(os.time())
    if (S.fDate == 1) then return t >= today end
    if (S.fDate == 2) then return t >= today - 86400 and t < today end
    if (S.fDate == 3) then return t >= today - 6 * 86400 end
    if (S.fDate == 4) then return t >= today - 29 * 86400 end
    return true
end

-- All rows, newest first, with their character name attached.
local function AllRows()
    local out = {}
    for char, e in pairs(H.all) do
        if (type(e) == 'table' and type(e.rows) == 'table' and (H.fChar == nil or H.fChar == char)) then
            for _, r in ipairs(e.rows) do out[#out + 1] = { char = char, r = r } end
        end
    end
    table.sort(out, function(a, b) return (a.r.t or 0) > (b.r.t or 0) end)
    return out
end

local function Combo(id, label, current, list, width)
    local pick = nil
    imgui.SetNextItemWidth(width or 220)
    if (imgui.BeginCombo(id, current)) then
        for i, v in ipairs(list) do
            if (imgui.Selectable(v[1] .. '##' .. id .. i, v[1] == current)) then pick = v end
        end
        imgui.EndCombo()
    end
    return pick
end

local function SortedSet(set)
    local t = {}
    for k in pairs(set) do t[#t + 1] = k end
    table.sort(t, function(a, b) return a:lower() < b:lower() end)
    return t
end

local function MonthLabel(ym)
    return os.date('%B %Y', os.time({ year = tonumber(ym:sub(1, 4)), month = tonumber(ym:sub(6, 7)), day = 1, hour = 12 }))
end

-- Date dropdown: All dates, Today, Yesterday, Last 7 / 30 days, then each month in `months`
-- (a set of 'YYYY-MM'), newest first. Keeps its choice in S.fDate / S.fMonth.
local function DateCombo(id, S, months)
    local list = {}
    for i, v in ipairs(DATES) do list[#list + 1] = { v, i - 1 } end
    local mlist = SortedSet(months)
    for i = #mlist, 1, -1 do list[#list + 1] = { MonthLabel(mlist[i]), nil, mlist[i] } end
    local p = Combo(id, 'Date', S.fMonth and MonthLabel(S.fMonth) or DATES[(S.fDate or 0) + 1], list)
    if (p) then
        if (p[3]) then S.fMonth, S.fDate = p[3], 0 else S.fMonth, S.fDate = nil, p[2] end
    end
end

local function Draw()
    if (H.all == nil) then Load() end
    local rows = AllRows()

    -- Choices for the dropdowns come from the history itself.
    local chars, srcs, whos, months = {}, {}, {}, {}
    for char in pairs(H.all) do chars[char] = true end
    for _, x in ipairs(rows) do
        srcs[x.r.src or 'Other'] = true
        if (x.r.who) then whos[x.r.who] = true end
        months[os.date('%Y-%m', x.r.t or 0)] = true
    end

    local LX = 110
    local p
    imgui.Text('Character:'); imgui.SameLine(LX)
    local list = { { 'All characters' } }
    for _, c in ipairs(SortedSet(chars)) do list[#list + 1] = { c, c } end
    p = Combo('##ghchar', 'Character', H.fChar or 'All characters', list)
    if (p) then H.fChar = p[2] end

    imgui.Text('Direction:'); imgui.SameLine(LX)
    list = {}
    for i, v in ipairs(DIRS) do list[i] = { v, i - 1 } end
    p = Combo('##ghdir', 'Direction', DIRS[H.fDir + 1], list)
    if (p) then H.fDir = p[2] end

    imgui.Text('Source:'); imgui.SameLine(LX)
    list = { { 'All sources' } }
    for _, s in ipairs(SortedSet(srcs)) do list[#list + 1] = { s, s } end
    p = Combo('##ghsrc', 'Source', H.fSrc or 'All sources', list)
    if (p) then H.fSrc = p[2] end

    imgui.Text('From / to:'); imgui.SameLine(LX)
    list = { { 'Anyone' } }
    for _, s in ipairs(SortedSet(whos)) do list[#list + 1] = { s, s } end
    p = Combo('##ghwho', 'From / to', H.fWho or 'Anyone', list)
    if (p) then H.fWho = p[2] end

    imgui.Text('Date:'); imgui.SameLine(LX)
    DateCombo('##ghdate', H, months)

    imgui.Text('Text search:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(220)
    imgui.InputText('##ghsearch', H.search, 64)
    imgui.SameLine(); imgui.TextDisabled('name, source or amount')

    if (imgui.Button('Clear filters##gh')) then
        H.fChar, H.fDir, H.fSrc, H.fWho, H.fDate, H.fMonth, H.search[1] = nil, 0, nil, nil, 0, nil, ''
    end
    imgui.Separator()

    -- Filter.
    local q = H.search[1]:lower():gsub(',', '')
    local shown, gotIn, gotOut = {}, 0, 0
    for _, x in ipairs(rows) do
        local r = x.r
        local d = r.d or 0
        local ok = (H.fDir == 0 or (H.fDir == 1 and d > 0) or (H.fDir == 2 and d < 0))
            and (H.fSrc == nil or (r.src or 'Other') == H.fSrc)
            and (H.fWho == nil or r.who == H.fWho)
            and DateOk(H, r.t or 0)
        if (ok and q ~= '') then
            local hay = ((r.who or '') .. ' ' .. (r.src or '') .. ' ' .. x.char .. ' ' .. tostring(math.abs(d))):lower()
            ok = hay:find(q, 1, true) ~= nil
        end
        if (ok) then
            shown[#shown + 1] = x
            if (d > 0) then gotIn = gotIn + d else gotOut = gotOut - d end
        end
    end

    imgui.Text(string.format('%d rows   Received: %s   Sent: %s   Net: %s%s', #shown,
        FormatNumber(gotIn), FormatNumber(gotOut), (gotIn - gotOut) < 0 and '-' or '+', FormatNumber(math.abs(gotIn - gotOut))))

    if (#rows == 0) then
        imgui.TextDisabled('No gil changes recorded yet. Changes are saved from now on while the addon runs.')
    end

    local cols = { 'Date', 'Time', 'Character', 'Amount', 'Source', 'From / to', 'Balance' }
    local flags = bit.bor(ImGuiTableFlags_ScrollY, ImGuiTableFlags_RowBg, ImGuiTableFlags_Borders, ImGuiTableFlags_Resizable)
    if (imgui.BeginTable('##gilhist', #cols, flags, { 0, -4 })) then
        imgui.TableSetupScrollFreeze(0, 1)
        for _, c in ipairs(cols) do imgui.TableSetupColumn(c) end
        local st = info.SortHeader('gilhist', cols)
        info.SortRows(shown, st, {
            function(x) return x.r.t or 0 end,
            function(x) return tonumber(os.date('%H%M%S', x.r.t or 0)) end,
            function(x) return x.char end,
            function(x) return x.r.d or 0 end,
            function(x) return x.r.src or 'Other' end,
            function(x) return x.r.who end,
            function(x) return x.r.b or 0 end,
        })
        for _, x in ipairs(shown) do
            local r = x.r
            local d = r.d or 0
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0); imgui.Text(os.date('%Y-%m-%d', r.t or 0))
            imgui.TableSetColumnIndex(1); imgui.Text(os.date('%H:%M:%S', r.t or 0))
            imgui.TableSetColumnIndex(2); imgui.Text(x.char)
            imgui.TableSetColumnIndex(3)
            if (d >= 0) then
                imgui.TextColored({ 0.45, 0.9, 0.45, 1.0 }, '+' .. FormatNumber(d))
            else
                imgui.TextColored({ 1.0, 0.5, 0.45, 1.0 }, '-' .. FormatNumber(-d))
            end
            imgui.TableSetColumnIndex(4); imgui.Text(r.src or 'Other')
            imgui.TableSetColumnIndex(5); imgui.Text(r.who or '')
            imgui.TableSetColumnIndex(6); imgui.Text(FormatNumber(r.b or 0))
        end
        imgui.EndTable()
    end
end

return { Tick = Tick, Draw = Draw, OnPacketIn = OnPacketIn, OnPacketOut = OnPacketOut, OnText = OnText, H = H,
    Combo = Combo, SortedSet = SortedSet, DateCombo = DateCombo, DateOk = DateOk }
end)()
-- ===== end Gil History tab =====
-- ===== Exp History tab =====
-- Every EXP or limit point gain (and EXP lost on death, and level ups) read from chat, saved as a
-- row: date and time, amount, type, EXP chain number, what it came from (the monster defeated just
-- before, or a training regime) and your job and level then. Saved per character in exp_history.lua.
info.exphist = (function()
local FILE = infoDir .. '\\exp_history.lua'
local MAX_ROWS = 5000
local G = info.gilhist
local X = {
    all = nil,              -- { [char] = { rows = { {t, a, k, c, src, job} } } }  k = kind
    lastKill = nil,         -- { at, name }
    regimeAt = -1000,
    dirty = false, saveAt = 0,
    fChar = nil, fKind = nil, fSrc = nil, fJob = nil, fDate = 0, fMonth = nil,
    search = { '' },
}
local KINDS = { 'EXP', 'Limit points', 'EXP lost', 'Level up', 'Level down' }

local function Load()
    local saved = ReadInfo(FILE)
    X.all = (type(saved) == 'table') and saved or {}
end

local function Save()
    ashita.fs.create_dir(infoDir)
    local f = io.open(FILE, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(X.all))
    f:close()
    X.dirty = false
end

local function JobNow()
    local ok, txt = pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer()
        return (JobNames[p:GetMainJob()] or '?') .. tostring(p:GetMainJobLevel() or '')
    end)
    return ok and txt or nil
end

local function Add(kind, amount, chain)
    local me = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (me == nil or me == '') then return end
    if (X.all == nil) then Load() end
    local e = X.all[me]
    if (e == nil) then e = { rows = {} }; X.all[me] = e end
    e.rows = e.rows or {}
    local now = os.clock()
    local src
    if (kind == 'EXP lost' or kind == 'Level down') then
        src = 'Death'
    elseif (now - X.regimeAt <= 10) then
        src = 'Training regime'
    elseif (X.lastKill and now - X.lastKill.at <= 30) then
        src = X.lastKill.name
    else
        src = 'Other'
    end
    e.rows[#e.rows + 1] = { t = os.time(), a = amount, k = kind, c = chain, src = src, job = JobNow() }
    while (#e.rows > MAX_ROWS) do table.remove(e.rows, 1) end
    -- Saved a few seconds later so a burst of messages is written once.
    X.dirty, X.saveAt = true, now + 3
end

local function OnText(e)
    if (ChatModes[(e.mode or 0) % 256]) then return end -- players talking
    local line = CleanLine(tostring(e.message or ''))
    if (line == '') then return end
    local me = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    if (me == nil or me == '') then return end

    local mob = line:match(' defeats the (.-)%.') or line:match(' defeat the (.-)%.')
    if (mob ~= nil) then X.lastKill = { at = os.clock(), name = mob }; return end
    if (line:lower():find('training regime')) then X.regimeAt = os.clock() end

    local chain = tonumber(line:match('[Cc]hain #(%d+)'))
    local who, n = line:match('(%a+) gains? (%d+) experience points?')
    if (who == me) then Add('EXP', tonumber(n), chain); return end
    who, n = line:match('(%a+) gains? (%d+) limit points?')
    if (who == me) then Add('Limit points', tonumber(n), chain); return end
    who = line:match('(%a+) gains? a limit point')
    if (who == me) then Add('Limit points', 1, chain); return end
    who, n = line:match('(%a+) loses? (%d+) experience points?')
    if (who == me) then Add('EXP lost', -tonumber(n), nil); return end
    who, n = line:match('(%a+) attains? level (%d+)')
    if (who == me) then Add('Level up', tonumber(n), nil); return end
    who, n = line:match('(%a+) falls? to level (%d+)')
    if (who == me) then Add('Level down', tonumber(n), nil); return end
end

local function Tick()
    if (X.dirty and os.clock() >= X.saveAt) then Save() end
end

local function IsLevel(k) return k == 'Level up' or k == 'Level down' end

local function Draw()
    if (X.all == nil) then Load() end
    local rows = {}
    local chars, srcs, jobs, months = {}, {}, {}, {}
    for char, e in pairs(X.all) do
        chars[char] = true
        if (type(e) == 'table' and type(e.rows) == 'table' and (X.fChar == nil or X.fChar == char)) then
            for _, r in ipairs(e.rows) do
                rows[#rows + 1] = { char = char, r = r }
                srcs[r.src or 'Other'] = true
                if (r.job) then jobs[(r.job:match('^%a+'))] = true end
                months[os.date('%Y-%m', r.t or 0)] = true
            end
        end
    end
    table.sort(rows, function(a, b) return (a.r.t or 0) > (b.r.t or 0) end)

    local LX = 110
    local p, list
    imgui.Text('Character:'); imgui.SameLine(LX)
    list = { { 'All characters' } }
    for _, c in ipairs(G.SortedSet(chars)) do list[#list + 1] = { c, c } end
    p = G.Combo('##xhchar', 'Character', X.fChar or 'All characters', list)
    if (p) then X.fChar = p[2] end

    imgui.Text('Type:'); imgui.SameLine(LX)
    list = { { 'All types' } }
    for _, k in ipairs(KINDS) do list[#list + 1] = { k, k } end
    p = G.Combo('##xhkind', 'Type', X.fKind or 'All types', list)
    if (p) then X.fKind = p[2] end

    imgui.Text('From:'); imgui.SameLine(LX)
    list = { { 'Anything' } }
    for _, s in ipairs(G.SortedSet(srcs)) do list[#list + 1] = { s, s } end
    p = G.Combo('##xhsrc', 'From', X.fSrc or 'Anything', list)
    if (p) then X.fSrc = p[2] end

    imgui.Text('Job:'); imgui.SameLine(LX)
    list = { { 'All jobs' } }
    for _, s in ipairs(G.SortedSet(jobs)) do list[#list + 1] = { s, s } end
    p = G.Combo('##xhjob', 'Job', X.fJob or 'All jobs', list)
    if (p) then X.fJob = p[2] end

    imgui.Text('Date:'); imgui.SameLine(LX)
    G.DateCombo('##xhdate', X, months)

    imgui.Text('Text search:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(220)
    imgui.InputText('##xhsearch', X.search, 64)
    imgui.SameLine(); imgui.TextDisabled('monster, job or amount')

    if (imgui.Button('Clear filters##xh')) then
        X.fChar, X.fKind, X.fSrc, X.fJob, X.fDate, X.fMonth, X.search[1] = nil, nil, nil, nil, 0, nil, ''
    end
    imgui.Separator()

    local q = X.search[1]:lower():gsub(',', '')
    local shown, exp, lp, kills = {}, 0, 0, 0
    for _, x in ipairs(rows) do
        local r = x.r
        local ok = (X.fKind == nil or r.k == X.fKind)
            and (X.fSrc == nil or (r.src or 'Other') == X.fSrc)
            and (X.fJob == nil or (r.job or ''):match('^%a+') == X.fJob)
            and G.DateOk(X, r.t or 0)
        if (ok and q ~= '') then
            local hay = ((r.src or '') .. ' ' .. (r.job or '') .. ' ' .. (r.k or '') .. ' ' .. x.char .. ' ' .. tostring(r.a or '')):lower()
            ok = hay:find(q, 1, true) ~= nil
        end
        if (ok) then
            shown[#shown + 1] = x
            if (r.k == 'EXP' or r.k == 'EXP lost') then exp = exp + (r.a or 0) end
            if (r.k == 'Limit points') then lp = lp + (r.a or 0) end
            if (r.k == 'EXP' or r.k == 'Limit points') then kills = kills + 1 end
        end
    end
    imgui.Text(string.format('%d rows   EXP: %s   Limit points: %s   Average per gain: %s', #shown,
        FormatNumber(exp), FormatNumber(lp), kills > 0 and FormatNumber(math.floor((exp + lp) / kills + 0.5)) or '0'))

    if (#rows == 0) then
        imgui.TextDisabled('No EXP recorded yet. Gains are saved from now on while the addon runs.')
    end

    local cols = { 'Date', 'Time', 'Character', 'Amount', 'Type', 'Chain', 'From', 'Job' }
    local flags = bit.bor(ImGuiTableFlags_ScrollY, ImGuiTableFlags_RowBg, ImGuiTableFlags_Borders, ImGuiTableFlags_Resizable)
    if (imgui.BeginTable('##exphist', #cols, flags, { 0, -4 })) then
        imgui.TableSetupScrollFreeze(0, 1)
        for _, c in ipairs(cols) do imgui.TableSetupColumn(c) end
        local st = info.SortHeader('exphist', cols)
        info.SortRows(shown, st, {
            function(x) return x.r.t or 0 end,
            function(x) return tonumber(os.date('%H%M%S', x.r.t or 0)) end,
            function(x) return x.char end,
            function(x) return x.r.a or 0 end,
            function(x) return x.r.k end,
            function(x) return x.r.c end,
            function(x) return x.r.src or 'Other' end,
            function(x) return x.r.job end,
        })
        for _, x in ipairs(shown) do
            local r = x.r
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0); imgui.Text(os.date('%Y-%m-%d', r.t or 0))
            imgui.TableSetColumnIndex(1); imgui.Text(os.date('%H:%M:%S', r.t or 0))
            imgui.TableSetColumnIndex(2); imgui.Text(x.char)
            imgui.TableSetColumnIndex(3)
            if (IsLevel(r.k)) then
                imgui.Text('Lv ' .. tostring(r.a or '?'))
            elseif ((r.a or 0) < 0) then
                imgui.TextColored({ 1.0, 0.5, 0.45, 1.0 }, '-' .. FormatNumber(-(r.a or 0)))
            else
                imgui.TextColored({ 0.45, 0.9, 0.45, 1.0 }, '+' .. FormatNumber(r.a or 0))
            end
            imgui.TableSetColumnIndex(4); imgui.Text(r.k or '')
            imgui.TableSetColumnIndex(5); imgui.Text(r.c and ('#' .. r.c) or '')
            imgui.TableSetColumnIndex(6); imgui.Text(r.src or 'Other')
            imgui.TableSetColumnIndex(7); imgui.Text(r.job or '')
        end
        imgui.EndTable()
    end
end

return { OnText = OnText, Tick = Tick, Draw = Draw, Save = Save, X = X }
end)()
-- ===== end Exp History tab =====
-- ===== Settings tab =====
-- Turns tabs and background checks on or off. Saved in window_settings.lua: hiddenTabs[name] and
-- off[key]. A hidden History or Metrics tab also stops that tab's recording.
info.settings = (function()
local TABS = { 'Status', 'Jobs', 'Combat', 'Crafting', 'Magic', 'Rank', 'Currencies', 'Resets', 'Warps',
    'Key Items', 'Quests', 'Missions', 'Items', 'LFP', 'Gil History', 'Exp History', 'Abilities', 'Exp Camps', 'Metrics' }
-- Tabs whose background work stops when the tab is hidden.
local TAB_WORK = {
    ['Items'] = 'saving bag contents for the Items tab and /find',
    ['Gil History'] = 'recording gil changes',
    ['Exp History'] = 'recording EXP gains',
    ['Metrics'] = 'the damage parser running in the background',
}
local CHECKS = {
    { 'tally', 'Gil panel', 'The small Gil / Total gil / items panel on screen. Its item rows are set on the Gil panel items page.' },
    { 'bar', 'Bottom bar', 'The job and level bar at the bottom of the screen' },
    { 'expboost', 'EXP boost tracking', 'Watches for Dedication / EXP boost effects' },
    { 'currency', 'Currencies capture', 'Saves currencies when you open the Currencies menus' },
    { 'conquest', 'Conquest capture', 'Saves conquest region owners from the server' },
    { 'keyitems', 'Key item capture', 'Saves your key items from the server' },
    { 'log', 'Quest and mission log capture', 'Saves your quest and mission log from the server (also used to tell if subjob is unlocked)' },
    { 'fame', 'Fame and clamming from chat', 'Reads fame and clamming skill-up lines in chat' },
    { 'eschide', 'Keyboard: Esc x3 hides the window', 'Press Esc three times quickly to hide the Character Info window (Esc still reaches the game)' },
    { 'padhide', 'Controller: B x3 hides, X x3 shows the window', 'On an Xbox controller, press B three times quickly to hide the Character Info window, or X three times quickly to show it (the presses still reach the game)' },
}

local function WS() return info.windowSettings or {} end

local function Tab(name)
    local h = WS().hiddenTabs
    return not (h and h[name])
end

local function On(key)
    local o = WS().off
    return not (o and o[key])
end

local function Set(field, key, value)
    info.windowSettings = info.windowSettings or {}
    local t = info.windowSettings[field] or {}
    t[key] = (not value) and true or nil
    if (next(t) == nil) then t = nil end
    info.windowSettings[field] = t
    info.SaveWindowSettings()
end

local function DrawGeneral()
    imgui.Text('Window')
    local top = { WS().onTop == true }
    if (imgui.Checkbox('Always on top##setontop', top)) then
        info.windowSettings = info.windowSettings or {}
        info.windowSettings.onTop = top[1] or nil
        info.SaveWindowSettings()
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Keeps the Character Info window, its Show / Hide button and the walkthrough and key item windows\nin front of other addon windows (XIUI and others) and the game menus.\nOther windows still come forward while you click or drag them.')
    end
    if (top[1]) then
        imgui.Indent(20)
        local hide = { WS().hideOverlays ~= false }
        if (imgui.Checkbox('Hide XIUI and other overlays while the window is open##sethideov', hide)) then
            info.windowSettings.hideOverlays = (not hide[1]) and false or nil
            info.SaveWindowSettings()
        end
        if (imgui.IsItemHovered()) then
            imgui.SetTooltip('XIUI draws on a layer that is always above every window, so it can only be kept\nout of the way by hiding it. They come back as soon as you hide this window.')
        end
        imgui.Unindent(20)
    end
    imgui.Separator()
    imgui.Text('Tabs')
    imgui.TextDisabled('Untick a tab to hide it. Settings always stays.')
    if (imgui.BeginTable('##settabs', 3)) then
        for _, name in ipairs(TABS) do
            imgui.TableNextColumn()
            local v = { Tab(name) }
            if (imgui.Checkbox(name .. '##settab', v)) then Set('hiddenTabs', name, v[1]) end
            if (TAB_WORK[name] and imgui.IsItemHovered()) then
                imgui.SetTooltip('Hiding this tab also stops ' .. TAB_WORK[name] .. '.')
            end
        end
        imgui.EndTable()
    end
    imgui.Separator()
    imgui.Text('Background checks')
    imgui.TextDisabled('Untick to stop a check from running. Hover for what each one does.')
    local aggro = { WS().aggroTint == true }
    if (imgui.Checkbox('Aggro warning tint##setaggro', aggro)) then
        info.windowSettings = info.windowSettings or {}
        info.windowSettings.aggroTint = aggro[1] or nil
        info.SaveWindowSettings()
    end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Same as the Aggro checkbox above the tabs') end
    for _, c in ipairs(CHECKS) do
        local v = { On(c[1]) }
        if (imgui.Checkbox(c[2] .. '##setchk' .. c[1], v)) then Set('off', c[1], v[1]) end
        if (imgui.IsItemHovered()) then imgui.SetTooltip(c[3]) end
    end
    imgui.Spacing()
    imgui.TextDisabled('Saved for next time. Changes take effect right away.')
end

-- Gil panel: whether it shows, then which item rows it lists (the Item options controls).
local function DrawGilPanel()
    local v = { On('tally') }
    if (imgui.Checkbox('Show the gil panel##setgilpanel', v)) then Set('off', 'tally', v[1]) end
    if (imgui.IsItemHovered()) then imgui.SetTooltip('The small Gil / Total gil / items panel on screen') end
    if (not v[1]) then imgui.SameLine(); imgui.TextDisabled('(hidden: the settings below apply when it is shown)') end
    imgui.Separator()
    info.tallycfg.DrawBody()
end

local function Draw()
    -- /info item options jumps straight to the Gil panel page.
    local jump = info.selectSettings
    info.selectSettings = nil
    if (imgui.BeginTabBar('##settingspages')) then
        local f = (jump == 'general') and (ImGuiTabItemFlags_SetSelected or 2) or 0
        local open
        if (f ~= 0) then open = imgui.BeginTabItem('Tabs and checks', nil, f) else open = imgui.BeginTabItem('Tabs and checks') end
        if (open) then
            DrawGeneral()
            imgui.EndTabItem()
        end
        f = (jump == 'items') and (ImGuiTabItemFlags_SetSelected or 2) or 0
        if (f ~= 0) then open = imgui.BeginTabItem('Gil panel items', nil, f) else open = imgui.BeginTabItem('Gil panel items') end
        if (open) then
            DrawGilPanel()
            imgui.EndTabItem()
        end
        imgui.EndTabBar()
    end
end

return { Tab = Tab, On = On, Draw = Draw }
end)()
-- ===== end Settings tab =====
-- ===== Abilities tab =====
-- Look up job abilities, spells, songs, ninjutsu, job traits, blood pacts, pet commands, wyvern
-- abilities and weapon skills: which jobs get each one and at what level, plus details from its
-- HorizonXI wiki page. Data in skills_data.lua next to this file (loaded on first use).
info.abilities = (function()
local A = { data = nil, err = nil, job = nil, cat = nil, search = { '' }, mine = { false }, sel = nil, cats = nil }
local JOB_ORDER = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG', 'SMN' }
local JOB_FULL = { WAR = 'Warrior', MNK = 'Monk', WHM = 'White Mage', BLM = 'Black Mage', RDM = 'Red Mage', THF = 'Thief',
    PLD = 'Paladin', DRK = 'Dark Knight', BST = 'Beastmaster', BRD = 'Bard', RNG = 'Ranger', SAM = 'Samurai', NIN = 'Ninja',
    DRG = 'Dragoon', SMN = 'Summoner' }

local function Load()
    local paths = {}
    if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'skills_data.lua' end
    paths[#paths + 1] = AshitaCore:GetInstallPath() .. 'addons\\infoexporter\\skills_data.lua'
    for _, p in ipairs(paths) do
        local chunk = loadfile(p)
        if (chunk ~= nil) then
            local ok, t = pcall(chunk)
            if (ok and type(t) == 'table') then
                A.data = t
                local set = {}
                for _, e in ipairs(t) do set[e.c] = true end
                A.cats = SortedKeys(set)
                return
            end
        end
    end
    A.data, A.cats = {}, {}
    A.err = 'skills_data.lua was not found (it should be next to infoexporter.lua).'
end

-- This character's level in a job (live from the game, else from the last save).
local function MyLevel(abbr)
    local id
    for i, n in pairs(JobNames) do if (n == abbr) then id = i end end
    if (id == nil) then return 0 end
    local ok, lv = pcall(function() return AshitaCore:GetMemoryManager():GetPlayer():GetJobLevel(id) end)
    if (ok and tonumber(lv) and lv > 0) then return lv end
    local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    local d = nm and infoData[nm]
    return (d and d.jobs and d.jobs[id]) or 0
end

local function JobsText(e)
    local t = {}
    for _, j in ipairs(JOB_ORDER) do
        local lv = e.j[j]
        if (lv ~= nil) then t[#t + 1] = (lv > 0) and (j .. ' ' .. lv) or j end
    end
    return table.concat(t, ', ')
end

local function DrawDetails()
    local e = A.sel
    if (e == nil) then
        imgui.TextDisabled('Click a row to see its details here.')
        return
    end
    imgui.TextColored({ 1.0, 0.85, 0.4, 1.0 }, e.n)
    imgui.SameLine(); imgui.TextDisabled('(' .. e.c .. ')')
    imgui.PushTextWrapPos(0)
    imgui.Text((e.r and 'Jobs: ' or 'Jobs and levels: ') .. JobsText(e))
    if (e.r) then imgui.Text('Needs: ' .. e.r) end
    for _, kv in ipairs(e.d or {}) do
        imgui.TextDisabled(kv[1] .. ':'); imgui.SameLine(); imgui.Text(kv[2])
    end
    imgui.PopTextWrapPos()
end

local function Draw()
    if (A.data == nil) then Load() end
    if (A.err) then imgui.Text(A.err); return end
    local LX = 110

    imgui.Text('Job:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(220)
    if (imgui.BeginCombo('##abjob', A.job and (A.job .. ' - ' .. JOB_FULL[A.job]) or 'All jobs')) then
        if (imgui.Selectable('All jobs##aball', A.job == nil)) then A.job = nil end
        for _, j in ipairs(JOB_ORDER) do
            if (imgui.Selectable(j .. ' - ' .. JOB_FULL[j] .. '##abj' .. j, A.job == j)) then A.job = j end
        end
        imgui.EndCombo()
    end
    imgui.SameLine()
    local mainId = AshitaCore:GetMemoryManager():GetPlayer():GetMainJob()
    if (JobNames[mainId] and JOB_FULL[JobNames[mainId]] and imgui.SmallButton('My job##abmine')) then A.job = JobNames[mainId] end

    imgui.Text('Type:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(220)
    if (imgui.BeginCombo('##abcat', A.cat or 'All types')) then
        if (imgui.Selectable('All types##aballc', A.cat == nil)) then A.cat = nil end
        for i, c in ipairs(A.cats) do
            if (imgui.Selectable(c .. '##abc' .. i, A.cat == c)) then A.cat = c end
        end
        imgui.EndCombo()
    end

    imgui.Text('Name:'); imgui.SameLine(LX)
    imgui.SetNextItemWidth(220)
    imgui.InputText('##absearch', A.search, 64)
    imgui.SameLine(); imgui.TextDisabled('part of a name, like "cure" or "blade"')

    imgui.Text('My level:'); imgui.SameLine(LX)
    imgui.Checkbox('Only what I have now##abmy', A.mine)
    if (imgui.IsItemHovered()) then imgui.SetTooltip('Hides anything above your current level in each job (weapon skills are not level based, so they stay)') end

    if (imgui.Button('Clear filters##ab')) then A.job, A.cat, A.search[1], A.mine[1] = nil, nil, '', false end
    imgui.Separator()

    -- One row per job that gets it (Cure: WHM 1, RDM 3, PLD 5 are three rows).
    local q = A.search[1]:lower()
    local rows = {}
    local myLv = {}
    for _, e in ipairs(A.data) do
        if ((A.cat == nil or e.c == A.cat) and (q == '' or e.n:lower():find(q, 1, true))) then
            for j, lv in pairs(e.j) do
                if (A.job == nil or A.job == j) then
                    local ok = true
                    if (A.mine[1] and lv > 0) then
                        if (myLv[j] == nil) then myLv[j] = MyLevel(j) end
                        ok = lv <= myLv[j]
                    end
                    if (ok) then rows[#rows + 1] = { e = e, j = j, lv = lv } end
                end
            end
        end
    end
    local jobIdx = {}
    for i, j in ipairs(JOB_ORDER) do jobIdx[j] = i end
    table.sort(rows, function(a, b)
        if (a.j ~= b.j) then return (jobIdx[a.j] or 99) < (jobIdx[b.j] or 99) end
        if (a.lv ~= b.lv) then return a.lv < b.lv end
        return a.e.n < b.e.n
    end)
    imgui.Text(string.format('%d shown', #rows))

    local cols = { 'Name', 'Job', 'Level', 'Type', 'Needs' }
    local flags = bit.bor(ImGuiTableFlags_ScrollY, ImGuiTableFlags_RowBg, ImGuiTableFlags_Borders, ImGuiTableFlags_Resizable)
    if (imgui.BeginTable('##abilities', #cols, flags, { 0, -190 })) then
        imgui.TableSetupScrollFreeze(0, 1)
        imgui.TableSetupColumn('Name')
        imgui.TableSetupColumn('Job', ImGuiTableColumnFlags_WidthFixed, 45)
        imgui.TableSetupColumn('Level', ImGuiTableColumnFlags_WidthFixed, 45)
        imgui.TableSetupColumn('Type')
        imgui.TableSetupColumn('Needs')
        local st = info.SortHeader('abilities', cols)
        info.SortRows(rows, st, {
            function(r) return r.e.n end,
            function(r) return jobIdx[r.j] end,
            function(r) return r.lv end,
            function(r) return r.e.c end,
            function(r) return r.e.r end,
        })
        for i, r in ipairs(rows) do
            imgui.TableNextRow()
            imgui.TableSetColumnIndex(0)
            if (imgui.Selectable(r.e.n .. '##abr' .. i, A.sel == r.e, ImGuiSelectableFlags_SpanAllColumns or 2)) then A.sel = r.e end
            imgui.TableSetColumnIndex(1); imgui.Text(r.j)
            imgui.TableSetColumnIndex(2); imgui.Text(r.lv > 0 and tostring(r.lv) or '-')
            imgui.TableSetColumnIndex(3); imgui.Text(r.e.c)
            imgui.TableSetColumnIndex(4); imgui.Text(r.e.r or '')
        end
        imgui.EndTable()
    end
    if (info.BeginChild('##abdetails', { 0, -22 }, true)) then
        DrawDetails()
    end
    imgui.EndChild()
    imgui.TextDisabled('Data from the HorizonXI wiki (CC BY-SA 4.0).')
end

return { Draw = Draw }
end)()
-- ===== end Abilities tab =====
-- ===== end Exp Camps tab =====

-- ===== Aggro warning tint =====
-- Optional (Status tab checkbox, saved in window_settings.lua as aggroTint). Tints the screen
-- light blue while you're within 13 yalms of a monster that can aggro you by sound, and light red
-- within 20 yalms of one that can aggro you by sight (both = both tints). Which monsters aggro and
-- how comes from aggro_mobs.lua (built from the HorizonXI wiki bestiary). Simplified on purpose:
-- sight is treated as a full circle (no facing check) and walls are ignored.
info.aggro = (function()
local A = { data = nil, lastScan = -1, sound = false, sight = false, zoneId = nil, zoneName = nil }
local SOUND_RANGE, SIGHT_RANGE = 13, 20
local BUFF_INVISIBLE, BUFF_SNEAK = 69, 71

local function Load()
    A.data = {}
    local paths = {}
    if (addon ~= nil and type(addon.path) == 'string') then paths[#paths + 1] = addon.path .. 'aggro_mobs.lua' end
    paths[#paths + 1] = AshitaCore:GetInstallPath() .. 'addons\\infoexporter\\aggro_mobs.lua'
    for _, p in ipairs(paths) do
        local chunk = loadfile(p)
        if (chunk ~= nil) then
            local ok, t = pcall(chunk)
            if (ok and type(t) == 'table') then A.data = t; return end
        end
    end
end

local function Enabled()
    return info.windowSettings ~= nil and info.windowSettings.aggroTint == true
end

-- Highest entity slot to scan: all 2303 when this Ashita build allows it (some zones use slots
-- past 1023), else 1023.
local function MaxIndex(ent)
    if (A.maxIndex == nil) then
        local ok = pcall(function() return ent:GetRawEntity(2303) end)
        A.maxIndex = ok and 2303 or 1023
    end
    return A.maxIndex
end

-- Levels below you where a monster becomes "Too Weak" (no aggro): 7 at level 1, 20 at level 75.
local function TooWeakGap(lvl)
    return math.floor(7 + (math.max(lvl, 1) - 1) * 13 / 74 + 0.5)
end

-- The wiki row for this monster in this zone (or its first row if the zone isn't listed).
local function Row(name, zoneName)
    local rows = A.data[(name:lower():gsub("^%s+", ""):gsub("%s+$", ""))]
    if (rows == nil) then return nil end
    for _, r in ipairs(rows) do
        if (r[1] == zoneName) then return r end
    end
    return rows[1]
end

local function Scan()
    A.sound, A.sight = false, false
    local mem = AshitaCore:GetMemoryManager()
    local player = mem:GetPlayer()
    local ent = mem:GetEntity()
    local party = mem:GetParty()
    local myLvl = player:GetMainJobLevel()
    if (myLvl == nil or myLvl == 0) then return end

    local zoneId = party:GetMemberZone(0)
    if (zoneId ~= A.zoneId) then
        A.zoneId = zoneId
        A.zoneName = AshitaCore:GetResourceManager():GetString('zones.names', zoneId)
    end

    -- Sneak stops normal sound aggro, Invisible stops normal sight aggro.
    local sneak, invis = false, false
    for _, b in pairs(player:GetBuffs()) do
        if (b == BUFF_SNEAK) then sneak = true elseif (b == BUFF_INVISIBLE) then invis = true end
    end
    -- Resting (status 33) makes even Too Weak monsters aggro.
    local myIndex = party:GetMemberTargetIndex(0)
    local resting = (ent:GetStatus(myIndex) == 33)
    local minLvl = resting and 0 or (myLvl - TooWeakGap(myLvl) + 1)

    for i = 1, MaxIndex(ent) do
        if (ent:GetRawEntity(i) ~= nil and bit.band(ent:GetSpawnFlags(i), 0x10) ~= 0
            and bit.band(ent:GetRenderFlags0(i), 0x200) ~= 0 and ent:GetHPPercent(i) > 0
            and ent:GetClaimStatus(i) == 0) then
            local dist = math.sqrt(ent:GetDistance(i))
            if (dist <= SIGHT_RANGE) then
                local r = Row(ent:GetName(i) or '', A.zoneName)
                if (r ~= nil and r[3] >= minLvl) then
                    local f = r[4]
                    if (dist <= SOUND_RANGE and f:find('h', 1, true) and (not sneak or f:find('u', 1, true))) then A.sound = true end
                    if (f:find('s', 1, true) and (not invis or f:find('t', 1, true))) then A.sight = true end
                end
            end
        end
        if (A.sound and A.sight) then break end
    end
end

local function Present()
    if (not Enabled()) then return end
    local now = os.clock()
    if (now - A.lastScan >= 0.25) then
        A.lastScan = now
        if (A.data == nil) then Load() end
        local ok = pcall(Scan)
        if (not ok) then A.sound, A.sight = false, false end
    end
    if (not (A.sound or A.sight)) then return end
    local io = imgui.GetIO()
    local w, h = io.DisplaySize.x, io.DisplaySize.y
    local dl = imgui.GetBackgroundDrawList()
    if (A.sound) then dl:AddRectFilled({ 0, 0 }, { w, h }, imgui.GetColorU32({ 0.3, 0.55, 1.0, 0.14 })) end
    if (A.sight) then dl:AddRectFilled({ 0, 0 }, { w, h }, imgui.GetColorU32({ 1.0, 0.3, 0.3, 0.14 })) end
end

-- Checkbox for the Status tab.
local function DrawOption()
    local v = { Enabled() }
    if (imgui.Checkbox('Aggro warning tint##aggro', v)) then
        info.windowSettings = info.windowSettings or {}
        info.windowSettings.aggroTint = v[1] or nil
        info.SaveWindowSettings()
    end
    if (imgui.IsItemHovered()) then
        imgui.SetTooltip('Light blue tint: within 13 yalms of a monster that aggros you by sound.\nLight red tint: within 20 yalms of one that aggros you by sight.\nUses the HorizonXI wiki bestiary. Ignores facing and walls.')
    end
end

-- /info aggro : lists the monsters within 25 yalms and why each one does or doesn't tint.
local function Diag()
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    if (A.data == nil) then Load() end
    local n = 0
    for _ in pairs(A.data) do n = n + 1 end
    local mem = AshitaCore:GetMemoryManager()
    local player, ent, party = mem:GetPlayer(), mem:GetEntity(), mem:GetParty()
    local myLvl = player:GetMainJobLevel()
    local zoneId = party:GetMemberZone(0)
    local zoneName = AshitaCore:GetResourceManager():GetString('zones.names', zoneId)
    local sneak, invis = false, false
    for _, b in pairs(player:GetBuffs()) do
        if (b == BUFF_SNEAK) then sneak = true elseif (b == BUFF_INVISIBLE) then invis = true end
    end
    local minLvl = myLvl - TooWeakGap(myLvl) + 1
    say(string.format('Aggro tint %s. Monsters in data: %d. Zone %s = "%s". Level %d (Too Weak below %d). Sneak %s, Invisible %s.',
        Enabled() and 'ON' or 'OFF', n, tostring(zoneId), tostring(zoneName), myLvl or 0, minLvl, tostring(sneak), tostring(invis)))
    local shown = 0
    for i = 1, MaxIndex(ent) do
        if (ent:GetRawEntity(i) ~= nil and bit.band(ent:GetSpawnFlags(i), 0x10) ~= 0) then
            local dist = math.sqrt(ent:GetDistance(i))
            if (dist <= 25 and shown < 15) then
                shown = shown + 1
                local name = ent:GetName(i) or ''
                local r = Row(name, zoneName)
                local why = {}
                if (bit.band(ent:GetRenderFlags0(i), 0x200) == 0) then why[#why + 1] = 'not rendered' end
                if (ent:GetHPPercent(i) <= 0) then why[#why + 1] = 'dead' end
                if (ent:GetClaimStatus(i) ~= 0) then why[#why + 1] = 'claimed' end
                if (r == nil) then why[#why + 1] = 'not in aggro list'
                else
                    if (r[1] ~= zoneName) then why[#why + 1] = 'zone row not found, using ' .. r[1] end
                    if (r[3] < minLvl) then why[#why + 1] = 'too weak (max lvl ' .. r[3] .. ')' end
                end
                say(string.format('  %s  %.1f yalms  flags=%s  %s', name, dist, r and r[4] or '-',
                    (#why > 0) and table.concat(why, ', ') or 'counts'))
            end
        end
    end
    if (shown == 0) then say('  No monsters within 25 yalms.') end
end

return { Present = Present, DrawOption = DrawOption, Diag = Diag }
end)()
-- ===== end Aggro warning tint =====

-- ===== Window color themes =====
-- A Theme dropdown (Status tab) recolors the Character Info window and its Show / Hide button.
-- The choice is saved as windowSettings.theme. "Default" pushes nothing, so the normal Ashita
-- look stays. Each theme is built from a few base colors; hover / active shades are derived.
info.theme = (function()
    local function mix(c, f, a) -- lighten (f > 0) or darken (f < 0) a color
        local o = {}
        for i = 1, 3 do
            local v = c[i]
            o[i] = (f >= 0) and (v + (1 - v) * f) or (v * (1 + f))
        end
        o[4] = a or c[4] or 1
        return o
    end
    -- name, window background, frame (inputs / tabs), accent (buttons / headers), text
    local BASE = {
        { 'Default' },
        { 'Midnight', { 0.06, 0.06, 0.09, 0.96 }, { 0.14, 0.15, 0.22 }, { 0.30, 0.34, 0.55 }, { 0.90, 0.90, 0.95 } },
        { 'Crimson',  { 0.10, 0.05, 0.06, 0.96 }, { 0.26, 0.10, 0.12 }, { 0.62, 0.16, 0.20 }, { 0.96, 0.90, 0.90 } },
        { 'Forest',   { 0.05, 0.09, 0.06, 0.96 }, { 0.12, 0.22, 0.14 }, { 0.22, 0.50, 0.28 }, { 0.90, 0.96, 0.90 } },
        { 'Amethyst', { 0.08, 0.05, 0.11, 0.96 }, { 0.20, 0.12, 0.28 }, { 0.46, 0.28, 0.66 }, { 0.94, 0.90, 0.98 } },
        { 'Ocean',    { 0.04, 0.08, 0.11, 0.96 }, { 0.08, 0.20, 0.27 }, { 0.12, 0.46, 0.60 }, { 0.88, 0.95, 0.98 } },
        { 'Gold',     { 0.10, 0.08, 0.04, 0.96 }, { 0.25, 0.20, 0.09 }, { 0.62, 0.47, 0.14 }, { 0.98, 0.94, 0.84 } },
        { 'Slate',    { 0.11, 0.11, 0.12, 0.96 }, { 0.22, 0.23, 0.25 }, { 0.40, 0.42, 0.46 }, { 0.92, 0.92, 0.92 } },
        { 'Light',    { 0.93, 0.93, 0.95, 0.97 }, { 0.82, 0.83, 0.87 }, { 0.55, 0.65, 0.85 }, { 0.08, 0.08, 0.10 } },
    }
    local NAMES, COLORS = {}, {}
    for _, b in ipairs(BASE) do
        NAMES[#NAMES + 1] = b[1]
        if (b[2] ~= nil) then
            local bg, fr, ac, tx = b[2], b[3], b[4], b[5]
            local light = (bg[1] > 0.5)
            local up = light and -0.12 or 0.15
            COLORS[b[1]] = {
                { 'ImGuiCol_Text', mix(tx, 0, 1) },
                { 'ImGuiCol_TextDisabled', mix(tx, light and 0.45 or -0.45) },
                { 'ImGuiCol_WindowBg', bg },
                { 'ImGuiCol_ChildBg', { 0, 0, 0, 0 } },
                { 'ImGuiCol_PopupBg', mix(bg, 0, 0.98) },
                { 'ImGuiCol_Border', mix(ac, -0.3, 0.6) },
                { 'ImGuiCol_FrameBg', mix(fr, 0, 1) },
                { 'ImGuiCol_FrameBgHovered', mix(fr, up, 1) },
                { 'ImGuiCol_FrameBgActive', mix(fr, up * 2, 1) },
                { 'ImGuiCol_TitleBg', mix(fr, light and 0 or -0.2, 1) },
                { 'ImGuiCol_TitleBgActive', mix(ac, -0.25, 1) },
                { 'ImGuiCol_TitleBgCollapsed', mix(fr, 0, 0.7) },
                { 'ImGuiCol_ScrollbarBg', mix(bg, 0, 0.6) },
                { 'ImGuiCol_ScrollbarGrab', mix(fr, up, 1) },
                { 'ImGuiCol_ScrollbarGrabHovered', mix(ac, 0, 1) },
                { 'ImGuiCol_ScrollbarGrabActive', mix(ac, up, 1) },
                { 'ImGuiCol_CheckMark', mix(ac, light and -0.3 or 0.45, 1) },
                { 'ImGuiCol_SliderGrab', mix(ac, 0.1, 1) },
                { 'ImGuiCol_SliderGrabActive', mix(ac, 0.3, 1) },
                { 'ImGuiCol_Button', mix(ac, 0, 0.75) },
                { 'ImGuiCol_ButtonHovered', mix(ac, up, 1) },
                { 'ImGuiCol_ButtonActive', mix(ac, up * 2, 1) },
                { 'ImGuiCol_Header', mix(ac, 0, 0.55) },
                { 'ImGuiCol_HeaderHovered', mix(ac, up, 0.8) },
                { 'ImGuiCol_HeaderActive', mix(ac, up * 2, 1) },
                { 'ImGuiCol_Separator', mix(ac, -0.2, 0.6) },
                { 'ImGuiCol_Tab', mix(fr, 0, 1) },
                { 'ImGuiCol_TabHovered', mix(ac, up, 1) },
                { 'ImGuiCol_TabActive', mix(ac, 0, 1) },
                { 'ImGuiCol_TabSelected', mix(ac, 0, 1) },
                { 'ImGuiCol_TabUnfocused', mix(fr, 0, 1) },
                { 'ImGuiCol_TabUnfocusedActive', mix(ac, -0.2, 1) },
                { 'ImGuiCol_TabDimmed', mix(fr, 0, 1) },
                { 'ImGuiCol_TabDimmedSelected', mix(ac, -0.2, 1) },
                { 'ImGuiCol_TableHeaderBg', mix(fr, up, 1) },
                { 'ImGuiCol_TableBorderStrong', mix(ac, -0.3, 0.8) },
                { 'ImGuiCol_TableBorderLight', mix(ac, -0.3, 0.4) },
                { 'ImGuiCol_TableRowBgAlt', light and { 0, 0, 0, 0.05 } or { 1, 1, 1, 0.04 } },
                { 'ImGuiCol_PlotHistogram', mix(ac, 0.2, 1) },
                { 'ImGuiCol_TextSelectedBg', mix(ac, 0, 0.45) },
                { 'ImGuiCol_ResizeGrip', mix(ac, 0, 0.3) },
                { 'ImGuiCol_ResizeGripHovered', mix(ac, 0, 0.7) },
                { 'ImGuiCol_ResizeGripActive', mix(ac, up, 0.95) },
            }
        end
    end

    local function Current()
        local n = info.windowSettings and info.windowSettings.theme
        return (n ~= nil and COLORS[n] ~= nil) and n or 'Default'
    end

    -- Push the theme's colors; returns how many were pushed (pass it to Pop). Color names this
    -- imgui build doesn't have are skipped.
    local function Push()
        local list = COLORS[Current()]
        if (list == nil) then return 0 end
        local n = 0
        for _, e in ipairs(list) do
            local id = _G[e[1]]
            if (id ~= nil) then
                imgui.PushStyleColor(id, e[2])
                n = n + 1
            end
        end
        return n
    end
    local function Pop(n)
        if (n ~= nil and n > 0) then imgui.PopStyleColor(n) end
    end

    local function DrawOption()
        local cur = Current()
        imgui.PushItemWidth(140)
        if (imgui.BeginCombo('Theme##infotheme', cur)) then
            for _, n in ipairs(NAMES) do
                if (imgui.Selectable(n, n == cur)) then
                    info.windowSettings = info.windowSettings or {}
                    info.windowSettings.theme = (n ~= 'Default') and n or nil
                    info.SaveWindowSettings()
                end
            end
            imgui.EndCombo()
        end
        imgui.PopItemWidth()
        if (imgui.IsItemHovered()) then imgui.SetTooltip('Colors for this window. Saved for next time.') end
    end

    return { Push = Push, Pop = Pop, DrawOption = DrawOption, Names = NAMES }
end)()
-- ===== end Window color themes =====

-- The Character Info window's spot and size and the Show button's spot are saved to
-- window_settings.lua so they survive an addon reload. Kept in the `info` table (not new locals)
-- because the main chunk is close to Lua's 200 local limit.
info.windowFile = infoDir .. '\\window_settings.lua'
function info.SaveWindowSettings()
    ashita.fs.create_dir(infoDir)
    local f = io.open(info.windowFile, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(info.windowSettings or {}))
    f:close()
end
function info.LoadWindowSettings()
    local saved = ReadInfo(info.windowFile)
    info.windowSettings = (type(saved) == 'table') and saved or {}
    local ws = info.windowSettings
    if (tonumber(ws.showX) and tonumber(ws.showY)) then
        info.hideButtonPos = { ws.showX, ws.showY }
        info.showMoved = true
    end
    info.windowApplied = false
end

info.autoOpen = true -- open the window by default once a character is logged in

local function DrawInfoWindow()
    info.ourFocus, info.ourFocusNext = info.ourFocusNext, false -- which of our windows had focus last frame (Always on top)
    info.showClickRect = nil -- set again below while the Show / Hide button is drawn
    -- Close the window if we're back at character select so it doesn't stay on screen; it opens
    -- again by itself once a character is logged in.
    if (not IsLoggedIn()) then
        infoVisible[1] = false
        info.autoOpen = true
        return
    end

    -- Open by default: on addon load and after every login, the window opens on its own
    -- (/info, the X and the Hide button all hide it to the Show button).
    if (info.autoOpen) then
        info.autoOpen = false
        local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
        if (nm ~= nil and nm ~= '') then infoSelected = nm end
        infoVisible[1] = true
        -- Starts hidden: only the Show button is on screen until you click it.
        info.windowHidden = true
        if (info.hideButtonPos == nil) then
            -- No saved Show button spot yet: put it near the top right of the saved window spot.
            local ws = info.windowSettings or {}
            if (tonumber(ws.winX) and tonumber(ws.winY) and tonumber(ws.winW)) then
                info.hideButtonPos = { ws.winX + ws.winW - 50, ws.winY + 26 }
            else
                info.hideButtonPos = { 100, 100 }
            end
        end
        lastAutoRefresh = -AUTO_REFRESH_SECONDS -- refresh this character's data right away
    end

    if (not infoVisible[1]) then return end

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
    -- The separate Show / Hide button. It is always on screen while the window is in use: it reads
    -- Show while the window is hidden and Hide while it is showing, so the window can be hidden
    -- from here or from the Hide button inside the window.
    do
        local p = info.hideButtonPos or { 100, 100 }
        imgui.SetNextWindowPos(p, ImGuiCond_Always)
        imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 })
        local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoResize,
            ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoCollapse, ImGuiWindowFlags_NoMove,
            ImGuiWindowFlags_AlwaysAutoResize, ImGuiWindowFlags_NoBackground, ImGuiWindowFlags_NoSavedSettings)
        local themeN = info.theme.Push()
        info.KeepOnTop()
        if (imgui.Begin('Character Info##shown', { true }, flags)) then
            local clicked = imgui.Button((info.windowHidden and 'Show' or 'Hide') .. '##infowindow')
            -- Remember the button's spot so its clicks are kept from reaching the game.
            pcall(function()
                local a, b = imgui.GetItemRectMin()
                local c, e = imgui.GetItemRectMax()
                if (type(a) == 'table') then a, b = a.x or a[1], a.y or a[2] end
                if (type(c) == 'table') then c, e = c.x or c[1], c.y or c[2] end
                info.showClickRect = { a, b, c, e }
                -- Another addon's window (a map, say) covering the button: its clicks are left alone.
                local mx, my = imgui.GetMousePos()
                if (type(mx) == 'table') then mx, my = mx.x or mx[1], mx.y or mx[2] elseif (type(mx) == 'userdata') then mx, my = mx.x, mx.y end
                local over = mx ~= nil and mx >= a and mx <= c and my >= b and my <= e
                info.showCovered = over and not imgui.IsWindowHovered() or false
            end)
            -- Shift + left click on the Show button picks it up; it follows the mouse until the
            -- button is released. A click that moved it does not show the window.
            local okS, shift = pcall(function() return imgui.GetIO().KeyShift == true end)
            shift = okS and shift
            local okM, a, b = pcall(imgui.GetMousePos)
            local mx, my = nil, nil
            if (okM) then
                if (type(a) == 'table') then mx, my = a.x or a[1], a.y or a[2] else mx, my = a, b end
            end
            if (info.showDrag ~= nil) then
                if (imgui.IsMouseDown(0) and mx ~= nil) then
                    local nx, ny = mx - info.showDrag[1], my - info.showDrag[2]
                    if (nx ~= p[1] or ny ~= p[2]) then info.showDrag[3] = true end
                    info.hideButtonPos = { nx, ny }
                    info.showMoved = true
                else
                    if (info.showDrag[3]) then
                        clicked = false
                        info.windowSettings = info.windowSettings or {}
                        info.windowSettings.showX, info.windowSettings.showY = info.hideButtonPos[1], info.hideButtonPos[2]
                        info.SaveWindowSettings()
                    end
                    info.showDrag = nil
                end
            elseif (shift and mx ~= nil and imgui.IsItemHovered() and imgui.IsMouseClicked(0)) then
                info.showDrag = { mx - p[1], my - p[2], false }
            end
            if (clicked and not shift and info.showDrag == nil) then info.windowHidden = not info.windowHidden end
        end
        imgui.End()
        info.theme.Pop(themeN)
        imgui.PopStyleVar(1)
        if (info.windowHidden) then return end
    end

    local ws = info.windowSettings or {}
    if (not info.windowApplied) then
        info.windowApplied = true
        if (tonumber(ws.winX) and tonumber(ws.winY)) then imgui.SetNextWindowPos({ ws.winX, ws.winY }, ImGuiCond_Always) end
        if (tonumber(ws.winW) and tonumber(ws.winH)) then
            imgui.SetNextWindowSize({ ws.winW, ws.winH }, ImGuiCond_Always)
        else
            imgui.SetNextWindowSize({ 480, 420 }, ImGuiCond_FirstUseEver)
        end
    end
    local themeCount = info.theme.Push()
    info.KeepOnTop()
    if (imgui.Begin('Character Info', infoVisible)) then
        info.NoteFocus()
        -- Save the window's spot and size once it stops moving (mouse released).
        if (not imgui.IsMouseDown(0)) then
            local okP, wx, wy = pcall(imgui.GetWindowPos)
            if (okP and type(wx) == 'table') then wx, wy = wx.x or wx[1], wx.y or wx[2] end
            local ww, wh = imgui.GetWindowWidth(), imgui.GetWindowHeight()
            if (okP and wx ~= nil and (wx ~= ws.winX or wy ~= ws.winY or ww ~= ws.winW or wh ~= ws.winH)) then
                info.windowSettings = ws
                ws.winX, ws.winY, ws.winW, ws.winH = wx, wy, ww, wh
                info.SaveWindowSettings()
            end
        end
        if (imgui.BeginCombo('Character', infoSelected or 'none')) then
            for _, n in ipairs(SortedKeys(infoData)) do
                if (imgui.Selectable(n, n == infoSelected)) then infoSelected = n end
            end
            imgui.EndCombo()
        end

        -- Hide button at the top right: hides the whole window except a Show button in its place.
        do
            local bw = imgui.CalcTextSize('Hide') + 8
            imgui.SameLine(math.max(imgui.GetWindowWidth() - bw - 10, 0))
            local bx, by = imgui.GetCursorScreenPos()
            info.lastHideButtonPos = { bx, by } -- used when the X hides the window
            if (imgui.Button('Hide##infowindow')) then
                -- The Show button appears where Hide was, unless it was moved with Shift + drag
                -- (then it keeps that spot until the addon is reloaded).
                if (not info.showMoved) then info.hideButtonPos = { bx, by } end
                info.windowHidden = true
            end
        end

        local d = infoSelected and infoData[infoSelected]
        if (d) then
            imgui.TextDisabled('Last updated: ' .. os.date('%Y-%m-%d %H:%M', d.updated))

            -- Total gil across every saved character.
            local totalGil = 0
            for _, c in pairs(infoData) do totalGil = totalGil + (c.gil or 0) end
            imgui.SameLine()
            imgui.Text('   Total gil: ' .. FormatNumber(totalGil))
            info.theme.DrawOption()
            info.aggro.DrawOption()
            info.DrawJobHeader(d)
            imgui.Separator()
            if (imgui.BeginTabBar('infotabs')) then
                if (info.settings.Tab('Status') and imgui.BeginTabItem('Status')) then
                    DrawStatus(d)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Jobs') and imgui.BeginTabItem('Jobs')) then
                    if (imgui.BeginTable('jobs', 2, ImGuiTableFlags_RowBg)) then
                        imgui.TableSetupColumn('Job')
                        imgui.TableSetupColumn('Level')
                        local st = info.SortHeader('jobs', { 'Job', 'Level' })
                        -- Jobs in alphabetical order (BLM, BLU, BRD, ...) unless a header was clicked.
                        local jobOrder = SortedKeys(JobNames)
                        table.sort(jobOrder, function(x, y) return JobNames[x] < JobNames[y] end)
                        info.SortRows(jobOrder, st, {
                            function(id) return JobNames[id] end,
                            function(id) return d.jobs[id] or 0 end,
                        })
                        for _, id in ipairs(jobOrder) do
                            imgui.TableNextRow()
                            imgui.TableSetColumnIndex(0); imgui.Text(JobNames[id])
                            imgui.TableSetColumnIndex(1); imgui.Text(tostring(d.jobs[id] or 0))
                        end
                        imgui.EndTable()
                    end
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Combat') and imgui.BeginTabItem('Combat')) then
                    info.DrawSkillsJob(d)
                    DrawSkillTable('combat', CombatSkills, d.combat, false)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Crafting') and imgui.BeginTabItem('Crafting')) then
                    info.DrawSkillsJob(d)
                    -- Clamming (HorizonXI's own skill) is listed with the crafts: ranks every 10 levels.
                    local craftNames, craftData = CraftSkills, d.crafts
                    if (d.clamming ~= nil and tonumber(d.clamming.skill)) then
                        craftNames, craftData = {}, {}
                        for k, v in pairs(CraftSkills) do craftNames[k] = v end
                        for k, v in pairs(d.crafts or {}) do craftData[k] = v end
                        local cs = tonumber(d.clamming.skill)
                        craftNames[99] = 'Clamming'
                        craftData[99] = { cs, math.min(math.floor(cs / 10), 10), 0 }
                    end
                    DrawSkillTable('crafts', craftNames, craftData, true)
                    if (d.clamming == nil) then
                        imgui.TextDisabled('Clamming: shows after your next clamming skill-up (or /info clamming <value>).')
                    end
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Magic') and imgui.BeginTabItem('Magic')) then
                    info.DrawSkillsJob(d)
                    DrawSkillTable('magic', MagicSkills, d.magic, false)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Rank') and imgui.BeginTabItem('Rank')) then
                    DrawRank(d)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Currencies') and imgui.BeginTabItem('Currencies')) then
                    DrawCurrencies(d)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Resets') and imgui.BeginTabItem('Resets')) then
                    DrawResets(d)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Warps') and imgui.BeginTabItem('Warps')) then
                    DrawWarps(d)
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Key Items') and imgui.BeginTabItem('Key Items')) then
                    DrawKeyItems(d)
                    imgui.EndTabItem()
                end
                local logTabFlags = info.guides.TabFlags('quests')
                local logTabOpen
                if (not info.settings.Tab('Quests')) then logTabOpen = false
                elseif (logTabFlags ~= 0) then logTabOpen = imgui.BeginTabItem('Quests', nil, logTabFlags) else logTabOpen = imgui.BeginTabItem('Quests') end
                if (logTabOpen) then
                    DrawLog(d, 'quests', QuestAreas)
                    imgui.EndTabItem()
                end
                local logTabFlags = info.guides.TabFlags('missions')
                local logTabOpen
                if (not info.settings.Tab('Missions')) then logTabOpen = false
                elseif (logTabFlags ~= 0) then logTabOpen = imgui.BeginTabItem('Missions', nil, logTabFlags) else logTabOpen = imgui.BeginTabItem('Missions') end
                if (logTabOpen) then
                    DrawLog(d, 'missions', MissionAreas)
                    imgui.EndTabItem()
                end
                -- /find selects this tab on the frame after it is typed.
                local itemsFlags = info.selectItemsTab and (ImGuiTabItemFlags_SetSelected or 2) or 0
                info.selectItemsTab = false
                local itemsOpen
                if (not info.settings.Tab('Items')) then
                    itemsOpen = false
                elseif (itemsFlags ~= 0) then
                    itemsOpen = imgui.BeginTabItem('Items', nil, itemsFlags)
                else
                    itemsOpen = imgui.BeginTabItem('Items')
                end
                if (itemsOpen) then
                    Items.Draw()
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('LFP') and imgui.BeginTabItem('LFP')) then
                    info.lfp.Draw()
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Gil History') and imgui.BeginTabItem('Gil History')) then
                    info.gilhist.Draw()
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Exp History') and imgui.BeginTabItem('Exp History')) then
                    info.exphist.Draw()
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Abilities') and imgui.BeginTabItem('Abilities')) then
                    info.abilities.Draw()
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Exp Camps') and imgui.BeginTabItem('Exp Camps')) then
                    info.expcamps.Draw()
                    imgui.EndTabItem()
                end
                if (info.settings.Tab('Metrics') and imgui.BeginTabItem('Metrics')) then
                    info.metrics.Draw()
                    imgui.EndTabItem()
                end
                local setFlags = info.selectSettings and (ImGuiTabItemFlags_SetSelected or 2) or 0
                local setOpen
                if (setFlags ~= 0) then setOpen = imgui.BeginTabItem('Settings', nil, setFlags) else setOpen = imgui.BeginTabItem('Settings') end
                if (setOpen) then
                    info.settings.Draw()
                    imgui.EndTabItem()
                end
                imgui.EndTabBar()
            end
        else
            info.theme.DrawOption()
            info.aggro.DrawOption()
            imgui.Text('No data saved yet.')
        end
    end
    imgui.End()
    -- Walkthrough and key item windows (opened by double-clicking in the Quests, Missions and Key Items tabs).
    do
        local gd = infoSelected and infoData[infoSelected]
        info.guides.DrawGuideWindow(gd)
        info.guides.DrawKIWindow(gd, { quests = QuestAreas, missions = MissionAreas })
    end
    info.theme.Pop(themeCount)

    -- The window's X hides it like the Hide button instead of closing it (/info does the same).
    if (not infoVisible[1]) then
        infoVisible[1] = true
        if (not info.showMoved and info.lastHideButtonPos ~= nil) then info.hideButtonPos = info.lastHideButtonPos end
        info.windowHidden = true
    end
end
-- ===== end /info popup =====

-- ===== Bottom bar =====
-- A small always-on bar: job, EXP, EXP/hr, TNL and, only while the EXP boost buff is on, its
-- details. Drag it to move it, drag its lower right corner to size it.
local barFile = infoDir .. '\\bar_settings.lua'
local bar = { visible = true, x = 0, y = 600, w = 870, h = 24 }
local barApply = false -- true: force the saved position and size on the next frame

local function SaveBar()
    ashita.fs.create_dir(infoDir)
    local f = io.open(barFile, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(bar))
    f:close()
end

-- Default place is the bottom left corner of the screen.
local function DefaultBarPosition()
    pcall(function() bar.y = imgui.GetIO().DisplaySize.y - bar.h end)
    bar.x = 0
end

local function LoadBar()
    DefaultBarPosition()
    local saved = ReadInfo(barFile)
    if (type(saved) == 'table') then
        for k, v in pairs(saved) do bar[k] = v end
        -- A bar saved at the old, taller size is shrunk, keeping its bottom edge where it was.
        if (bar.h == 32) then bar.y, bar.h = bar.y + 8, 24 end
    end
end

-- /info bar : show or hide.  /info bar width <n>  /info bar pos <x> <y>  /info bar reset
function info.BarCommand(what, a, b)
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    what = what and what:lower() or nil
    if (what == nil) then
        bar.visible = not bar.visible
        say('Bottom bar ' .. (bar.visible and 'shown.' or 'hidden.'))
    elseif (what == 'width' and tonumber(a) ~= nil) then
        bar.w = math.max(tonumber(a), 300)
    elseif (what == 'pos' and tonumber(a) ~= nil and tonumber(b) ~= nil) then
        bar.x, bar.y = tonumber(a), tonumber(b)
    elseif (what == 'reset') then
        bar.visible, bar.w = true, 870
        DefaultBarPosition()
    else
        say('Usage: /info bar  |  /info bar width <n>  |  /info bar pos <x> <y>  |  /info bar reset')
        return
    end
    barApply = true
    SaveBar()
end

-- The bar uses its own bold Windows font, which stays sharp. Change BAR_FONT_SIZE to resize the
-- text (16 fits the bar's height), then reload the addon.
local BAR_FONT_FILE = 'C:\\Windows\\Fonts\\tahomabd.ttf'
local BAR_FONT_SIZE = 16
local barFont = nil

-- Called once from the load event, because fonts must not be added while a frame is being drawn.
local function LoadBarFont()
    local ok, font = pcall(function() return imgui.AddFontFromFileTTF(BAR_FONT_FILE, BAR_FONT_SIZE) end)
    if (ok) then barFont = font end
end

-- Returns true if the font was pushed and needs a PopFont.
local function PushBarFont()
    if (barFont == nil) then return false end
    -- Newer Ashita takes a size here; older versions only take the font.
    return pcall(imgui.PushFont, barFont, BAR_FONT_SIZE) or pcall(imgui.PushFont, barFont)
end

local function BarText(text, y, color)
    if (color ~= nil) then imgui.PushStyleColor(ImGuiCol_Text, color) end
    imgui.SetCursorPos({ imgui.GetCursorPosX(), y })
    -- TextUnformatted: a % sign in Text would be read as a format code.
    imgui.TextUnformatted(text)
    if (color ~= nil) then imgui.PopStyleColor(1) end
    imgui.SameLine()
end

local function TextWidth(text)
    local ok, w = pcall(function()
        local size = imgui.CalcTextSize(text)
        if (type(size) == 'number') then return size end
        return size.x or size[1]
    end)
    return (ok and type(w) == 'number') and w or (#text * 7)
end

local function DrawBarContents()
    local player = AshitaCore:GetMemoryManager():GetPlayer()
    -- Real levels, not the synced ones: GetJobLevel is the level you have on that job, while
    -- GetMainJobLevel / GetSubJobLevel drop to the sync level. The sub job is capped at half the main.
    local mainId = player:GetMainJob()
    local realMain = SafeCall(player, { 'GetJobLevel' }, mainId)
    if (realMain <= 0) then realMain = player:GetMainJobLevel() end
    local job = (JobNames[mainId] or '?') .. tostring(realMain)
    -- No sub job (not unlocked or none set) shows just the main job, e.g. "THF1".
    local sub = player:GetSubJob()
    if (sub > 0 and info.HasSubJob(player)) then
        local realSub = SafeCall(player, { 'GetJobLevel' }, sub)
        -- Sub job level is half the main (rounded down) but never below 1, like the game shows.
        if (realSub <= 0) then realSub = player:GetSubJobLevel() else realSub = math.max(1, math.min(realSub, math.floor(realMain / 2))) end
        job = job .. ' / ' .. (JobNames[sub] or '?') .. tostring(realSub)
    end

    local cur = SafeCall(player, { 'GetExpCurrent' })
    local max = SafeCall(player, { 'GetExpNeeded' })
    local frac = (max > 0) and math.min(cur / max, 1) or 0

    local y = imgui.GetCursorPosY()
    local height = imgui.GetTextLineHeight()
    local function Progress(value, width, overlay)
        imgui.SetCursorPos({ imgui.GetCursorPosX(), y })
        imgui.ProgressBar(value, { width, height }, overlay or '')
        imgui.SameLine()
    end

    BarText(string.format('%s   XP: %d/%d', job, cur, max), y)
    BarText(string.format('%d%%', math.floor(frac * 100)), y, { 1.0, 0.4, 0.4, 1.0 })
    BarText(string.format('(%s XP/hr)  TNL: %d', FormatNumber(ExpPerHour()), math.max(max - cur, 0)), y)

    -- Whatever width is left goes to the EXP bar, shared with the buff's while it is on.
    local left = math.max(imgui.GetWindowWidth() - imgui.GetCursorPosX() - 8, 50)
    if (not HasDedication()) then
        Progress(frac, left)
        return
    end

    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
    local boost = infoData[name] and infoData[name].dedication
    local label = 'Exp Buff: ' .. (boost and FormatNumber(boost.max - boost.got) or '?')
    local bars = math.max(left - TextWidth(label) - 20, 100)
    local xpWidth = math.floor(bars * 0.6)
    Progress(frac, xpWidth)
    BarText(label, y)
    -- This bar shows what is left, so it drains as you gain EXP.
    local width = math.max(imgui.GetWindowWidth() - imgui.GetCursorPosX() - 8, 40)
    -- The item's name goes inside the bar, dimmer than the rest. The long name is shortened if
    -- it does not fit.
    local title = boost and boost.name or 'item unknown'
    if (TextWidth(title) > width - 8) then title = title:gsub('^Tales of the ', '') end
    -- ImGui places a progress bar's own overlay text just past the fill, so it moves as the bar
    -- drains. Draw the bar empty of text and put the name over its middle instead.
    local barX = imgui.GetCursorPosX()
    Progress(boost and (boost.max - boost.got) / boost.max or 0, width)
    imgui.SetCursorPos({ barX + math.max((width - TextWidth(title)) / 2, 0), y })
    BarText(title, y, { 0.65, 0.65, 0.65, 1.0 })
end

local function DrawBar()
    if (not bar.visible or not IsLoggedIn()) then return end

    local cond = barApply and ImGuiCond_Always or ImGuiCond_FirstUseEver
    imgui.SetNextWindowPos({ bar.x, bar.y }, cond)
    imgui.SetNextWindowSize({ bar.w, bar.h }, cond)
    local applied = barApply
    barApply = false

    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoScrollbar,
        ImGuiWindowFlags_NoCollapse, ImGuiWindowFlags_NoFocusOnAppearing)
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 8, 4 })
    imgui.PushStyleVar(ImGuiStyleVar_WindowMinSize, { 100, 16 }) -- allow a bar shorter than the default minimum
    imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 4, 0 })      -- keeps text after a progress bar level
    if (imgui.Begin('InfoExporterBar', { true }, flags)) then
        local pushed = PushBarFont()
        local ok, err = pcall(DrawBarContents)
        if (pushed) then imgui.PopFont() end
        if (not ok) then imgui.Text('Bar error: ' .. tostring(err)) end

        -- Remember where it was dragged or sized to, once the mouse is released.
        if (not applied and not imgui.IsMouseDown(0)) then
            local x, y = imgui.GetWindowPos()
            local w, h = imgui.GetWindowWidth(), imgui.GetWindowHeight()
            if (x ~= bar.x or y ~= bar.y or w ~= bar.w or h ~= bar.h) then
                bar.x, bar.y, bar.w, bar.h = x, y, w, h
                SaveBar()
            end
        end
    end
    imgui.End()
    imgui.PopStyleVar(3)
end
-- ===== end bottom bar =====

-- ===== Gil / items window =====
-- Small window: this character's gil, gil across all saved characters, Silent Oil and Prism Powder
-- counts, the charges left on a Chariot Band, and the total charges left across all Warp Cudgels
-- and Reraise Earrings. /info gil shows or hides it.
-- Item IDs are from memory (Instant Warp = 4181, Instant Reraise = 4182); verify on first run.
-- Shihei = 1179, Shinobi-Tabi = 1194 (also from memory).
local TallyItems = { silentoil = 4165, prismpowder = 4164, instantwarp = 4181, instantreraise = 4182,
                     shihei = 1179, shinobitabi = 1194 }
-- EXP rings. A row (and its recast countdown) is shown only for the rings this character owns.
-- Charges per the HorizonXI wiki: Chariot 3, Emperor 5, Empress 10. Matched by id or by name.
local RINGS = {
    { key = 'chariot', id = 15761, name = 'chariot band', label = 'Chariot Band', max = 3 },
    { key = 'emperor', id = 15763, name = 'emperor band', label = 'Emperor Band', max = 5 },
    { key = 'empress', id = 15762, name = 'empress band', label = 'Empress Band', max = 10 },
}
-- Job food rows (Tuna Sushi, Wizard Cookie, ...) are set up in info.tallycfg (Item options).
-- Charged items that are added up across every copy you own. `max` is the charges one fresh item
-- holds, so 2 cudgels with 30 charges each show 60/60. Items are matched by their in-game name,
-- so no item ID is needed. Warp Cudgel holds 30 charges and Reraise Earring holds 10.
local CHARGE_ITEMS = {
    warpcudgel     = { name = 'warp cudgel',     max = 30, label = 'Warp Cudgel' },
    reraiseearring = { name = 'reraise earring', max = 10, label = 'Reraise Earring' },
    reraisehairpin = { name = 'reraise hairpin', max = 10, label = 'Reraise Hairpin' },
}
local itemNameCache = {} -- item id -> lowercase English name (false if it has none)
local function ItemNameLower(id)
    local c = itemNameCache[id]
    if (c ~= nil) then return c end
    local ok, name = pcall(function()
        local res = AshitaCore:GetResourceManager():GetItemById(id)
        if (res == nil) then return nil end
        local n = res.Name
        if (type(n) == 'string') then return n end
        if (type(n) == 'table' or type(n) == 'userdata') then return n[1] end
        return nil
    end)
    if (ok and type(name) == 'string' and name ~= '') then
        itemNameCache[id] = name:lower()
    else
        itemNameCache[id] = false
    end
    return itemNameCache[id]
end
-- ASSUMPTION: a charged item stores its remaining charges in byte 1 (0-based) of the item's extra
-- data. If the window shows the wrong number, run /info chariot and send me the bytes it prints.
local CHARGE_BYTE = 1
local tallyVisible = { true }
local tally = { gil = nil, silentoil = 0, prismpowder = 0, instantwarp = 0, instantreraise = 0, shihei = 0, shinobitabi = 0, charges = nil, rawExtra = nil, charged = {}, scanned = 0 }

-- Returns byte `i` (0-based) of an item's extra data, whether the client hands it over as a string or a table.
local function ExtraByte(it, i)
    local ok, v = pcall(function()
        local ex = it.Extra
        if (type(ex) == 'string') then return ex:byte(i + 1) end
        if (type(ex) == 'table') then return ex[i + 1] or ex[i] end
        return nil
    end)
    return ok and v or nil
end

local function ExtraHex(it)
    local parts = {}
    for i = 0, 23 do
        local b = ExtraByte(it, i)
        if (b == nil) then break end
        parts[#parts + 1] = string.format('%02X', b)
    end
    return table.concat(parts, ' ')
end

-- Charged items keep their next-use time in bytes 4-7 of the extra data (seconds since the
-- Vana'diel epoch, which is 1009810800 in Unix time). Returns the Unix time the item can be used
-- again, or nil if it can't be read.
-- ASSUMPTION: the layout was worked out from your /info charges dump; if a countdown looks wrong, send me the bytes.
local VANA_EPOCH = 1009810800
local function ReadyAt(it)
    local b0, b1, b2, b3 = ExtraByte(it, 4), ExtraByte(it, 5), ExtraByte(it, 6), ExtraByte(it, 7)
    if (b0 == nil or b1 == nil or b2 == nil or b3 == nil) then return nil end
    local v = b0 + b1 * 256 + b2 * 65536 + b3 * 16777216
    if (v == 0) then return nil end
    local t = v + VANA_EPOCH
    if (t > os.time() + 10 * 86400) then return nil end -- not a plausible time
    return t
end

-- Rescans the bags at most once a second (a full scan is ~1000 calls, too many to do every frame).
local function RefreshTally()
    if (os.clock() - tally.scanned < 1) then return end
    tally.scanned = os.clock()

    local ok, gil = pcall(GetGil)
    tally.gil = (ok and type(gil) == 'number') and gil or tally.gil

    local counts = { silentoil = 0, prismpowder = 0, instantwarp = 0, instantreraise = 0, shihei = 0, shinobitabi = 0 }
    local rings = {}
    for _, r in ipairs(RINGS) do rings[r.key] = { count = 0, charges = nil, raw = nil, coolAt = nil, readyCount = 0 } end
    -- Items counted by name (job food and items added in Item options).
    local nameList = info.tallycfg.Names()
    local nameSet = {}
    for _, n in ipairs(nameList) do nameSet[n] = true end
    local foodCount = {}
    local charged = {}
    for key in pairs(CHARGE_ITEMS) do charged[key] = { count = 0, left = 0, bad = false, raw = nil, coolAt = nil, readyCount = 0 } end
    pcall(function()
        local inv = AshitaCore:GetMemoryManager():GetInventory()
        for container = 0, 12 do
            if (container ~= 3) then -- skip the temporary container
                local max = inv:GetContainerCountMax(container)
                for slot = 0, max do
                    local it = inv:GetContainerItem(container, slot)
                    if (it ~= nil) then
                        for key, id in pairs(TallyItems) do
                            if (it.Id == id) then counts[key] = counts[key] + (it.Count or 0) end
                        end
                        local lname = ItemNameLower(it.Id)
                        if (lname and nameSet[lname]) then foodCount[lname] = (foodCount[lname] or 0) + (it.Count or 0) end
                        for _, r in ipairs(RINGS) do
                            if (it.Id == r.id or lname == r.name) then
                                local rr = rings[r.key]
                                rr.count = rr.count + 1
                                local b = ExtraByte(it, CHARGE_BYTE)
                                -- With several of the same band, show the one with the most charges.
                                if (b ~= nil and (rr.charges == nil or b > rr.charges)) then rr.charges = b end
                                rr.raw = rr.raw or ExtraHex(it)
                                -- A band that is cooling down sets the countdown (the longest one if several);
                                -- bands that can be used right now are counted as ready.
                                local ra = ReadyAt(it)
                                if (b == nil or b > 0) then
                                    if (ra ~= nil and ra > os.time()) then
                                        if (rr.coolAt == nil or ra > rr.coolAt) then rr.coolAt = ra end
                                    else
                                        rr.readyCount = rr.readyCount + 1
                                    end
                                end
                            end
                        end
                        for key, ci in pairs(CHARGE_ITEMS) do
                            if (lname == ci.name) then
                                local c = charged[key]
                                c.count = c.count + 1
                                local b = ExtraByte(it, CHARGE_BYTE)
                                if (b ~= nil and b <= ci.max) then
                                    c.left = c.left + b
                                else
                                    c.bad = true -- unreadable or out of range: the charge byte guess is off
                                end
                                c.raw = c.raw or ExtraHex(it)
                                local ra = ReadyAt(it)
                                if (b == nil or b > 0) then
                                    if (ra ~= nil and ra > os.time()) then
                                        if (c.coolAt == nil or ra > c.coolAt) then c.coolAt = ra end
                                    else
                                        c.readyCount = c.readyCount + 1
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end)
    tally.silentoil, tally.prismpowder = counts.silentoil, counts.prismpowder
    tally.instantwarp, tally.instantreraise = counts.instantwarp, counts.instantreraise
    tally.shihei, tally.shinobitabi = counts.shihei, counts.shinobitabi
    tally.rings = rings
    tally.foodCount = foodCount
    tally.charged = charged
end

-- /info chariot or /info charges : prints the raw extra data of the charged items, to check CHARGE_BYTE.
function info.PrintChariotExtra()
    RefreshTally()
    local function say(msg) print(chat.header('InfoExporter'):append(chat.message(msg))) end
    for _, r in ipairs(RINGS) do
        local rr = tally.rings and tally.rings[r.key]
        say((rr and rr.raw) and (r.label .. ' extra data: ' .. rr.raw) or ('No ' .. r.label .. ' found in your bags.'))
    end
    for key, ci in pairs(CHARGE_ITEMS) do
        local c = tally.charged[key]
        if (c == nil or c.count == 0) then
            say('No ' .. ci.label .. ' found in your bags.')
        else
            say(ci.label .. ' x' .. c.count .. ' (first one) extra data: ' .. (c.raw or '?'))
        end
    end
end

-- ===== Item options =====
-- Which item rows the gil panel shows, for which jobs, the counts where their text changes color,
-- the colors, and the text size. Saved to tally_items.lua. Shown on the Settings tab ("Gil panel items"),
-- which /info item options opens. Gil and Total gil always show.
info.tallycfg = (function()
    local RED, ORANGE, GREEN = { 1.0, 0.3, 0.3, 1 }, { 1.0, 0.65, 0.1, 1 }, { 0.4, 1.0, 0.4, 1 }
    -- scheme: default color steps. red below t1, orange below t2, green from t2 up.
    local SCHEMES = { stock = { 3, 8 }, tool = { 6, 21 }, scroll = { 1, 1 }, ring = { 1, 2 } }
    -- kind: id = counted by item id (TallyItems), charged = CHARGE_ITEMS, ring = RINGS, name = by item name.
    -- food = true keeps the row at the bottom of the panel. subJobs: sub jobs that make the item
    -- usable (Shihei / Shinobi-Tabi for Utsusemi / Tonko as /NIN); most items only matter for the main job.
    local BUILTIN = {
        { key = 'silentoil',      label = 'Silent Oil',      kind = 'id',      scheme = 'stock' },
        { key = 'prismpowder',    label = 'Prism Powder',    kind = 'id',      scheme = 'stock' },
        { key = 'shihei',         label = 'Shihei',          kind = 'id',      scheme = 'tool', subJobs = { 13 } },
        { key = 'shinobitabi',    label = 'Shinobi-Tabi',    kind = 'id',      scheme = 'tool', subJobs = { 13 } },
        { key = 'instantwarp',    label = 'Instant Warp',    kind = 'id',      scheme = 'scroll', suffix = '/1' },
        { key = 'instantreraise', label = 'Instant Reraise', kind = 'id',      scheme = 'scroll', suffix = '/1' },
        { key = 'warpcudgel',     label = 'Warp Cudgel',     kind = 'charged', scheme = 'stock' },
        { key = 'reraiseearring', label = 'Reraise Earring', kind = 'charged', scheme = 'stock' },
        { key = 'reraisehairpin', label = 'Reraise Hairpin', kind = 'charged', scheme = 'stock' },
        { key = 'chariot',        label = 'Chariot Band',    kind = 'ring',    scheme = 'ring', hideNone = true },
        { key = 'emperor',        label = 'Emperor Band',    kind = 'ring',    scheme = 'ring', hideNone = true },
        { key = 'empress',        label = 'Empress Band',    kind = 'ring',    scheme = 'ring', hideNone = true },
        { key = 'tunasushi',      label = 'Tuna Sushi',      kind = 'name', name = 'tuna sushi',     scheme = 'stock', jobs = { 9 },     food = true },
        { key = 'ikragunkan',     label = 'Ikra Gunkan',     kind = 'name', name = 'ikra gunkan',    scheme = 'stock', jobs = { 7 },     food = true },
        { key = 'wizardcookie',   label = 'Wizard Cookie',   kind = 'name', name = 'wizard cookie',  scheme = 'tool',  jobs = { 3, 15 }, food = true },
        { key = 'meatjerky',      label = 'Meat Jerky',      kind = 'name', name = 'meat jerky',     scheme = 'stock', jobs = { 13 },    food = true },
        { key = 'selbinamilk',    label = 'Selbina Milk',    kind = 'name', name = 'selbina milk',   scheme = 'stock', jobs = { 13 },    food = true },
        { key = 'garliccracker',  label = 'Garlic Cracker',  kind = 'name', name = 'garlic cracker', scheme = 'tool',  jobs = { 13 },    food = true },
    }
    local file = infoDir .. '\\tally_items.lua'
    local S = nil -- saved settings: { includeSub, size, items = { [key] = {...} }, custom = { { key, label, name } } }
    local W = { open = false, newName = { '' }, newMsg = nil }

    local function Copy(c) return { c[1], c[2], c[3], c[4] } end
    local function Default(def)
        local t = SCHEMES[def.scheme] or SCHEMES.stock
        local jobs, subJobs = {}, {}
        for _, j in ipairs(def.jobs or {}) do jobs[j] = true end
        for _, j in ipairs(def.subJobs or {}) do subJobs[j] = true end
        return { on = true, jobs = jobs, subJobs = subJobs, t1 = t[1], t2 = t[2], c1 = Copy(RED), c2 = Copy(ORANGE), c3 = Copy(GREEN),
            size = 0, hideNone = def.hideNone == true }
    end

    local function Save()
        if (S == nil) then return end
        ashita.fs.create_dir(infoDir)
        local f = io.open(file, 'w')
        if (not f) then return end
        f:write('return ' .. Serialize(S))
        f:close()
    end

    local function Load()
        if (S ~= nil) then return S end
        local saved = ReadInfo(file)
        S = (type(saved) == 'table') and saved or {}
        S.items = S.items or {}
        S.custom = S.custom or {}
        S.size = tonumber(S.size) or 1.0
        return S
    end

    -- Every row definition: built-ins, then custom items (counted by name).
    local function Defs()
        Load()
        local out = {}
        for _, d in ipairs(BUILTIN) do out[#out + 1] = d end
        for _, c in ipairs(S.custom) do
            out[#out + 1] = { key = c.key, label = c.label, kind = 'name', name = c.name, scheme = 'stock', custom = true }
        end
        return out
    end

    -- The settings of one row (defaults filled in, saved values on top).
    local function Get(def)
        Load()
        local c = S.items[def.key]
        if (c == nil) then
            c = Default(def)
            S.items[def.key] = c
        end
        local d = Default(def)
        for k, v in pairs(d) do if (c[k] == nil) then c[k] = v end end
        return c
    end

    -- Does this row show for the current jobs? No main job ticked = every job. With the sub job
    -- option on, it also shows when your sub job is one ticked under "sub jobs that can use it".
    local function ForJobs(c, mainId, subId)
        if (next(c.jobs or {}) == nil) then return true end
        if (c.jobs[mainId]) then return true end
        if (S.includeSub and subId ~= nil and subId > 0 and (c.subJobs or {})[subId]) then return true end
        return false
    end

    local function Color(c, n)
        if (n < (tonumber(c.t1) or 0)) then return c.c1 end
        if (n < (tonumber(c.t2) or 0)) then return c.c2 end
        return c.c3
    end

    local function Scale(c)
        local s = tonumber(c and c.size) or 0
        if (s <= 0) then s = S.size or 1 end
        return s
    end

    -- Item names (lowercase) counted by name, for RefreshTally.
    local function Names()
        local out = {}
        for _, d in ipairs(Defs()) do if (d.kind == 'name') then out[#out + 1] = d.name end end
        return out
    end

    local function Open() W.open = true end

    local function Grid(set, tag)
        local ids = SortedKeys(JobNames)
        table.sort(ids, function(x, y) return JobNames[x] < JobNames[y] end)
        for i, id in ipairs(ids) do
            if ((i - 1) % 8 ~= 0) then imgui.SameLine(((i - 1) % 8) * 62 + 8) end
            local v = { set[id] == true }
            if (imgui.Checkbox(JobNames[id] .. '##' .. tag .. id, v)) then
                set[id] = v[1] or nil
                Save()
            end
        end
    end
    local function JobGrid(c, key)
        imgui.Text('Main jobs')
        imgui.SameLine()
        local all = { next(c.jobs) == nil and not c.pickJobs }
        if (imgui.Checkbox('All jobs##ja' .. key, all)) then
            if (all[1]) then c.jobs, c.pickJobs = {}, nil else c.pickJobs = true end
            Save()
        end
        if (imgui.IsItemHovered()) then imgui.SetTooltip('Untick to pick jobs. With none picked the row shows on every job.') end
        if (not all[1]) then Grid(c.jobs, 'j' .. key) end
        if (next(c.jobs) ~= nil) then
            c.subJobs = c.subJobs or {}
            imgui.Text('Sub jobs that can use it')
            if (imgui.IsItemHovered()) then imgui.SetTooltip('Used when "Also show rows for my sub job" is on, e.g. Shihei for /NIN (Utsusemi).') end
            Grid(c.subJobs, 's' .. key)
        end
    end

    local function DrawItem(def)
        local c = Get(def)
        local title = def.label .. (c.on and '' or '  (off)') .. '##hdr' .. def.key
        if (not imgui.CollapsingHeader(title)) then return end
        imgui.Indent(10)
        local v = { c.on == true }
        if (imgui.Checkbox('Show this row##on' .. def.key, v)) then c.on = v[1]; Save() end
        imgui.SameLine()
        v = { c.hideNone == true }
        if (imgui.Checkbox('Hide when I have none##hn' .. def.key, v)) then c.hideNone = v[1]; Save() end
        JobGrid(c, def.key)

        imgui.PushItemWidth(90)
        local t1, t2 = { tonumber(c.t1) or 0 }, { tonumber(c.t2) or 0 }
        if (imgui.InputInt('Low color below##t1' .. def.key, t1)) then c.t1 = math.max(0, t1[1]); Save() end
        imgui.SameLine()
        if (imgui.InputInt('Middle color below##t2' .. def.key, t2)) then c.t2 = math.max(0, t2[1]); Save() end
        imgui.PopItemWidth()
        imgui.TextDisabled('Count below the first number = low color, below the second = middle, else high.')
        local flags = ImGuiColorEditFlags_NoInputs or 32
        if (imgui.ColorEdit4('Low##c1' .. def.key, c.c1, flags)) then Save() end
        imgui.SameLine()
        if (imgui.ColorEdit4('Middle##c2' .. def.key, c.c2, flags)) then Save() end
        imgui.SameLine()
        if (imgui.ColorEdit4('High##c3' .. def.key, c.c3, flags)) then Save() end
        imgui.PushItemWidth(160)
        local sz = { tonumber(c.size) or 0 }
        if (imgui.SliderFloat('Text size (0 = panel size)##sz' .. def.key, sz, 0, 2.5, '%.2f')) then c.size = sz[1]; Save() end
        imgui.PopItemWidth()
        if (def.custom) then
            if (imgui.Button('Remove this item##rm' .. def.key)) then
                for i, cu in ipairs(S.custom) do
                    if (cu.key == def.key) then table.remove(S.custom, i) break end
                end
                S.items[def.key] = nil
                Save()
            end
        end
        if (imgui.Button('Reset this row##rs' .. def.key)) then S.items[def.key] = Default(def); Save() end
        imgui.Unindent(10)
        imgui.Spacing()
    end

    -- The Item options controls, drawn inside the Settings tab (Gil panel items).
    local function DrawBody()
        Load()
            local ok, err = pcall(function()
                local v = { S.includeSub == true }
                if (imgui.Checkbox('Also show rows my sub job can use', v)) then S.includeSub = v[1]; Save() end
                if (imgui.IsItemHovered()) then imgui.SetTooltip('Most items only matter for your main job. Each row lists the sub jobs that make it usable (Shihei and Shinobi-Tabi: NIN).') end
                imgui.PushItemWidth(160)
                local sz = { S.size or 1 }
                if (imgui.SliderFloat('Panel text size', sz, 0.6, 2.5, '%.2f')) then S.size = sz[1]; Save() end
                imgui.PopItemWidth()
                imgui.TextDisabled('Click a row to open its settings. Gil and Total gil always show.')
                imgui.Separator()
                for _, d in ipairs(Defs()) do DrawItem(d) end
                imgui.Separator()
                imgui.Text('Add an item (counted by its exact in-game name)')
                imgui.PushItemWidth(220)
                imgui.InputText('##newitem', W.newName, 64)
                imgui.PopItemWidth()
                imgui.SameLine()
                if (imgui.Button('Add item')) then
                    local n = (W.newName[1] or ''):gsub('^%s+', ''):gsub('%s+$', '')
                    if (n == '') then
                        W.newMsg = 'Type an item name first.'
                    else
                        local key = 'custom_' .. n:lower():gsub('[^%w]', '')
                        local exists = false
                        for _, d in ipairs(Defs()) do if (d.key == key or (d.name and d.name == n:lower())) then exists = true end end
                        if (exists) then
                            W.newMsg = n .. ' is already in the list.'
                        else
                            S.custom[#S.custom + 1] = { key = key, label = n, name = n:lower() }
                            W.newName[1] = ''
                            W.newMsg = 'Added ' .. n .. '.'
                            Save()
                        end
                    end
                end
                if (W.newMsg) then imgui.TextDisabled(W.newMsg) end
                imgui.Spacing()
                if (imgui.Button('Reset everything to defaults')) then
                    S.items, S.custom, S.size, S.includeSub = {}, {}, 1.0, nil
                    Save()
                end
            end)
            if (not ok) then imgui.TextWrapped('Error: ' .. tostring(err)) end
    end

    -- /info item options and the old button: open the Character Info window on Settings > Gil panel items.
    local function Toggle()
        info.windowHidden = false
        info.selectSettings = 'items'
    end

    return { Defs = Defs, Get = Get, ForJobs = ForJobs, Color = Color, Scale = Scale, Names = Names,
        Open = Toggle, DrawBody = DrawBody, Settings = Load, Toggle = Toggle }
end)()
-- ===== end Item options =====

-- Drawn on ImGui's background draw list, which renders behind every ImGui window, so other
-- addons' windows and icons (e.g. XIUI buff icons) always appear on top of it. It is not
-- draggable: move it with /info gil pos <x> <y>.
local tallyPos = { x = 20, y = 200 }
local tallyFile = infoDir .. '\\tally_settings.lua'
local tallyDrag = nil       -- { dx, dy } while being dragged: mouse offset from the panel's corner
local tallyPrevDown = false -- was the left mouse button down last frame (to catch the click itself)

local function SaveTallyPos()
    ashita.fs.create_dir(infoDir)
    local f = io.open(tallyFile, 'w')
    if (not f) then return end
    f:write('return ' .. Serialize(tallyPos))
    f:close()
end

local function LoadTallyPos()
    local saved = ReadInfo(tallyFile)
    if (type(saved) == 'table' and tonumber(saved.x) and tonumber(saved.y)) then
        tallyPos.x, tallyPos.y = saved.x, saved.y
    end
    if (type(saved) == 'table') then
        tallyPos.collapsed = (saved.collapsed == true)
        -- cx / cy: where the collapsed panel (Gil, Total gil, Show) sits. Unset: same spot as the full panel.
        if (tonumber(saved.cx) and tonumber(saved.cy)) then tallyPos.cx, tallyPos.cy = saved.cx, saved.cy end
    end
end

local function MousePos()
    local ok, a, b = pcall(imgui.GetMousePos)
    if (not ok) then return nil end
    if (type(a) == 'table') then return a.x or a[1], a.y or a[2] end
    return a, b
end

local function ShiftHeld()
    local ok, v = pcall(function() return imgui.GetIO().KeyShift end)
    return ok and v == true
end

local function DrawTallyWindow()
    info.tallyBtnRect, info.tallyGhostRect = nil, nil
    if (not tallyVisible[1] or not IsLoggedIn()) then return end
    RefreshTally()

    local name = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)

    -- Every saved character's gil, with this character's live value in place of its saved one.
    local totalGil = 0
    for n, c in pairs(infoData) do
        if (n ~= name) then totalGil = totalGil + (c.gil or 0) end
    end
    totalGil = totalGil + (tally.gil or ((infoData[name] and infoData[name].gil) or 0))

    local WHITE, GREEN = { 1, 1, 1, 1 }, { 0.4, 1.0, 0.4, 1 }
    local RED, ORANGE = { 1.0, 0.3, 0.3, 1 }, { 1.0, 0.65, 0.1, 1 }

    -- Gil: green at 20,000 or more, red below it (each row on its own).
    local function GilColor(v) return (v ~= nil and v < 20000) and RED or GREEN end
    -- Silent Oil / Prism Powder: green above 7, orange from 7 down to 3, red at 2, 1 or 0.
    local function StockColor(n) return (n >= 8) and GREEN or ((n >= 3) and ORANGE or RED) end
    -- Shihei / Shinobi-Tabi: green above 20, orange from 20 down to 6, red at 5 or fewer.
    local function ToolColor(n) return (n >= 21) and GREEN or ((n >= 6) and ORANGE or RED) end
    -- Instant Warp / Reraise: green when you have one, red when you don't.
    local function ScrollColor(n) return (n >= 1) and GREEN or RED end

    local panelScale = info.tallycfg.Settings().size or 1
    local lines = {
        { 'Gil: ' .. (tally.gil and FormatNumber(tally.gil) or '?'), GilColor(tally.gil), nil, 0, nil, panelScale },
        { 'Total gil: ' .. FormatNumber(totalGil), GilColor(totalGil), nil, 0, nil, panelScale },
    }

    -- Recast countdowns: a row under the item, only while it is still counting down. With several
    -- copies the row shows the one that comes back first, and disappears once any copy is usable.
    local function FormatWait(sec)
        return string.format('%d:%02d:%02d', math.floor(sec / 3600), math.floor(sec / 60) % 60, sec % 60)
    end
    local function AddRecast(label, coolAt, readyCount, scale)
        if (coolAt == nil) then return end
        local left = coolAt - os.time()
        if (left > 0) then
            local extra = ((readyCount or 0) > 0) and ('  (' .. readyCount .. ' ready)') or ''
            lines[#lines + 1] = { label .. ' recast: ' .. FormatWait(left) .. extra, ORANGE, label, 1, nil, scale }
        end
    end

    -- Item rows, as set in Item options (/info item options): which rows, for which jobs
    -- (main job, plus the sub job if that option is on), color steps, colors and text size.
    local mainId, subId = 0, 0
    pcall(function()
        local pl = AshitaCore:GetMemoryManager():GetPlayer()
        mainId = pl:GetMainJob() or 0
        if (info.HasSubJob(pl)) then subId = pl:GetSubJob() or 0 end
    end)
    local cfg = info.tallycfg
    local ringByKey = {}
    for _, r in ipairs(RINGS) do ringByKey[r.key] = r end
    for _, def in ipairs(cfg.Defs()) do
        local c = cfg.Get(def)
        if (c.on and cfg.ForJobs(c, mainId, subId)) then
            local scale = cfg.Scale(c)
            local text, n, col, have = nil, 0, nil, true
            if (def.kind == 'id') then
                n = tally[def.key] or 0
                have = n > 0
                text = def.label .. ': ' .. n .. (def.suffix or '')
            elseif (def.kind == 'charged') then
                local ci, ch = CHARGE_ITEMS[def.key], tally.charged[def.key]
                if (ch == nil or ch.count == 0) then
                    have, text = false, def.label .. ': 0/0'
                elseif (ch.bad) then
                    text, col = def.label .. ': ? (try /info charges)', WHITE
                else
                    n = ch.left
                    text = def.label .. ': ' .. ch.left .. '/' .. (ch.count * ci.max)
                end
            elseif (def.kind == 'ring') then
                local r, rr = ringByKey[def.key], (tally.rings or {})[def.key]
                if (rr == nil or rr.count == 0) then
                    have, text = false, def.label .. ': none'
                elseif (rr.charges == nil or rr.charges > r.max) then
                    text, col = def.label .. ': ? (try /info chariot)', WHITE
                else
                    n = rr.charges
                    text = def.label .. ': ' .. rr.charges .. ' / ' .. r.max
                end
            else
                n = (tally.foodCount or {})[def.name] or 0
                have = n > 0
                text = def.label .. ': ' .. n
            end
            if (not (c.hideNone and not have)) then
                lines[#lines + 1] = { text, col or cfg.Color(c, n), nil, 0, def.food and 4 or nil, scale }
                if (def.kind == 'ring') then
                    local rr = (tally.rings or {})[def.key]
                    if (rr ~= nil) then AddRecast(def.label, rr.coolAt, rr.readyCount, scale) end
                elseif (def.kind == 'charged') then
                    local ch = tally.charged[def.key]
                    if (ch ~= nil) then AddRecast(def.label, ch.coolAt, ch.readyCount, scale) end
                end
            end
        end
    end

    -- Gil is always first and Total gil second; every other row follows A-Z by label (the text
    -- starts with the label, so sorting the text works).
    local function Rank(l)
        if (l[5] ~= nil) then return l[5] end
        local text = l[1]
        if (text:find('^Gil:')) then return 1 end
        if (text:find('^Total gil:')) then return 2 end
        return 3
    end
    -- A recast row carries its item's label in [3] and 1 in [4], so it sorts right under that item.
    local function Base(l) return (l[3] or l[1]:match('^(.-):') or l[1]):lower() end
    table.sort(lines, function(a, b)
        local ra, rb = Rank(a), Rank(b)
        if (ra ~= rb) then return ra < rb end
        local ba, bb = Base(a), Base(b)
        if (ba ~= bb) then return ba < bb end
        return (a[4] or 0) < (b[4] or 0)
    end)

    -- Width of the collapsed panel (Gil, Total gil and its button), worked out before collapsing.
    local smallBtnW = math.max(TextWidth('Hide'), TextWidth('Show')) + 8
    -- Each row can have its own text size (l[6], 1 = normal), set in Item options.
    local baseLineH = imgui.GetTextLineHeightWithSpacing()
    local function LW(l) return TextWidth(l[1]) * (l[6] or 1) end
    local function LH(l) return baseLineH * (l[6] or 1) end
    local smallW = math.max(LW(lines[1]), LW(lines[2]), LW(lines[1]) + 10 + smallBtnW)

    -- Collapsed with the Hide button on the Gil row: only Gil and Total gil are shown.
    if (tallyPos.collapsed) then
        lines = { lines[1], lines[2] }
    end

    local dl = imgui.GetBackgroundDrawList()
    local lineH = baseLineH
    local w = 0
    local totalH = 0
    for _, l in ipairs(lines) do
        w = math.max(w, LW(l))
        totalH = totalH + LH(l)
    end

    -- The full panel and the collapsed one (Gil, Total gil, Show) each have their own saved spot:
    -- Shift + drag moves whichever one is showing, and Hide / Show jumps to the other one's spot.
    local px, py = tallyPos.x, tallyPos.y
    if (tallyPos.collapsed and tallyPos.cx ~= nil) then px, py = tallyPos.cx, tallyPos.cy end

    -- Hide/Show button on the right of the Gil row; the panel gets wider to make room for it.
    local btnLabel = tallyPos.collapsed and 'Show' or 'Hide'
    local btnW = math.max(TextWidth('Hide'), TextWidth('Show')) + 8
    local btnGap = 10
    w = math.max(w, LW(lines[1]) + btnGap + btnW)
    local btnX1, btnY1 = px + w - btnW, py - 1
    local btnX2, btnY2 = btnX1 + btnW, btnY1 + LH(lines[1]) - 2

    local SEP_GAP = tallyPos.collapsed and 0 or 8 -- extra space under the two gil rows, where the faint separator line sits
    local h = totalH + 6 + SEP_GAP

    -- While the full panel is showing, the collapsed panel's button stays where it was and reads
    -- Hide, so the panel can be collapsed from there too. Only when the collapsed panel has its
    -- own spot (otherwise it would sit on top of the full panel).
    local ghost = nil
    if (not tallyPos.collapsed and tallyPos.cx ~= nil and (tallyPos.cx ~= tallyPos.x or tallyPos.cy ~= tallyPos.y)) then
        local gx1, gy1 = tallyPos.cx + smallW - btnW, tallyPos.cy - 1
        ghost = { gx1, gy1, gx1 + btnW, gy1 + lineH - 2 }
    end

    -- Shift + left click on the panel picks it up; it follows the mouse until the button is released.
    local mx, my = MousePos()
    local down = imgui.IsMouseDown(0)
    local onBtn = (mx ~= nil and mx >= btnX1 and mx <= btnX2 and my >= btnY1 and my <= btnY2)
    local onGhost = (ghost ~= nil and mx ~= nil and mx >= ghost[1] and mx <= ghost[3] and my >= ghost[2] and my <= ghost[4])
    if (tallyDrag ~= nil) then
        if (down and mx ~= nil) then
            if (tallyPos.collapsed or tallyDrag.small) then
                tallyPos.cx, tallyPos.cy = mx - tallyDrag.dx, my - tallyDrag.dy
            else
                tallyPos.x, tallyPos.y = mx - tallyDrag.dx, my - tallyDrag.dy
            end
        else
            tallyDrag = nil
            SaveTallyPos()
        end
    elseif (down and not tallyPrevDown and onGhost and ShiftHeld()) then
        -- Shift + drag on the separate Hide button moves the collapsed panel's spot.
        tallyDrag = { dx = mx - tallyPos.cx, dy = my - tallyPos.cy, small = true }
    elseif (down and not tallyPrevDown and onGhost) then
        tallyPos.collapsed = true
        SaveTallyPos()
    elseif (down and not tallyPrevDown and mx ~= nil and ShiftHeld()
        and mx >= px - 6 and mx <= px + w + 6
        and my >= py - 4 and my <= py - 4 + h) then
        tallyDrag = { dx = mx - px, dy = my - py }
    elseif (down and not tallyPrevDown and onBtn) then
        tallyPos.collapsed = not tallyPos.collapsed
        SaveTallyPos()
    end
    tallyPrevDown = down
    local btnHover = (mx ~= nil and mx >= btnX1 and mx <= btnX2 and my >= btnY1 and my <= btnY2)
    -- Clicks on these buttons are handled by the mouse event below (so the game doesn't get them).
    info.tallyBtnRect, info.tallyGhostRect = { btnX1, btnY1, btnX2, btnY2 }, ghost

    local x, y = px, py
    if (tallyDrag ~= nil) then -- follow the mouse this frame too
        if (tallyPos.collapsed and tallyPos.cx ~= nil) then x, y = tallyPos.cx, tallyPos.cy else x, y = tallyPos.x, tallyPos.y end
        btnX1, btnY1 = x + w - btnW, y - 1
        btnX2, btnY2 = btnX1 + btnW, btnY1 + LH(lines[1]) - 2
    end
    -- Full panel: a faint grey background that is more solid, so the text is always easy to read.
    -- Collapsed panel (Gil, Total gil, Show): the lighter see-through black.
    local bg = tallyPos.collapsed and { 0, 0, 0, 0.5 } or { 0.22, 0.22, 0.22, 0.85 }
    dl:AddRectFilled({ x - 6, y - 4 }, { x + w + 6, y + totalH + 2 + SEP_GAP },
        imgui.GetColorU32(bg), 4)
    if (not tallyPos.collapsed) then
        local sepY = y + LH(lines[1]) + LH(lines[2]) + SEP_GAP / 2 - 2
        dl:AddLine({ x - 2, sepY }, { x + w + 2, sepY }, imgui.GetColorU32({ 1, 1, 1, 0.12 }), 1)
    end
    dl:AddRectFilled({ btnX1, btnY1 }, { btnX2, btnY2 },
        imgui.GetColorU32(btnHover and { 0.35, 0.45, 0.65, 0.9 } or { 0.25, 0.3, 0.45, 0.8 }), 3)
    dl:AddText({ btnX1 + (btnW - TextWidth(btnLabel)) / 2, btnY1 + 1 }, imgui.GetColorU32({ 1, 1, 1, 1 }), btnLabel)
    local ty = y
    for i, l in ipairs(lines) do
        local pos = { x, ty + (i > 2 and SEP_GAP or 0) }
        local col = imgui.GetColorU32(l[2])
        local sc = l[6] or 1
        -- Bigger or smaller text uses the font-and-size form of AddText; if this imgui build
        -- doesn't have it, the row is drawn at the normal size.
        if (sc == 1 or not pcall(function() dl:AddText(imgui.GetFont(), imgui.GetFontSize() * sc, pos, col, l[1]) end)) then
            dl:AddText(pos, col, l[1])
        end
        ty = ty + LH(l)
    end

    -- The separate Hide button at the collapsed panel's spot (recomputed in case it was just dragged).
    if (ghost ~= nil and not tallyPos.collapsed) then
        local gx1, gy1 = tallyPos.cx + smallW - btnW, tallyPos.cy - 1
        local gHover = (mx ~= nil and mx >= gx1 and mx <= gx1 + btnW and my >= gy1 and my <= gy1 + lineH - 2)
        dl:AddRectFilled({ gx1, gy1 }, { gx1 + btnW, gy1 + lineH - 2 },
            imgui.GetColorU32(gHover and { 0.35, 0.45, 0.65, 0.9 } or { 0.25, 0.3, 0.45, 0.8 }), 3)
        dl:AddText({ gx1 + (btnW - TextWidth('Hide')) / 2, gy1 + 1 }, imgui.GetColorU32({ 1, 1, 1, 1 }), 'Hide')
    end
end
-- ===== end gil / items window =====

-- ===== Metrics tab =====
-- Runs a copy of the Metrics addon (by Metra) inside this addon and draws it in the Metrics tab.
-- The Metrics code ships with infoexporter in addons\infoexporter\metrics\ (a copy of Metra's Metrics,
-- BSD licensed, notices kept in its files), so the separate Metrics addon is not needed. If it is
-- still installed, don't load it (/addon unload metrics) so it is not running twice.
-- Its settings are saved under config\addons\infoexporter\ and its exports in config\Metrics\.
-- Kept in the `info` table, not a new local, because the main chunk is near the 200 local limit.
info.metrics = (function()
    local M = { ok = false, err = nil, dir = nil }

    local install = AshitaCore:GetInstallPath()
    local own = (addon ~= nil and type(addon.path) == 'string') and (addon.path .. 'metrics\\') or nil
    for _, d in ipairs({ own or '', install .. 'addons\\infoexporter\\metrics\\' }) do
        if (ashita.fs.exists(d .. 'initialization.lua') and ashita.fs.exists(d .. 'handlers\\_handler.lua')) then
            M.dir = d
            break
        end
    end
    if (M.dir == nil) then
        M.err = 'Metrics files not found: the metrics folder should be inside addons\\infoexporter\\.'
        return M
    end

    -- Same setup as metrics.lua, minus its window drawing (that happens in the tab instead).
    local ok, e = pcall(function()
        package.path = M.dir .. '?.lua;' .. package.path
        _Globals = { }
        _Globals.Initialized = false
        SettingsFile = require('settings')
        Socket       = require('socket')
        Timers       = require('timers')
        Metrics      = T{ }
        FFI = require('ffi')
        pcall(FFI.cdef, [[ int32_t memcmp(const void* buff1, const void* buff2, size_t count); ]])
        LastChunkBuffer    = T{ }
        CurrentChunkBuffer = T{ }
        for _, m in ipairs({
            'version', 'resources._resource', 'database._database', 'file', 'throttling', 'performance',
            'ashita._ashita', 'handlers._handler', 'windows.!manager', 'columns.!column',
            'modules.config._config', 'modules.exp._exp', 'modules.loot._loot', 'modules.parse._parse',
            'modules.focus._focus', 'modules.battle log._battle_log', 'modules.report._report',
            'modules.overview._overview', 'modules.hub.!hub', 'modules.debug.!debug', 'commands',
            'horizon', 'initialization',
        }) do
            require(m)
        end
    end)
    if (not ok) then
        M.err = 'Metrics failed to load: ' .. tostring(e)
        return M
    end
    M.ok = true

    local function Ready()
        return M.ok and _Globals.Initialized and Ashita.Player.IsLoggedIn()
    end

    -- Per-frame work from Metrics' d3d_present handler (runs even while the tab is not shown).
    function M.Tick()
        if (not Ready()) then return end
        local tickOk, tickErr = pcall(function()
            Throttle.Throttle()
            XP.Initialize()
            Ashita.Party.CheckRefreshTime()
            Ashita.Party.Refresh()
            WindowManager.CheckMouse()
            Timers.Cycle(Timers.Types.AUTOPAUSE)
            Timers.Cycle(Timers.Types.DPS)
        end)
        if (not tickOk) then M.lastError = tostring(tickErr) end

        -- Metrics' pop-up windows stay their own windows: the settings window (opened by the
        -- settings buttons, e.g. the one in the Parse tab), the overview and the debug window.
        -- Each only draws while Metrics has it open.
        if (M.popupError == nil and not WindowManager.ShouldHideFromMenu() and not WindowManager.IsMasked()) then
            local popOk, popErr = pcall(function()
                Overview.Window.Populate(Overview.Content)
                Config.Window.Populate(Config.Content)
                Debug.Window.Populate(Debug.Content)
            end)
            if (not popOk) then M.popupError = tostring(popErr) end
        end
    end

    -- Metrics' packet_in handler.
    function M.OnPacket(packet)
        if (not M.ok or not _Globals.Initialized or not packet or not packet.data) then return end
        if (not packet.injected and Ashita.Packets.IsDuplicate(packet)) then return end
        local handlers = {
            [ H.Packet.ZONE_START      ] = function() Ashita.Player.Zoning(true) end,
            [ H.Packet.ZONE_END        ] = function() H.ZoningEnd() end,
            [ H.Packet.EXAMPLAR_UPDATE ] = function() XP.OnExemplarUpdate(packet.data) end,
            [ H.Packet.CAPACITY_UPDATE ] = function() XP.OnCapacityUpdate(packet.data) end,
            [ H.Packet.ALLIANCE_UPDATE ] = function() Ashita.Party.NeedRefresh = true end,
            [ H.Packet.PARTY_UPDATE    ] = function() Ashita.Party.NeedRefresh = true end,
            [ H.Packet.XP_UPDATE       ] = function() XP.OnXpGained(packet.data) end,
            [ H.Packet.PLAYER_UPDATE   ] = function() H.PlayerUpdate() end,
            [ H.Packet.ACTION          ] = function() H.StartActionPacket(packet) end,
            [ H.Packet.ACTION_MESSAGE  ] = function() H.ActionMessage(packet) end,
            [ H.Packet.ITEM_DROPPED    ] = function() Loot.Dropped(packet.data) end,
            [ H.Packet.ITEM_OBTAINED   ] = function() Loot.Obtained(packet.data) end,
        }
        if (handlers[packet.id]) then pcall(handlers[packet.id]) end
    end

    -- Draws Metrics' single-window view (Parse, Focus, Battle Log, XP, Loot, Report, Settings tabs).
    function M.Draw()
        if (not M.ok) then
            imgui.TextWrapped(M.err or 'Metrics is not available.')
            return
        end
        if (not _Globals.Initialized) then imgui.TextDisabled('Metrics is starting...'); return end
        if (Ashita.Player.IsZoning()) then imgui.TextDisabled('Zoning...'); return end
        if (M.popupError) then
            imgui.TextWrapped('Metrics settings window error (stopped until reload): ' .. M.popupError)
        end
        if (M.drawError) then
            imgui.TextWrapped('Metrics hit an error and was stopped until the addon is reloaded: ' .. M.drawError)
            return
        end

        -- Same style Metrics uses for its own windows.
        imgui.PushStyleVar(ImGuiStyleVar_CellPadding,      { 10, 1 })
        imgui.PushStyleVar(ImGuiStyleVar_ItemSpacing,      { 0,  5 })
        imgui.PushStyleVar(ImGuiStyleVar_ItemInnerSpacing, { 5,  0 })
        pcall(WindowManager.SetThemeElements)
        local drawOk, drawErr = pcall(function()
            if (Parse.Config.IsNanoMode() or Parse.Config.IsMiniMode()) then
                Parse.Content()
            else
                Hub.SingleWindow()
            end
        end)
        if (not drawOk) then M.drawError = tostring(drawErr) end
        pcall(WindowManager.PopThemeElements)
        imgui.PopStyleVar(3)
        Throttle.Block()
    end

    return M
end)()
-- ===== end Metrics tab =====

-- ===== addon events =====
ashita.events.register('load', 'infoexporter_load_cb', function()
    pcall(info.LoadWindowSettings)
    LoadInfo()
    LoadBar()
    LoadConquest()
    LoadTallyPos()
    LoadLogNames()
    Items.OnLoad()
    LoadBarFont()
    barApply = true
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

    -- /ecobastok, /ecosandoria and /ecowindurst all use the 'eco' timer. Plain /eco is not a command.
    local nation = EcoCommands[cmd]
    if (nation ~= nil) then
        cmd = 'eco'
    elseif (cmd == 'eco') then
        -- The one exception is "/eco reset", which makes the top Eco Warrior line available again.
        if (arg == 'reset') then
            e.blocked = true
            info.MakeEcoAvailable()
        end
        return
    end

    if (cmd ~= 'info' and cmd ~= 'find' and cmd ~= 'crystal' and cmd ~= 'outpost' and ResetEvents[cmd] == nil) then return end
    e.blocked = true

    if (cmd == 'find') then
        -- /find [text] : opens the window on the Items tab (never closes it). Any text after
        -- /find is put in the Items search box.
        pcall(info.CollectInfo)
        pcall(LoadInfo)
        local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
        if (nm ~= nil and nm ~= '') then infoSelected = nm end
        if (#args > 1) then Items.SetSearch(table.concat({ unpackFn(args, 2) }, ' ')) end
        infoVisible[1] = true
        info.windowHidden = false
        info.selectItemsTab = true
        infoFocus = true
        lastAutoRefresh = os.clock()
    elseif (cmd == 'outpost') then
        info.ToggleOutpost({ unpackFn(args, 2) })
    elseif (cmd == 'crystal') then
        info.ToggleCrystal({ unpackFn(args, 2) })
    elseif (ResetEvents[cmd] ~= nil) then
        if (arg == 'reset') then
            info.ClearReset(cmd, nation)
        else
            info.RecordReset(cmd, arg == 'now', nation)
        end
    elseif (arg == 'bar') then
        info.BarCommand(args[3], args[4], args[5])
    elseif (arg == 'exp') then
        info.SetExpBoost(args[3], args[4])
    elseif ((arg == 'item' or arg == 'items') and ((args[3] or ''):lower():find('^option') ~= nil)) then
        info.tallycfg.Toggle() -- /info item options
    elseif (arg == 'gil') then
        if (args[3] == 'options' or args[3] == 'config') then
            info.tallycfg.Toggle()
        elseif (args[3] == 'pos' and tonumber(args[4]) and tonumber(args[5])) then
            -- Moves whichever panel is showing: the full one, or the collapsed one.
            if (tallyPos.collapsed) then
                tallyPos.cx, tallyPos.cy = tonumber(args[4]), tonumber(args[5])
            else
                tallyPos.x, tallyPos.y = tonumber(args[4]), tonumber(args[5])
            end
            SaveTallyPos()
        else
            tallyVisible[1] = not tallyVisible[1]
        end
    elseif (arg == 'ki') then
        if (args[3] and args[3]:lower() == 'dump') then
            info.KeyItemDump()
        else
            info.KeyItemDiag()
        end
    elseif (arg == 'chariot' or arg == 'charges') then
        info.PrintChariotExtra()
    elseif (arg == 'log') then
        info.LogDiag()
    elseif (arg == 'clamming' or arg == 'clam') then
        local v = tonumber(args[3])
        local msg
        if (v ~= nil and v >= 0) then
            info.SaveClamming(v)
            msg = string.format('Clamming skill set to %.1f.', v)
        else
            msg = 'Usage: /info clamming <value>, e.g. /info clamming 12.3'
        end
        print(chat.header('InfoExporter'):append(chat.message(msg)))
    elseif (arg == 'aggro') then
        local ok, err = pcall(info.aggro.Diag)
        if (not ok) then print(chat.header('InfoExporter'):append(chat.message('aggro check failed: ' .. tostring(err)))) end
    elseif (arg == 'dump') then
        info.DumpCurrencies()
    elseif (arg == 'find') then
        info.FindCurrencyValue(args[3])
    else
        -- Ignore a second /info arriving within 0.4s (it would just hide the window again).
        local now = os.clock()
        if (now - lastInfoCmd > 0.4) then
            lastInfoCmd = now
            if (infoVisible[1] and not info.windowHidden) then
                -- Showing: /info hides it like the Hide button (only the Show button stays).
                if (not info.showMoved and info.lastHideButtonPos ~= nil) then info.hideButtonPos = info.lastHideButtonPos end
                info.windowHidden = true
            else
                -- Hidden (or not open yet): /info shows the full window and refreshes it.
                -- pcall so a collection error can never stop the window from showing.
                pcall(info.CollectInfo)
                pcall(LoadInfo)
                local nm = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0)
                if (nm ~= nil and nm ~= '') then infoSelected = nm end
                infoVisible[1] = true
                info.windowHidden = false
                infoFocus = true
                lastAutoRefresh = os.clock() -- /info just refreshed, so the 60 second timer starts now
                if (checkparam_on_info) then
                    pcall(BeginCapture, true, checkparam_hide_on_info)
                end
            end
        end
    end
end)

ashita.events.register('d3d_present', 'infoexporter_metrics_cb', function() if (info.settings.Tab('Metrics')) then info.metrics.Tick() end end) -- before the window draws
ashita.events.register('d3d_present', 'infoexporter_present_cb', DrawInfoWindow)
ashita.events.register('d3d_present', 'infoexporter_expbuff_cb', function() if (info.settings.On('expboost')) then CheckDedicationBuff() end end)
ashita.events.register('d3d_present', 'infoexporter_bar_cb', function() if (info.settings.On('bar')) then DrawBar() end end)
ashita.events.register('d3d_present', 'infoexporter_tally_cb', function()
    if (info.settings.On('tally')) then DrawTallyWindow() else info.tallyBtnRect, info.tallyGhostRect = nil, nil end
end)
-- Left clicks on the Show / Hide buttons (gil panel and main window) are handled here and
-- blocked, so they don't also click in the game. (A blocked click never reaches ImGui either, so
-- the button's action is done here.) With Shift held nothing is blocked, so Shift + drag still
-- moves the buttons and the panel.
ashita.events.register('mouse', 'infoexporter_mouse_cb', function(e)
    local msg = e.message
    if (msg ~= 0x201 and msg ~= 0x202 and msg ~= 0x203) then return end -- left down / up / double-click
    if (msg == 0x202) then
        if (info.mouseHeld) then e.blocked = true end
        info.mouseHeld = false
        return
    end
    if (ShiftHeld()) then return end
    local function In(r) return r ~= nil and r[1] ~= nil and e.x >= r[1] and e.x <= r[3] and e.y >= r[2] and e.y <= r[4] end
    local hit = false
    if (In(info.showClickRect) and not info.showCovered) then
        info.windowHidden = not info.windowHidden
        hit = true
    elseif (In(info.tallyBtnRect)) then
        tallyPos.collapsed = not tallyPos.collapsed
        SaveTallyPos()
        hit = true
    elseif (In(info.tallyGhostRect)) then
        tallyPos.collapsed = true
        SaveTallyPos()
        hit = true
    end
    if (hit) then e.blocked = true end
    info.mouseHeld = hit
end)
ashita.events.register('d3d_present', 'infoexporter_aggro_cb', function() info.aggro.Present() end)
ashita.events.register('packet_in', 'infoexporter_expboost_cb', function(e) if (info.settings.On('expboost')) then return OnExpBoostPacket(e) end end)
ashita.events.register('packet_in', 'infoexporter_packet_cb', function(e) if (info.settings.On('currency')) then return OnCurrencyPacket(e) end end)
ashita.events.register('packet_in', 'infoexporter_conquest_cb', function(e) if (info.settings.On('conquest')) then return OnConquestPacket(e) end end)
ashita.events.register('packet_in', 'infoexporter_keyitems_cb', function(e) if (info.settings.On('keyitems')) then return OnKeyItemPacket(e) end end)
ashita.events.register('packet_in', 'infoexporter_log_cb', function(e) if (info.settings.On('log')) then return OnLogPacket(e) end end)
ashita.events.register('packet_in', 'infoexporter_items_cb', function(e) if (info.settings.Tab('Items')) then return Items.OnPacket(e) end end)
ashita.events.register('packet_in', 'infoexporter_metricspkt_cb', function(e) if (info.settings.Tab('Metrics')) then info.metrics.OnPacket(e) end end)
ashita.events.register('d3d_present', 'infoexporter_itemsave_cb', function() if (info.settings.Tab('Items')) then Items.Tick() end end)
ashita.events.register('unload', 'infoexporter_unload_cb', Items.OnUnload)
ashita.events.register('text_in', 'infoexporter_checkparam_cb', OnCheckparamText)
ashita.events.register('text_in', 'infoexporter_fame_cb', function(e) if (info.settings.On('fame')) then return OnFameText(e) end end)
ashita.events.register('text_in', 'infoexporter_exphist_text_cb', function(e) if (info.settings.Tab('Exp History')) then pcall(info.exphist.OnText, e) end end)
ashita.events.register('d3d_present', 'infoexporter_exphist_cb', function() pcall(info.exphist.Tick) end)
ashita.events.register('unload', 'infoexporter_exphist_unload_cb', function() if (info.exphist.X.dirty) then pcall(info.exphist.Save) end end)
ashita.events.register('text_in', 'infoexporter_gilhist_text_cb', function(e) if (info.settings.Tab('Gil History')) then pcall(info.gilhist.OnText, e) end end)
ashita.events.register('packet_in', 'infoexporter_gilhist_in_cb', function(e) if (info.settings.Tab('Gil History')) then info.gilhist.OnPacketIn(e) end end)
ashita.events.register('packet_out', 'infoexporter_gilhist_out_cb', function(e) if (info.settings.Tab('Gil History')) then info.gilhist.OnPacketOut(e) end end)
-- Xbox controller: pressing B three times quickly (within 0.8 seconds) hides the Character Info
-- window and its popups, like the Hide button; pressing X three times quickly shows it again.
-- Button ids as Ashita v4 reports them (B = 13, X = 14, same as tCrossBar's Xbox layout). The
-- presses still reach the game. Can be turned off in Settings.
info.pad = { [13] = { down = false, presses = {} }, [14] = { down = false, presses = {} } }
ashita.events.register('xinput_button', 'infoexporter_padb_cb', function(e)
    local b = info.pad[e.button]
    if (b == nil or not info.settings.On('padhide')) then return end
    local down = (e.state == 1)
    if (down and not b.down) then
        local now, keep = os.clock(), {}
        for _, t in ipairs(b.presses) do if (now - t <= 0.8) then keep[#keep + 1] = t end end
        keep[#keep + 1] = now
        if (#keep >= 3) then
            keep = {}
            info.windowHidden = (e.button == 13)
        end
        b.presses = keep
    end
    b.down = down
end)

-- Keyboard: pressing Esc three times quickly (within 0.8 seconds) hides the Character Info window,
-- like triple B on a controller. Held-key repeats don't count, and Esc still reaches the game.
info.escPresses = {}
ashita.events.register('key', 'infoexporter_esc_cb', function(e)
    if (e.wparam ~= 0x1B or not info.settings.On('eschide')) then return end
    local lp = tonumber(e.lparam) or 0
    if (lp < 0) then lp = lp + 4294967296 end
    local up = lp >= 2147483648                     -- bit 31: key is being released
    local wasDown = (lp % 2147483648) >= 1073741824 -- bit 30: key was already down (auto-repeat)
    if (up or wasDown) then return end
    local now, keep = os.clock(), {}
    for _, t in ipairs(info.escPresses) do if (now - t <= 0.8) then keep[#keep + 1] = t end end
    keep[#keep + 1] = now
    if (#keep >= 3) then
        keep = {}
        info.windowHidden = true
    end
    info.escPresses = keep
end)

-- XIUI and similar addons draw on imgui's foreground layer, which is always drawn above every
-- window, so no window can be put in front of them. With Always on top and "Hide other overlays"
-- on, Ashita's on-screen objects are hidden while the Character Info window is showing (XIUI hides
-- itself when they are, the same way the autohide addon works) and shown again when it hides.
-- Only undoes what this addon did.
function info.SetOverlaysHidden(hide)
    if (info.overlaysHidden == hide) then return end
    local fm = AshitaCore:GetFontManager()
    local pm = AshitaCore:GetPrimitiveManager()
    local ok = pcall(function()
        if (fm.SetVisible ~= nil) then fm:SetVisible(not hide) else fm:SetHideObjects(hide) end
    end)
    pcall(function()
        if (pm.SetVisible ~= nil) then pm:SetVisible(not hide) else pm:SetHideObjects(hide) end
    end)
    if (ok) then info.overlaysHidden = hide end
end
ashita.events.register('d3d_present', 'infoexporter_overlays_cb', function()
    local ws = info.windowSettings or {}
    local want = (ws.onTop == true and ws.hideOverlays ~= false and not info.windowHidden) or false
    if (want or info.overlaysHidden) then pcall(info.SetOverlaysHidden, want) end
end)
ashita.events.register('unload', 'infoexporter_overlays_unload_cb', function()
    if (info.overlaysHidden) then pcall(info.SetOverlaysHidden, false) end
end)
ashita.events.register('d3d_present', 'infoexporter_gilhist_cb', function()
    if (info.settings.Tab('Gil History')) then pcall(info.gilhist.Tick) else info.gilhist.H.seenChar = nil end -- off: start fresh when turned back on
end)