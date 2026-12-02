-- GSC Twitch Emotes: Guild Professions tab.
--
-- Shows which guildmates have which profession, their skill, whether they are
-- online, and the recipes they know with the materials each one needs.
--
-- Profession/skill-line handling and the trade-skill scans are adapted from
-- GuildForge (https://github.com/TheFrosty02/GuildForge, public domain /
-- Unlicense), which already runs on WoW: Forever.
--
-- How the sync works (guild addon messages, prefix GSCPROF):
--   * Everyone announces their professions (name, skill, recipe count and a
--     checksum of their recipe list) at login, after /reload, when skills
--     change and when the Sync button is pressed.
--   * A client that sees a checksum it doesn't have asks that player for the
--     list; the owner answers once and everybody listening saves it.
--   * Recipes can only be read from the game while that profession's window is
--     open, so they are scanned when you open it and saved for later logins.

local addonName, ns = ...
if type(ns) ~= "table" then ns = {} end

local Prof = {}
ns.Prof = Prof

local PREFIX = "GSCPROF"
local PROTOCOL = 1
local MAX_MESSAGE = 250

------------------------------------------------------------------ constants
local PROFESSIONS = {
    "Alchemy", "Blacksmithing", "Enchanting", "Engineering",
    "Leatherworking", "Tailoring", "Cooking",
}

local ICONS = {
    Alchemy = "Interface\\Icons\\Trade_Alchemy",
    Blacksmithing = "Interface\\Icons\\Trade_BlackSmithing",
    Enchanting = "Interface\\Icons\\Trade_Engraving",
    Engineering = "Interface\\Icons\\Trade_Engineering",
    Leatherworking = "Interface\\Icons\\Trade_LeatherWorking",
    Tailoring = "Interface\\Icons\\Trade_Tailoring",
    Cooking = "Interface\\Icons\\INV_Misc_Food_15",
}

-- Professions that have a recipe window (gathering professions don't).
local CRAFTABLE = {
    Alchemy = true, Blacksmithing = true, Enchanting = true, Engineering = true,
    Leatherworking = true, Tailoring = true, Cooking = true,
}

local VALID = {}
for _, name in ipairs(PROFESSIONS) do VALID[name] = true end

-- Skill-line IDs are the same in every language (GuildForge).
local SKILL_LINES = {
    [171] = "Alchemy", [164] = "Blacksmithing", [333] = "Enchanting", [202] = "Engineering",
    [165] = "Leatherworking", [197] = "Tailoring", [185] = "Cooking",
}

-- Apprentice spells are named like their profession.
local PROFESSION_SPELLS = {
    Alchemy = 2259, Blacksmithing = 2018, Enchanting = 7411, Engineering = 4036,
    Leatherworking = 2108, Tailoring = 3908, Cooking = 2550,
}

------------------------------------------------------------------ helpers
local function isSecret(value)
    return type(issecretvalue) == "function" and issecretvalue(value) and true or false
end

local function now() return (time and time()) or 0 end

local function later(seconds, fn)
    if C_Timer and C_Timer.After then C_Timer.After(seconds, fn) else fn() end
end

local function safe(fn, ...)
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
end

-- Names inside messages: no '|', '~', ';' or line breaks, and not too long.
local function clean(value)
    return (tostring(value or ""):gsub("[|\r\n~;^]", " "):sub(1, 60))
end

-- Order-sensitive checksum of a sorted recipe-name list.
local function listHash(list)
    local h = #list
    for _, entry in ipairs(list) do
        local name = type(entry) == "table" and entry.name or entry
        for i = 1, #name do h = (h * 31 + name:byte(i)) % 16777213 end
        local cat = type(entry) == "table" and entry.cat
        if cat and cat ~= "" then
            -- Lists without categories (older versions) hash exactly as before.
            h = (h * 31 + 124) % 16777213
            for i = 1, #cat do h = (h * 31 + cat:byte(i)) % 16777213 end
        end
        h = (h * 31 + 10) % 16777213
    end
    return h
end

local GetItemInfoFn = GetItemInfo or (C_Item and C_Item.GetItemInfo)
local GetItemIconFn = GetItemIcon or (C_Item and C_Item.GetItemIconByID)
local GetSpellTextureFn = GetSpellTexture or (C_Spell and C_Spell.GetSpellTexture)

local function spellName(id)
    if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
    return GetSpellInfo and (GetSpellInfo(id))
end

local function itemName(id)
    if not id then return "?" end
    local name
    if C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(id) end
    if not name and GetItemInfoFn then name = GetItemInfoFn(id) end
    if type(name) == "string" and not isSecret(name) and name ~= "" then return name end
    -- Not cached yet: ask the game; GET_ITEM_INFO_RECEIVED redraws the list.
    if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
    return "Item " .. tostring(id)
end

local function itemIconOf(id)
    if not id then return nil end
    if GetItemIconFn then
        local icon = GetItemIconFn(id)
        if icon then return icon end
    end
    -- Request data so a later refresh can show the icon.
    if C_Item and C_Item.RequestLoadItemDataByID then
        pcall(C_Item.RequestLoadItemDataByID, id)
    end
end

-- Recipe icons: modern recipeIDs are not always valid spell IDs for GetSpellTexture.
-- Prefer the icon stored at scan time, then GetRecipeInfo / GetRecipeSchematic, then spell texture.
local function recipeIconOf(entry)
    if not entry then return nil end
    if entry.icon then return entry.icon end
    local id = entry.id
    if not id then return nil end
    local T = C_TradeSkillUI
    if T and T.GetRecipeInfo then
        local info = safe(T.GetRecipeInfo, id)
        if type(info) == "table" and info.icon then return info.icon end
    end
    if T and T.GetRecipeSchematic then
        local schematic = safe(T.GetRecipeSchematic, id, false)
        if type(schematic) == "table" and schematic.icon then return schematic.icon end
    end
    if GetSpellTextureFn then
        local tex = GetSpellTextureFn(id)
        if tex then return tex end
    end
end

local function realm() return (GetRealmName and GetRealmName()) or "Unknown" end

------------------------------------------------------------------ names
-- WoW: Forever has one realm per ruleset and adds surnames, so a character is
-- its name (plus surname) alone; elsewhere it is name-realm (GuildForge).
local FOREVER = (function()
    local iface = GetBuildInfo and select(4, GetBuildInfo())
    return type(iface) == "number" and iface >= 16000 and iface < 17000
end)()

local cachedPlayer

local function root()
    GSCTwitchEmotes_ProfDB = GSCTwitchEmotes_ProfDB or {}
    local r = GSCTwitchEmotes_ProfDB
    r.guilds = r.guilds or {}
    r.knownAs = r.knownAs or {}
    return r
end

local function playerName()
    if cachedPlayer then return cachedPlayer end
    local name, surname = UnitName("player")
    if name and not isSecret(name) then
        local learned = root().knownAs[name .. "-" .. realm()]
        if FOREVER and type(surname) == "string" and not isSecret(surname) and surname ~= "" then
            name = name .. " " .. surname
        end
        cachedPlayer = learned or name
    end
    return cachedPlayer
end

local function key()
    if FOREVER then return playerName() or "Unknown" end
    return (playerName() or "Unknown") .. "-" .. realm()
end

local function normalizeRealm(server) return (server or ""):gsub("[^%w]", ""):lower() end

local function splitName(name)
    if type(name) ~= "string" or isSecret(name) then return nil end
    local own = normalizeRealm(realm())
    local start = 1
    while true do
        local dash = name:find("-", start, true)
        if not dash then break end
        if normalizeRealm(name:sub(dash + 1)) == own then name = name:sub(1, dash - 1); break end
        start = dash + 1
    end
    if FOREVER then
        local parts = {}
        for part in name:gmatch("[^%s%-]+") do
            if part:find("%d") or #parts == 2 then break end
            parts[#parts + 1] = part
        end
        if #parts == 0 then return nil end
        return table.concat(parts, " "), realm()
    end
    local character, server = name:match("^([^-]+)%-(.+)$")
    if not character then return name, realm() end
    return character, server
end

local function nameId(name)
    local character, server = splitName(name)
    if not character then return nil end
    if FOREVER then return (character:gsub("%s", ""):lower()) end
    return character:gsub("%s", ""):lower() .. "-" .. normalizeRealm(server)
end

-- Our own guild messages echo back with the name the server uses for us.
local function learnOwnName(sender)
    local character = splitName(sender)
    local base = UnitName("player")
    if not character or character == cachedPlayer or not base or isSecret(base) then return end
    -- Only adopt a name that starts with our own character name.
    if character:lower():sub(1, #base) ~= base:lower() then return end
    cachedPlayer = character
    root().knownAs[base .. "-" .. realm()] = character
end

local function senderMatches(sender, who)
    if isSecret(sender) then return true end
    local id = nameId(sender)
    return id ~= nil and id == nameId(who)
end

local function myId() return nameId(key()) end

------------------------------------------------------------------ data
local db                    -- members of the current guild: [nameId] = record
local tempMembers = {}      -- used until the guild name is known
local stats = { sent = 0, received = 0, lists = 0, asks = 0, bad = 0 }
local lastSyncAt = 0
local redraw = false

-- record = { name, professions = {{name,rank,max}}, recipes = {[prof] = {entries}},
--            hash = {[prof] = n}, announced = {[prof] = {count, hash}}, updated, window = {[prof] = {rank,max}} }
local function newRecord(name)
    return { name = name, professions = {}, recipes = {}, hash = {}, announced = {}, updated = now() }
end

local function guildName()
    if not (IsInGuild and IsInGuild()) then return nil end
    local name = GetGuildInfo and GetGuildInfo("player")
    if type(name) == "string" and not isSecret(name) and name ~= "" then return name end
end

local function selectGuild()
    local r = root()
    local g = guildName()
    if not g then
        if not db then db = tempMembers end
        return false
    end
    r.guilds[g] = r.guilds[g] or { members = {} }
    local bucket = r.guilds[g].members
    if db ~= bucket then
        for id, rec in pairs(tempMembers) do
            if not bucket[id] then bucket[id] = rec end
        end
        for id in pairs(tempMembers) do tempMembers[id] = nil end
        db = bucket
    end
    return true
end

local function members()
    if not db then selectGuild() end
    return db or tempMembers
end

local function member(who, create)
    local id = nameId(who)
    if not id then return nil end
    local m = members()
    local rec = m[id]
    if not rec and create then
        rec = newRecord(who)
        m[id] = rec
    end
    return rec, id
end

local function mine()
    local rec = member(key(), true)
    if rec then rec.name = key() end
    return rec
end

local function findProfession(rec, prof)
    for _, p in ipairs(rec.professions or {}) do
        if p.name == prof then return p end
    end
end

------------------------------------------------------------------ roster
local guildOnline, guildMembers, rosterHasOffline = {}, {}, false

local function refreshRoster()
    for k in pairs(guildOnline) do guildOnline[k] = nil end
    for k in pairs(guildMembers) do guildMembers[k] = nil end
    rosterHasOffline = false
    if not (IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo) then return end
    for i = 1, GetNumGuildMembers() do
        local name, _, _, _, _, _, _, _, online = GetGuildRosterInfo(i)
        local id = nameId(name)
        if id then
            guildMembers[id] = true
            if online then guildOnline[id] = true else rosterHasOffline = true end
        end
    end
end

local function rosterComplete()
    if next(guildMembers) == nil then return false end
    if rosterHasOffline then return true end
    return (GetGuildRosterShowOffline and GetGuildRosterShowOffline()) and true or false
end

local function requestRoster()
    if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster()
    elseif GuildRoster then GuildRoster() end
end

local function isOnline(id)
    return id == myId() or guildOnline[id] == true
end

-- Hide (and forget) people who have left the guild, once the roster is complete.
local function isGuildMember(id)
    if id == myId() then return true end
    if not rosterComplete() then return true end
    return guildMembers[id] == true
end

local function pruneFormerMembers()
    if not rosterComplete() or not db then return end
    for id in pairs(db) do
        if id ~= myId() and not guildMembers[id] then db[id] = nil end
    end
end

------------------------------------------------------------------ sending
local hiQueue, loQueue = {}, {}
local allowance = 8
local announceDue
local lastAnnounce = 0
local syncReady = false

local function send(payload, low)
    if not (IsInGuild and IsInGuild()) then return false end
    local q = low and loQueue or hiQueue
    if #q < 400 then q[#q + 1] = payload end
    return true
end

local function queued() return #hiQueue + #loQueue end

local function rawSend(payload)
    local fn = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
    if not fn then return false, false end
    local result = fn(PREFIX, payload, "GUILD")
    if result == false then return false, true end
    if type(result) == "number" and result ~= 0 then
        local codes = Enum and Enum.SendAddonMessageResult
        local throttled = result == 3 or result == 8
            or (codes and (result == codes.AddonMessageThrottle or result == codes.ChannelThrottle))
        return false, throttled and true or false
    end
    return true, false
end

-- Blizzard only restricts addon chat in instances and combat.
local function messagingBlocked()
    local C = C_ChatInfo
    if not C then return false end
    local inInstance = IsInInstance and IsInInstance()
    local inCombat = InCombatLockdown and InCombatLockdown()
    if not inInstance and not inCombat then return false end
    for _, fname in ipairs({ "AreOutgoingAddonChatMessagesRestricted", "InChatMessagingLockdown" }) do
        local check = C[fname]
        if check and check() == true then return true end
    end
    return false
end

local failures = 0
-- Blizzard allows a burst of 10 messages refilling at 1/second; stay a little under that.
local function drain(elapsed)
    allowance = math.min(8, allowance + elapsed * 0.9)
    if queued() == 0 or not (IsInGuild and IsInGuild()) or messagingBlocked() then return end
    while queued() > 0 and allowance >= 1 do
        local q = (#hiQueue > 0) and hiQueue or loQueue
        local ok, throttled = rawSend(q[1])
        if ok then
            table.remove(q, 1)
            allowance = allowance - 1
            failures = 0
            stats.sent = stats.sent + 1
        else
            if throttled then
                allowance = 0
            else
                failures = failures + 1
                if failures >= 5 then table.remove(q, 1); failures = 0 end
                allowance = allowance - 1
            end
            return
        end
    end
end

------------------------------------------------------------------ own professions
local function englishProfession(name, skillLine)
    local english = skillLine and not isSecret(skillLine) and SKILL_LINES[tonumber(skillLine) or 0]
    if english then
        Prof.ownNames = Prof.ownNames or {}
        if type(name) == "string" and not isSecret(name) then Prof.ownNames[name] = english end
        return english
    end
    if type(name) ~= "string" or isSecret(name) then return nil end
    if VALID[name] then return name end
    Prof.ownNames = Prof.ownNames or {}
    if Prof.ownNames[name] then return Prof.ownNames[name] end
    if not Prof.localNames then
        local map = {}
        local function add(localName, english, trusted)
            if type(localName) ~= "string" or isSecret(localName) or localName == "" then return end
            if trusted or map[localName] == nil then map[localName] = english
            elseif map[localName] ~= english then map[localName] = false end
        end
        local T = C_TradeSkillUI
        if T and T.GetTradeSkillDisplayName then
            for id, eng in pairs(SKILL_LINES) do
                local ok, n = pcall(T.GetTradeSkillDisplayName, id)
                if ok then add(n, eng) end
            end
        end
        for eng, spell in pairs(PROFESSION_SPELLS) do
            local ok, n = pcall(spellName, spell)
            if ok then add(n, eng, true) end
        end
        Prof.localNames = map
    end
    return Prof.localNames[name] or nil
end

-- Professions confirmed only by their window (the skill list didn't name them).
local function windowSkills()
    local rec = mine()
    if not rec then return {} end
    rec.window = rec.window or {}
    return rec.window
end

local function scanSkills()
    local list, seen = {}, {}
    if GetNumSkillLines and GetSkillLineInfo then
        for i = 1, GetNumSkillLines() do
            local name, header, _, rank, _, _, maximum = GetSkillLineInfo(i)
            name = not header and englishProfession(name)
            if name and VALID[name] and not seen[name] then
                seen[name] = true
                list[#list + 1] = { name = name, rank = tonumber(rank) or 0, max = tonumber(maximum) or 0 }
            end
        end
    end
    if GetProfessions and GetProfessionInfo then
        for _, slot in ipairs({ GetProfessions() }) do
            if slot then
                local name, _, rank, maximum, _, _, skillLine = GetProfessionInfo(slot)
                name = englishProfession(name, skillLine)
                if name and VALID[name] and not seen[name] then
                    seen[name] = true
                    list[#list + 1] = { name = name, rank = tonumber(rank) or 0, max = tonumber(maximum) or 0 }
                end
            end
        end
    end
    local found = #list
    local stored = windowSkills()
    for prof, s in pairs(stored) do
        if seen[prof] then
            stored[prof] = nil          -- the skill list sees it now
        elseif VALID[prof] then
            seen[prof] = true
            list[#list + 1] = { name = prof, rank = s.rank or 0, max = s.max or 0 }
        end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    return list, found
end

local function announce(force)
    if not (IsInGuild and IsInGuild()) then return end
    local t = now()
    if not force and t - lastAnnounce < 15 then
        announceDue = lastAnnounce + 15
        return
    end
    announceDue = nil
    lastAnnounce = t
    local rec = mine()
    if not rec or #rec.professions == 0 then return end
    local names = {}
    for _, p in ipairs(rec.professions) do names[#names + 1] = p.name end
    send("N|" .. key() .. "|" .. table.concat(names, ","))
    for _, p in ipairs(rec.professions) do
        local list = rec.recipes[p.name]
        local count = list and #list or 0
        local hash = count > 0 and (rec.hash[p.name] or listHash(list)) or 0
        send(string.format("P|%s|%s|%d|%d|%d|%d", key(), p.name, p.rank, p.max, count, hash))
    end
end

-- Re-reads your skill list; true when something changed.
local function updateOwnSkills()
    local rec = mine()
    if not rec then return false end
    local list, found = scanSkills()
    -- The game may not have the skill list ready yet: never wipe what we know.
    if #list == 0 then return false end
    local changed = #list ~= #rec.professions
    if not changed then
        for i, p in ipairs(list) do
            local old = rec.professions[i]
            if not old or old.name ~= p.name or old.rank ~= p.rank or old.max ~= p.max then changed = true; break end
        end
    end
    if found > 0 then
        local has = {}
        for _, p in ipairs(list) do has[p.name] = true end
        for prof in pairs(rec.recipes) do
            if not has[prof] then rec.recipes[prof] = nil; rec.hash[prof] = nil; changed = true end
        end
    end
    rec.professions = list
    rec.updated = now()
    return changed
end

local function noteWindowSkill(prof, rank, maximum)
    rank, maximum = tonumber(rank), tonumber(maximum)
    local rec = mine()
    if not rec or not prof then return end
    local listed = findProfession(rec, prof)
    if listed then
        if rank and maximum and maximum > 0 and (listed.rank ~= rank or listed.max ~= maximum) then
            local s = rec.window and rec.window[prof]
            if s then s.rank, s.max = rank, maximum end
        end
        return
    end
    if not (rank and maximum and maximum > 0) then return end
    windowSkills()[prof] = { rank = rank, max = maximum }
    rec.professions[#rec.professions + 1] = { name = prof, rank = rank, max = maximum }
    table.sort(rec.professions, function(a, b) return a.name < b.name end)
    announce(false)
end

------------------------------------------------------------------ recipe scans
local function itemId(link)
    return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

local function spellFromLink(link)
    if type(link) ~= "string" or isSecret(link) then return nil end
    return tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)"))
end

-- Saves a finished scan and tells the guild when the list changed.
local filterWarned = {}
local function byCategoryThenName(a, b)
    local ao, bo = a.order or 0, b.order or 0
    if ao ~= bo then return ao < bo end
    local ac, bc = a.cat or "", b.cat or ""
    if ac ~= bc then return ac < bc end
    return a.name < b.name
end

local function commitScan(prof, entries)
    if #entries == 0 then return end
    table.sort(entries, byCategoryThenName)
    local rec = mine()
    if not rec then return end
    local old = rec.recipes[prof]
    -- A filtered window may show fewer recipes; don't erase a larger saved list.
    if old and #entries < #old then
        if not filterWarned[prof] then
            filterWarned[prof] = true
            print("|cff00ccffGSC Professions:|r your " .. prof .. " window shows " .. #entries
                .. " of your " .. #old .. " saved recipes, so the saved list was kept. "
                .. "A filter in the profession window can hide recipes.")
        end
        return
    end
    local changed = not old or #old ~= #entries
    if not changed then
        for i, entry in ipairs(entries) do
            if old[i].name ~= entry.name or (old[i].cat or "") ~= (entry.cat or "") then changed = true; break end
        end
    end
    -- Reagents can fill in later (item data loading), so always keep the newest.
    rec.recipes[prof] = entries
    rec.hash[prof] = listHash(entries)
    rec.updated = now()
    if changed then
        announce(false)
        redraw = true
    end
end

-- WoW: Forever's profession window (C_TradeSkillUI).
local function schematicDetails(recipeID)
    local T = C_TradeSkillUI
    local schematic = T.GetRecipeSchematic and T.GetRecipeSchematic(recipeID, false)
    local basicReagent = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
    local reagents = {}
    for _, slot in ipairs(schematic and schematic.reagentSlotSchematics or {}) do
        local first = slot.reagents and slot.reagents[1]
        if first and first.itemID and (not basicReagent or slot.reagentType == basicReagent) then
            reagents[#reagents + 1] = { id = first.itemID, n = tonumber(slot.quantityRequired) or 1 }
        end
    end
    return reagents
end

-- Category name (the group header in the profession window) and a sort key that follows
-- the game's own ordering, parents first.
local function categoryInfo(T, id, cache)
    if not id then return nil end
    local cached = cache[id]
    if cached ~= nil then return cached or nil end
    local info = T.GetCategoryInfo and safe(T.GetCategoryInfo, id)
    if type(info) ~= "table" or type(info.name) ~= "string" or isSecret(info.name) then
        cache[id] = false
        return nil
    end
    local c = { name = clean(info.name), parent = info.parentCategoryID, order = tonumber(info.uiOrder) or 0 }
    cache[id] = c
    return c
end

local function categoryOf(T, id, cache)
    local chain, current, guard = {}, id, 0
    while current and current ~= 0 and guard < 4 do
        local c = categoryInfo(T, current, cache)
        if not c then break end
        table.insert(chain, 1, c)
        current = c.parent
        guard = guard + 1
    end
    if #chain == 0 then return "", 0 end
    local key = 0
    for _, c in ipairs(chain) do key = key * 1000 + math.min(999, math.max(0, c.order)) end
    return chain[#chain].name, key
end

local function scanModern()
    local T = C_TradeSkillUI
    if GetTradeSkillInfo or not (T and T.GetAllRecipeIDs and T.GetRecipeInfo) then return end
    -- Only your own recipes are yours to share, not a linked or guild window.
    if (T.IsTradeSkillLinked and T.IsTradeSkillLinked()) or (T.IsTradeSkillGuild and T.IsTradeSkillGuild()) then return end
    local base = T.GetBaseProfessionInfo and T.GetBaseProfessionInfo()
    local prof = base and englishProfession(base.professionName, base.professionID)
    if not CRAFTABLE[prof] then return end
    noteWindowSkill(prof, base.skillLevel, base.maxSkillLevel)
    local entries, seen, cache = {}, {}, {}
    for _, recipeID in ipairs(T.GetAllRecipeIDs() or {}) do
        local info = T.GetRecipeInfo(recipeID)
        if info and info.name and info.learned and not seen[info.name] then
            seen[info.name] = true
            local ok, catName, catOrder = pcall(categoryOf, T, info.categoryID, cache)
            if not ok then catName, catOrder = "", 0 end
            local icon = info.icon
            local itemID = nil
            local schematic = T.GetRecipeSchematic and safe(T.GetRecipeSchematic, recipeID, false)
            if type(schematic) == "table" then
                if not icon then icon = schematic.icon end
                itemID = schematic.outputItemID
            end
            if not itemID and info.hyperlink then
                itemID = itemId(info.hyperlink)
            end
            entries[#entries + 1] = {
                id = recipeID, name = clean(info.name), reagents = schematicDetails(recipeID),
                cat = catName, order = catOrder, icon = icon, itemID = itemID,
            }
        end
    end
    commitScan(prof, entries)
end

-- Classic-style windows (Classic Era).
local function scanTradeSkill()
    if not (GetNumTradeSkills and GetTradeSkillInfo) then return end
    local windowName, windowRank, windowMax
    if GetTradeSkillLine then windowName, windowRank, windowMax = GetTradeSkillLine() end
    local prof = englishProfession(windowName)
    if not CRAFTABLE[prof] then return end
    noteWindowSkill(prof, windowRank, windowMax)
    local entries, seen = {}, {}
    local header, headerCount = "", 0
    for i = 1, GetNumTradeSkills() do
        local name, kind = GetTradeSkillInfo(i)
        if name and kind == "header" then
            header = clean(name)
            headerCount = headerCount + 1
        end
        if name and kind ~= "header" and not seen[name] then
            seen[name] = true
            local reagents = {}
            for r = 1, (GetTradeSkillNumReagents and GetTradeSkillNumReagents(i) or 0) do
                local reagentName, _, count = GetTradeSkillReagentInfo(i, r)
                local link = GetTradeSkillReagentItemLink and GetTradeSkillReagentItemLink(i, r)
                reagents[#reagents + 1] = { id = itemId(link), n = tonumber(count) or 1, name = reagentName }
            end
            local spellId = spellFromLink(GetTradeSkillRecipeLink and GetTradeSkillRecipeLink(i))
            local icon = GetTradeSkillIcon and GetTradeSkillIcon(i)
            if not icon and spellId and GetSpellTextureFn then icon = GetSpellTextureFn(spellId) end
            local itemLink = GetTradeSkillItemLink and GetTradeSkillItemLink(i)
            local itemID = itemId(itemLink)
            entries[#entries + 1] = {
                id = spellId,
                name = clean(name),
                reagents = reagents,
                cat = header, order = headerCount,
                icon = icon, itemID = itemID,
            }
        end
    end
    commitScan(prof, entries)
end

local function scanCraft()
    if not (GetNumCrafts and GetCraftInfo) then return end
    local prof = englishProfession(GetCraftDisplaySkillLine and GetCraftDisplaySkillLine())
    if not CRAFTABLE[prof] then return end
    local entries, seen = {}, {}
    local header, headerCount = "", 0
    for i = 1, GetNumCrafts() do
        local name, _, kind = GetCraftInfo(i)
        if name and kind == "header" then
            header = clean(name)
            headerCount = headerCount + 1
        end
        if name and kind ~= "header" and not seen[name] then
            seen[name] = true
            local reagents = {}
            for r = 1, (GetCraftNumReagents and GetCraftNumReagents(i) or 0) do
                local reagentName, _, count = GetCraftReagentInfo(i, r)
                local link = GetCraftReagentItemLink and GetCraftReagentItemLink(i, r)
                reagents[#reagents + 1] = { id = itemId(link), n = tonumber(count) or 1, name = reagentName }
            end
            local craftLink = GetCraftItemLink and GetCraftItemLink(i)
            local spellId = spellFromLink(GetCraftRecipeLink and GetCraftRecipeLink(i)) or spellFromLink(craftLink)
            local icon = GetCraftIcon and GetCraftIcon(i)
            if not icon and spellId and GetSpellTextureFn then icon = GetSpellTextureFn(spellId) end
            local itemID = itemId(craftLink)
            entries[#entries + 1] = {
                id = spellId,
                name = clean(name),
                reagents = reagents,
                cat = header, order = headerCount,
                icon = icon, itemID = itemID,
            }
        end
    end
    commitScan(prof, entries)
end

local scanScheduled = false
local function scanRecipes()
    scanScheduled = false
    safe(scanTradeSkill)
    safe(scanCraft)
    safe(scanModern)
end

------------------------------------------------------------------ recipe messages
-- One recipe: id~name~itemID:count,itemID:count~category[~icon]
-- The category is only written when it differs from the previous recipe in the same
-- message ("-" = none); a blank category field means "same as before". Older versions
-- sent three or four fields, which reads as "no category" / "no icon".
local function encodeEntry(entry, categoryField)
    local parts = {}
    for _, r in ipairs(entry.reagents or {}) do
        if r.id then parts[#parts + 1] = r.id .. ":" .. (r.n or 1) end
    end
    local base = (entry.id or "") .. "~" .. entry.name .. "~" .. table.concat(parts, ",") .. "~" .. (categoryField or "")
    if entry.icon or entry.itemID then
        base = base .. "~" .. tostring(entry.icon or "")
        if entry.itemID then
            base = base .. "~" .. tostring(entry.itemID)
        end
    end
    return base
end

local function decodeEntry(text)
    local id, name, reag, rest = text:match("^([^~]*)~([^~]*)~([^~]*)~?(.*)$")
    if not name or name == "" then return nil end
    local categoryField, iconField, itemField = "", nil, nil
    if rest and rest ~= "" then
        local rest2
        categoryField, rest2 = rest:match("^([^~]*)~?(.*)$")
        if rest2 and rest2 ~= "" then
            iconField, itemField = rest2:match("^([^~]*)~?(.*)$")
            if iconField == "" then iconField = nil end
            if itemField == "" then itemField = nil end
        end
    end
    local reagents = {}
    for rid, n in reag:gmatch("(%d+):(%d+)") do
        reagents[#reagents + 1] = { id = tonumber(rid), n = tonumber(n) }
    end
    local entry = { id = tonumber(id), name = name, reagents = reagents }
    if iconField and iconField ~= "" then
        entry.icon = tonumber(iconField) or iconField
    end
    if itemField and itemField ~= "" then
        entry.itemID = tonumber(itemField)
    end
    return entry, categoryField
end

local sentAt = {}
local function queueRecipes(prof)
    local rec = mine()
    local list = rec and rec.recipes[prof]
    if not list or #list == 0 then return end
    local t = now()
    local hash = rec.hash[prof] or listHash(list)
    -- Everyone hears one answer: don't repeat the same list within 20 s. A changed list
    -- (new checksum) always goes out straight away.
    local sentKey = prof .. "|" .. hash
    if sentAt[sentKey] and t - sentAt[sentKey] < 20 then return end
    sentAt[sentKey] = t

    -- Pack whole entries into as few messages as fit. The first recipe of a message always
    -- names its category, so each message can be read on its own.
    local chunks, chunk, lastCat = {}, nil, nil
    local headerLen = #("R|" .. key() .. "|" .. prof .. "|" .. hash .. "|999|999|")
    for _, entry in ipairs(list) do
        local cat = entry.cat or ""
        local explicit = encodeEntry(entry, cat ~= "" and cat or "-")
        if headerLen + #explicit <= MAX_MESSAGE then
            local text = explicit
            if chunk and cat == lastCat then text = encodeEntry(entry, "") end
            if chunk and headerLen + #chunk + 1 + #text <= MAX_MESSAGE then
                chunk = chunk .. ";" .. text
            else
                if chunk then chunks[#chunks + 1] = chunk end
                chunk = explicit
            end
            lastCat = cat
        end
    end
    if chunk then chunks[#chunks + 1] = chunk end
    for i, body in ipairs(chunks) do
        send(string.format("R|%s|%s|%d|%d|%d|%s", key(), prof, hash, i, #chunks, body), true)
    end
end

local pending = {}
local function handleRecipes(who, prof, hash, seq, total, body)
    if not VALID[prof] or total < 1 or total > 60 or seq < 1 or seq > total then return end
    local id = nameId(who)
    local pkey = id .. "|" .. prof
    local p = pending[pkey]
    if not p or p.hash ~= hash or p.total ~= total then
        p = { hash = hash, total = total, chunks = {}, got = 0, at = now() }
        pending[pkey] = p
    end
    if not p.chunks[seq] then p.chunks[seq] = body; p.got = p.got + 1 end
    if p.got < p.total then return end

    pending[pkey] = nil
    local entries = {}
    for i = 1, total do
        local current = ""
        for text in (p.chunks[i] or ""):gmatch("[^;]+") do
            local entry, field = decodeEntry(text)
            if entry and #entries < 600 then
                if field == "-" then current = ""
                elseif field and field ~= "" then current = field end
                entry.cat = current
                entries[#entries + 1] = entry
            end
        end
    end
    -- The list keeps the sender's order (category order, then name).
    if #entries == 0 or listHash(entries) ~= hash then
        stats.bad = stats.bad + 1
        return
    end
    local rec = member(who, true)
    if not rec then return end
    rec.name = rec.name or who
    rec.recipes[prof] = entries
    rec.hash[prof] = hash
    rec.updated = now()
    stats.lists = stats.lists + 1
    redraw = true
end

------------------------------------------------------------------ receiving
local askedAt = {}
local function scheduleAsk(who, prof, hash)
    local id = nameId(who)
    if not id then return end
    local akey = id .. "|" .. prof .. "|" .. hash
    if askedAt[akey] and now() - askedAt[akey] < 30 then return end
    askedAt[akey] = now()
    -- Stagger so one answer (heard by everyone) usually covers all askers.
    later(0.5 + math.random() * 3.5, function()
        local rec = member(who, false)
        if rec and rec.hash[prof] == hash then return end     -- already arrived
        stats.asks = stats.asks + 1
        send(string.format("Q|%s|%s|%s", key(), who, prof))
    end)
end

local rollScheduled = false

local function handleMessage(msg, sender)
    local action, who, rest = msg:match("^([^|]+)|([^|]+)|?(.*)$")
    if not action or not who then return end

    -- Our own probe echoing back tells us the name the server uses for us.
    if action == "V" and who == key() and not isSecret(sender) then
        learnOwnName(sender)
        return
    end
    if not senderMatches(sender, who) then return end
    if nameId(who) == myId() then return end
    stats.received = stats.received + 1

    if action == "V" then
        local _, flag = rest:match("^([^|]*)|?(.*)$")
        if flag == "r" and syncReady and not rollScheduled then
            rollScheduled = true
            later(1 + math.random() * 9, function() rollScheduled = false; announce(true) end)
        end
    elseif action == "N" then
        local rec = member(who, true)
        if not rec then return end
        rec.name = who
        local keep = {}
        for name in rest:gmatch("[^,]+") do keep[name] = true end
        for i = #rec.professions, 1, -1 do
            local name = rec.professions[i].name
            if not keep[name] then
                table.remove(rec.professions, i)
                rec.recipes[name] = nil; rec.hash[name] = nil; rec.announced[name] = nil
            end
        end
        redraw = true
    elseif action == "P" then
        local prof, rank, maximum, count, hash = rest:match("^([^|]+)|(%d+)|(%d+)|(%d+)|(%d+)$")
        if not prof or not VALID[prof] then return end
        local rec = member(who, true)
        if not rec then return end
        rec.name = who
        local p = findProfession(rec, prof)
        if not p then
            p = { name = prof }
            rec.professions[#rec.professions + 1] = p
            table.sort(rec.professions, function(a, b) return a.name < b.name end)
        end
        p.rank, p.max = tonumber(rank), tonumber(maximum)
        count, hash = tonumber(count), tonumber(hash)
        rec.announced[prof] = { count = count, hash = hash }
        rec.updated = now()
        if count == 0 then
            rec.recipes[prof] = nil; rec.hash[prof] = nil
        elseif rec.hash[prof] ~= hash then
            scheduleAsk(who, prof, hash)
        end
        redraw = true
    elseif action == "Q" then
        local target, prof = rest:match("^([^|]+)|(.+)$")
        if target and prof and VALID[prof] and nameId(target) == myId() then
            queueRecipes(prof)
        end
    elseif action == "R" then
        local prof, hash, seq, total, body = rest:match("^([^|]+)|(%d+)|(%d+)|(%d+)|(.*)$")
        if prof then handleRecipes(who, prof, tonumber(hash), tonumber(seq), tonumber(total), body) end
    end
end

------------------------------------------------------------------ syncing
local function rollCall()
    send("V|" .. key() .. "|" .. PROTOCOL .. "|r")
end

-- Re-read your skills, share them, and ask the guild who else is around.
function Prof.Sync(force)
    if force then
        -- A manual sync always asks again, even for lists asked about moments ago.
        for k in pairs(askedAt) do askedAt[k] = nil end
    end
    selectGuild()
    local changed = updateOwnSkills()
    if force then scanRecipes() end
    announce(force or changed)
    rollCall()
    requestRoster()
    lastSyncAt = now()
    redraw = true
end

------------------------------------------------------------------ queries for the UI
local function onlineCount(list)
    local n = 0
    for _, c in ipairs(list) do if c.online then n = n + 1 end end
    return n
end

local function craftersFor(prof)
    local list = {}
    for id, rec in pairs(members()) do
        if isGuildMember(id) then
            local p = findProfession(rec, prof)
            if p then
                list[#list + 1] = {
                    id = id, rec = rec, name = rec.name or id,
                    rank = p.rank or 0, max = p.max or 0, online = isOnline(id),
                    recipes = rec.recipes[prof],
                }
            end
        end
    end
    table.sort(list, function(a, b)
        if a.online ~= b.online then return a.online end
        if a.rank ~= b.rank then return a.rank > b.rank end
        return a.name:lower() < b.name:lower()
    end)
    return list
end

Prof._craftersFor = craftersFor

------------------------------------------------------------------ UI
local U = {}            -- widgets
local view = "home"     -- home | crafters | recipes
local selProf, selId
local recipeFilter = ""
local crafterFilter = ""
local collapsed = {}                  -- ["member|profession|category"] = true while closed
local CRAFTER_ROW_HEIGHT = 30
local HEADER_HEIGHT, RECIPE_HEIGHT = 28, 50
local LIST_WIDTH = 520
local PLUS_ICON = "Interface\\Buttons\\UI-PlusButton-Up"
local MINUS_ICON = "Interface\\Buttons\\UI-MinusButton-Up"

local function fontString(parent, template, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
    if justify then fs:SetJustifyH(justify) end
    return fs
end

local function makeButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent, "GameMenuButtonTemplate")
    b:SetSize(w, h)
    b:SetText(text)
    return b
end

local function setEnabled(button, enabled)
    if button.SetEnabled then button:SetEnabled(enabled)
    elseif enabled then button:Enable() else button:Disable() end
end

local function colorTexture(tex, r, g, b, a)
    if tex.SetColorTexture then tex:SetColorTexture(r, g, b, a)
    else tex:SetTexture("Interface\\Buttons\\WHITE8X8"); tex:SetVertexColor(r, g, b, a) end
end

local DOT_TEXTURE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local function setDot(tex, online)
    tex:SetTexture(DOT_TEXTURE)
    if online then tex:SetVertexColor(0.25, 0.85, 0.35, 1) else tex:SetVertexColor(0.5, 0.5, 0.5, 1) end
end

local function agoText(t)
    if not t or t <= 0 then return "never" end
    local d = math.max(0, now() - t)
    if d < 60 then return "just now" end
    if d < 3600 then return math.floor(d / 60) .. " min ago" end
    if d < 86400 then return math.floor(d / 3600) .. " h ago" end
    return math.floor(d / 86400) .. " d ago"
end

local function showView(name)
    view = name
    U.home:SetShown(name == "home")
    U.crafters:SetShown(name == "crafters")
    U.recipes:SetShown(name == "recipes")
    U.syncButton:SetShown(name == "home")
    U.backButton:SetShown(name ~= "home")
end

------------------------------------------------------------ home
local function refreshHome()
    local counts = {}
    local totalMembers = 0
    for id, rec in pairs(members()) do
        if isGuildMember(id) and #rec.professions > 0 then totalMembers = totalMembers + 1 end
        if isGuildMember(id) then
            for _, p in ipairs(rec.professions) do
                local c = counts[p.name] or { n = 0, online = 0 }
                c.n = c.n + 1
                if isOnline(id) then c.online = c.online + 1 end
                counts[p.name] = c
            end
        end
    end
    for i, prof in ipairs(PROFESSIONS) do
        local b = U.profButtons[i]
        local c = counts[prof] or { n = 0, online = 0 }
        b.count:SetText(c.n == 1 and "1 crafter" or (c.n .. " crafters"))
        b.sub:SetText(c.online > 0 and (c.online .. " online") or "")
        b.icon:SetAlpha(c.n > 0 and 1 or 0.4)
        b.counts = c
    end

    local status
    if not (IsInGuild and IsInGuild()) then
        status = "You are not in a guild."
    else
        status = string.format("Last sync: %s  -  %d guildmates sharing professions", agoText(lastSyncAt), totalMembers)
        if queued() > 0 then status = status .. string.format("  -  sending (%d left)", queued()) end
    end
    U.status:SetText(status)

    local missing = {}
    local rec = mine()
    for _, p in ipairs(rec and rec.professions or {}) do
        if CRAFTABLE[p.name] and not (rec.recipes[p.name] and #rec.recipes[p.name] > 0) then
            missing[#missing + 1] = p.name
        end
    end
    if #missing > 0 then
        U.hint:SetText("Open your " .. table.concat(missing, ", ") .. " window once to share its recipes.")
    else
        U.hint:SetText("Click a profession to see who has it.")
    end
end

------------------------------------------------------------ crafters
local function getCrafterRow(i)
    local row = U.crafterRows[i]
    if row then return row end
    row = CreateFrame("Button", nil, U.crafterContent)
    row:SetSize(LIST_WIDTH, CRAFTER_ROW_HEIGHT - 2)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(row)
    colorTexture(hl, 1, 1, 1, 0.1)
    row.dot = row:CreateTexture(nil, "ARTWORK")
    row.dot:SetSize(12, 12)
    row.dot:SetPoint("LEFT", row, "LEFT", 8, 0)
    row.name = fontString(row, "GameFontNormal", "LEFT")
    row.name:SetPoint("LEFT", row, "LEFT", 32, 0)
    row.name:SetWidth(210)
    if row.name.SetWordWrap then row.name:SetWordWrap(false) end
    row.skill = fontString(row, "GameFontHighlight", "LEFT")
    row.skill:SetPoint("LEFT", row, "LEFT", 250, 0)
    row.status = fontString(row, "GameFontHighlight", "LEFT")
    row.status:SetPoint("LEFT", row, "LEFT", 340, 0)
    row.count = fontString(row, "GameFontDisableSmall", "RIGHT")
    row.count:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row:SetScript("OnClick", function(self)
        if self.data then
            local filter = (crafterFilter ~= "" and crafterFilter) or nil
            Prof._openRecipes(self.data.id, filter)
        end
    end)
    U.crafterRows[i] = row
    return row
end

local function crafterKnowsRecipe(c, filter)
    if not filter or filter == "" then return true end
    local f = filter:lower()
    for _, entry in ipairs(c.recipes or {}) do
        if entry.name and entry.name:lower():find(f, 1, true) then return true end
        for _, r in ipairs(entry.reagents or {}) do
            local n = (r.name or itemName(r.id) or ""):lower()
            if n:find(f, 1, true) then return true end
        end
    end
    return false
end

local function refreshCrafters()
    local all = craftersFor(selProf)
    local filtering = crafterFilter ~= ""
    local list = {}
    if filtering then
        for _, c in ipairs(all) do
            if crafterKnowsRecipe(c, crafterFilter) then
                list[#list + 1] = c
            end
        end
    else
        list = all
    end

    U.crafterHeaderIcon:SetTexture(ICONS[selProf])
    U.crafterHeader:SetText(selProf)
    if filtering then
        U.crafterSub:SetText(string.format("%d of %d can craft \"%s\"  -  %d online", #list, #all, crafterFilter, onlineCount(list)))
    else
        U.crafterSub:SetText(string.format("%d crafters  -  %d online", #list, onlineCount(list)))
    end

    for i, c in ipairs(list) do
        local row = getCrafterRow(i)
        row:SetPoint("TOPLEFT", U.crafterContent, "TOPLEFT", 0, -(i - 1) * CRAFTER_ROW_HEIGHT)
        row.data = c
        row:Show()
        setDot(row.dot, c.online)
        row.name:SetText(c.name)
        row.skill:SetText(string.format("%d / %d", c.rank, c.max))
        if c.max > 0 and c.rank >= c.max then row.skill:SetTextColor(1, 0.82, 0)
        else row.skill:SetTextColor(0.9, 0.9, 0.9) end
        row.status:SetText(c.online and "Online" or "Offline")
        if c.online then row.status:SetTextColor(0.35, 0.9, 0.4) else row.status:SetTextColor(0.6, 0.6, 0.6) end
        row.count:SetText(c.recipes and (#c.recipes .. " recipes") or "no recipes yet")
    end
    for i = #list + 1, #U.crafterRows do
        U.crafterRows[i].data = nil
        U.crafterRows[i]:Hide()
    end
    U.crafterContent:SetHeight(math.max(1, #list * CRAFTER_ROW_HEIGHT))

    U.empty:SetShown(#list == 0)
    if #list == 0 then
        if filtering then
            U.empty:SetText("Nobody has this recipe yet.")
        else
            U.empty:SetText("Nobody in the guild has shared " .. selProf .. " yet.\nThey need this addon and a Sync.")
        end
    end
end

------------------------------------------------------------ recipes
local function reagentText(entry)
    local parts = {}
    for _, r in ipairs(entry.reagents or {}) do
        local name = r.name or itemName(r.id)
        local icon = itemIconOf(r.id)
        local text = (icon and ("|T" .. icon .. ":12|t ") or "") .. name .. " x" .. (r.n or 1)
        parts[#parts + 1] = text
    end
    return #parts > 0 and table.concat(parts, ",  ") or "No materials listed"
end

local function entryMatches(entry, filter)
    if entry.name:lower():find(filter, 1, true) then return true end
    for _, r in ipairs(entry.reagents or {}) do
        local n = (r.name or itemName(r.id)):lower()
        if n:find(filter, 1, true) then return true end
    end
    return false
end

-- Recipes grouped by category in the order the sender listed them. Recipes with no
-- category go under "Other" (last); if nothing has a category the list is plain.
local function recipeGroups(rec, filter)
    local list = rec and rec.recipes[selProf] or {}
    local f = (filter or ""):lower()
    local anyCategory = false
    for _, e in ipairs(list) do
        if (e.cat or "") ~= "" then anyCategory = true; break end
    end
    local groups, byName, matched = {}, {}, 0
    for _, e in ipairs(list) do
        if f == "" or entryMatches(e, f) then
            matched = matched + 1
            local cat = e.cat or ""
            if cat == "" and anyCategory then cat = "Other" end
            local g = byName[cat]
            if not g then
                g = { name = cat, items = {} }
                byName[cat] = g
                groups[#groups + 1] = g
            end
            g.items[#g.items + 1] = e
        end
    end
    if anyCategory and byName.Other then
        for i, g in ipairs(groups) do
            if g == byName.Other then table.remove(groups, i); break end
        end
        groups[#groups + 1] = byName.Other
    end
    return groups, matched, #list
end

local function getHeaderRow(i)
    local row = U.recipeHeaders[i]
    if row then return row end
    row = CreateFrame("Button", nil, U.recipeContent)
    row:SetSize(LIST_WIDTH, HEADER_HEIGHT - 2)
    row.isHeader = true
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(row)
    colorTexture(bg, 0.2, 0.15, 0.06, 0.95)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(row)
    colorTexture(hl, 1, 1, 1, 0.08)
    row.toggle = row:CreateTexture(nil, "ARTWORK")
    row.toggle:SetSize(16, 16)
    row.toggle:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row.label = fontString(row, "GameFontNormal", "LEFT")
    row.label:SetPoint("LEFT", row, "LEFT", 10, 0)
    row.count = fontString(row, "GameFontDisableSmall", "RIGHT")
    row.count:SetPoint("RIGHT", row.toggle, "LEFT", -6, 0)
    row:SetScript("OnClick", function(self)
        if self.key then
            collapsed[self.key] = (not collapsed[self.key]) or nil
            Prof.Refresh()
        end
    end)
    U.recipeHeaders[i] = row
    return row
end

local function itemLinkOf(id)
    if not id then return nil end
    if GetItemInfoFn then
        local name, link = GetItemInfoFn(id)
        if type(link) == "string" and link ~= "" and not isSecret(link) then return link end
    end
    -- Not cached yet; request so a later hover can use the full tooltip / dress-up.
    if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
    return "item:" .. tostring(id)
end

local function showRecipeTooltip(self)
    local entry = self.entry
    if not entry or not GameTooltip then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    local shown = false
    -- Prefer the crafted item tooltip (matches the profession window).
    -- Using SetHyperlink enables the default Ctrl magnifying-glass / dress-up cursor.
    if entry.itemID then
        local link = itemLinkOf(entry.itemID)
        if link and GameTooltip.SetHyperlink then
            GameTooltip:SetHyperlink(link)
            shown = true
        elseif GameTooltip.SetItemByID then
            GameTooltip:SetItemByID(entry.itemID)
            shown = true
        end
    end
    -- Fall back to spell / recipe ID
    if not shown and entry.id then
        if GameTooltip.SetSpellByID then
            GameTooltip:SetSpellByID(entry.id)
            shown = true
        elseif GetSpellLink then
            local link = GetSpellLink(entry.id)
            if link then GameTooltip:SetHyperlink(link); shown = true end
        end
    end
    if not shown then
        GameTooltip:SetText(entry.name or "Recipe")
        for _, r in ipairs(entry.reagents or {}) do
            local n = r.name or itemName(r.id)
            GameTooltip:AddLine(string.format("%s x%d", n, r.n or 1), 1, 1, 1)
        end
    end
    GameTooltip:Show()
end

local function onRecipeClick(self, button)
    if button ~= "LeftButton" then return end
    local entry = self.entry
    if not entry or not entry.itemID then return end
    local link = itemLinkOf(entry.itemID)
    if not link then return end
    -- Ctrl+click (and other modified clicks) — dress-up, chat link, etc.
    if HandleModifiedItemClick then
        HandleModifiedItemClick(link)
    elseif IsControlKeyDown and IsControlKeyDown() and DressUpItemLink then
        DressUpItemLink(link)
    elseif IsShiftKeyDown and IsShiftKeyDown() and ChatEdit_InsertLink then
        ChatEdit_InsertLink(link)
    end
end

local function getRecipeRow(i)
    local row = U.recipeRows[i]
    if row then return row end
    row = CreateFrame("Frame", nil, U.recipeContent)
    row:SetSize(LIST_WIDTH - 14, RECIPE_HEIGHT - 2)
    row:EnableMouse(true)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(34, 34)
    row.icon:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.name = fontString(row, "GameFontNormal", "LEFT")
    row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 46, -3)
    row.name:SetWidth(LIST_WIDTH - 70)
    if row.name.SetWordWrap then row.name:SetWordWrap(false) end
    row.mats = fontString(row, "GameFontHighlightSmall", "LEFT")
    row.mats:SetPoint("TOPLEFT", row, "TOPLEFT", 46, -19)
    row.mats:SetSize(LIST_WIDTH - 70, 26)
    if row.mats.SetJustifyV then row.mats:SetJustifyV("TOP") end
    row:SetScript("OnEnter", showRecipeTooltip)
    row:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    row:SetScript("OnMouseUp", onRecipeClick)
    U.recipeRows[i] = row
    return row
end

local function refreshRecipes()
    local rec = members()[selId]
    if not rec then showView("crafters"); return end
    local p = findProfession(rec, selProf)
    local online = isOnline(selId)
    U.recipeHeaderIcon:SetTexture(ICONS[selProf])
    U.recipeHeader:SetText((rec.name or selId))
    U.recipeSub:SetText(string.format("%s  %d / %d  -  %s", selProf, p and p.rank or 0, p and p.max or 0, online and "Online" or "Offline"))

    local filtering = recipeFilter ~= ""
    local groups, matched, total = recipeGroups(rec, recipeFilter)
    local content = U.recipeContent
    local y, headerIndex, rowIndex = 0, 0, 0

    for _, g in ipairs(groups) do
        local key = selId .. "|" .. selProf .. "|" .. g.name
        local closed = (not filtering) and collapsed[key] or false
        if g.name ~= "" then
            headerIndex = headerIndex + 1
            local h = getHeaderRow(headerIndex)
            h:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
            h.key = key
            h.closed = closed and true or false
            h.label:SetText(g.name)
            h.count:SetText("(" .. #g.items .. ")")
            h.toggle:SetTexture(closed and PLUS_ICON or MINUS_ICON)
            h:Show()
            y = y + HEADER_HEIGHT
        end
        if not closed then
            for _, entry in ipairs(g.items) do
                rowIndex = rowIndex + 1
                local row = getRecipeRow(rowIndex)
                row:SetPoint("TOPLEFT", content, "TOPLEFT", g.name ~= "" and 14 or 0, -y)
                row.entry = entry
                local tex = recipeIconOf(entry)
                row.icon:SetTexture(tex or "Interface\\Icons\\INV_Misc_QuestionMark")
                row.name:SetText(entry.name)
                row.mats:SetText(reagentText(entry))
                row:Show()
                y = y + RECIPE_HEIGHT
            end
        end
    end
    for i = headerIndex + 1, #U.recipeHeaders do U.recipeHeaders[i]:Hide() end
    for i = rowIndex + 1, #U.recipeRows do
        U.recipeRows[i].entry = nil
        U.recipeRows[i]:Hide()
    end
    content:SetHeight(math.max(1, y))

    local categories = 0
    for _, g in ipairs(groups) do if g.name ~= "" then categories = categories + 1 end end
    if filtering then
        U.recipeCount:SetText(string.format("%d of %d recipes", matched, total))
    elseif categories > 0 then
        U.recipeCount:SetText(string.format("%d recipes in %d categories", total, categories))
    else
        U.recipeCount:SetText(string.format("%d recipes", total))
    end

    if total == 0 then
        U.recipeEmpty:SetText((rec.name or "This player") .. " hasn't shared their " .. selProf
            .. " recipes yet.\nThey need to open their " .. selProf .. " window once.")
        U.recipeEmpty:Show()
    elseif matched == 0 then
        U.recipeEmpty:SetText("No recipes match your search.")
        U.recipeEmpty:Show()
    else
        U.recipeEmpty:Hide()
    end
end

local function setAllCollapsed(value)
    local rec = members()[selId]
    if not rec then return end
    for _, g in ipairs((recipeGroups(rec, ""))) do
        if g.name ~= "" then collapsed[selId .. "|" .. selProf .. "|" .. g.name] = value or nil end
    end
    U.recipeScroll:SetVerticalScroll(0)
    refreshRecipes()
end

------------------------------------------------------------ navigation
local function panelVisible()
    if not U.panel then return false end
    if U.panel.IsVisible then return U.panel:IsVisible() and true or false end
    return U.panel:IsShown() and true or false
end

function Prof.Refresh()
    if not panelVisible() then return end
    if view == "home" then refreshHome()
    elseif view == "crafters" then refreshCrafters()
    elseif view == "recipes" then refreshRecipes() end
end

local function openCrafters(prof)
    selProf = prof
    crafterFilter = ""
    if U.crafterSearchBox then U.crafterSearchBox:SetText("") end
    showView("crafters")
    U.crafterScroll:SetVerticalScroll(0)
    Prof.Refresh()
end

local function openRecipes(id, prefillFilter)
    selId = id
    recipeFilter = prefillFilter or ""
    if U.searchBox then U.searchBox:SetText(recipeFilter) end
    showView("recipes")
    U.recipeScroll:SetVerticalScroll(0)
    Prof.Refresh()
end
Prof._openRecipes = openRecipes

local function goBack()
    if view == "recipes" then showView("crafters")
    elseif view == "crafters" then showView("home") end
    Prof.Refresh()
end

------------------------------------------------------------ construction
local function build(parent)
    local panel = CreateFrame("Frame", nil, parent)
    panel:SetAllPoints(parent)
    panel:SetFrameLevel(parent:GetFrameLevel() + 5)
    panel:Hide()
    U.panel = panel

    -- Top-left button slot (same place as "Disabled Emotes").
    U.syncButton = makeButton(panel, "Sync", 90, 24)
    U.syncButton:SetPoint("TOPLEFT", parent, "TOPLEFT", 24, -14)
    U.syncButton:SetScript("OnClick", function()
        Prof.Sync(true)
        print("|cff00ccffGSC Professions:|r sync started - sharing your professions and asking the guild for theirs.")
        Prof.Refresh()
    end)
    U.syncButton:SetScript("OnEnter", function(self)
        if GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("Sync professions")
            GameTooltip:AddLine("Re-reads your skills and recipes, shares them with the guild and asks guildmates for theirs.", 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    U.syncButton:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

    U.backButton = makeButton(panel, "Back", 90, 24)
    U.backButton:SetPoint("TOPLEFT", parent, "TOPLEFT", 24, -14)
    U.backButton:SetScript("OnClick", goBack)

    -------------------------------------------------- home view
    local home = CreateFrame("Frame", nil, panel)
    home:SetAllPoints(panel)
    U.home = home

    U.status = fontString(home, "GameFontHighlightSmall", "CENTER")
    U.status:SetPoint("TOP", parent, "TOP", 0, -52)
    U.status:SetWidth(540)

    U.profButtons = {}
    for i, prof in ipairs(PROFESSIONS) do
        local col = (i - 1) % 4
        local r = math.floor((i - 1) / 4)
        -- Center the shorter bottom row under the top row of 4 (upside-down pyramid look)
        local xOff = (r == 1) and 68 or 0
        local b = CreateFrame("Button", nil, home)
        b:SetSize(126, 140)
        -- Moved down toward middle of the window
        b:SetPoint("TOPLEFT", parent, "TOPLEFT", 26 + col * 136 + xOff, -120 - r * 150)
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetSize(64, 64)
        b.icon:SetPoint("TOP", b, "TOP", 0, -6)
        b.icon:SetTexture(ICONS[prof])
        local hl = b:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints(b)
        colorTexture(hl, 1, 1, 1, 0.1)
        b.name = fontString(b, "GameFontNormal", "CENTER")
        b.name:SetPoint("TOP", b, "TOP", 0, -76)
        b.name:SetText(prof)
        b.count = fontString(b, "GameFontHighlightSmall", "CENTER")
        b.count:SetPoint("TOP", b, "TOP", 0, -96)
        b.sub = fontString(b, "GameFontDisableSmall", "CENTER")
        b.sub:SetPoint("TOP", b, "TOP", 0, -110)
        b.prof = prof
        b:SetScript("OnClick", function() openCrafters(prof) end)
        b:SetScript("OnEnter", function(self)
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText(prof)
                local c = self.counts or { n = 0, online = 0 }
                GameTooltip:AddLine(string.format("%d crafters, %d online", c.n, c.online), 1, 1, 1)
                GameTooltip:Show()
            end
        end)
        b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
        U.profButtons[i] = b
    end

    U.hint = fontString(home, "GameFontDisableSmall", "CENTER")
    U.hint:SetPoint("BOTTOM", parent, "BOTTOM", 0, 20)
    U.hint:SetWidth(540)

    -------------------------------------------------- crafters view
    local crafters = CreateFrame("Frame", nil, panel)
    crafters:SetAllPoints(panel)
    U.crafters = crafters

    U.crafterHeaderIcon = crafters:CreateTexture(nil, "ARTWORK")
    U.crafterHeaderIcon:SetSize(30, 30)
    U.crafterHeaderIcon:SetPoint("TOPLEFT", parent, "TOPLEFT", 26, -48)
    U.crafterHeader = fontString(crafters, "GameFontNormalLarge", "LEFT")
    U.crafterHeader:SetPoint("TOPLEFT", parent, "TOPLEFT", 64, -48)
    U.crafterSub = fontString(crafters, "GameFontHighlightSmall", "LEFT")
    U.crafterSub:SetPoint("TOPLEFT", parent, "TOPLEFT", 64, -68)

    -- Search for a specific recipe / item among crafters of this profession
    local crafterSearchLabel = fontString(crafters, "GameFontNormalSmall", "LEFT")
    crafterSearchLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", 300, -54)
    crafterSearchLabel:SetText("Find item:")
    U.crafterSearchBox = CreateFrame("EditBox", nil, crafters, "InputBoxTemplate")
    U.crafterSearchBox:SetSize(160, 20)
    U.crafterSearchBox:SetPoint("LEFT", crafterSearchLabel, "RIGHT", 8, 0)
    U.crafterSearchBox:SetAutoFocus(false)
    U.crafterSearchBox:SetMaxLetters(40)
    U.crafterSearchBox:SetScript("OnTextChanged", function(self)
        crafterFilter = self:GetText() or ""
        if U.crafterScroll then U.crafterScroll:SetVerticalScroll(0) end
        Prof.Refresh()
    end)
    U.crafterSearchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    U.crafterSearchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

    local colName = fontString(crafters, "GameFontNormalSmall", "LEFT")
    colName:SetPoint("TOPLEFT", parent, "TOPLEFT", 52, -92)
    colName:SetText("Name")
    local colSkill = fontString(crafters, "GameFontNormalSmall", "LEFT")
    colSkill:SetPoint("TOPLEFT", parent, "TOPLEFT", 270, -92)
    colSkill:SetText("Skill")
    local colStatus = fontString(crafters, "GameFontNormalSmall", "LEFT")
    colStatus:SetPoint("TOPLEFT", parent, "TOPLEFT", 360, -92)
    colStatus:SetText("Status")

    U.crafterScroll = CreateFrame("ScrollFrame", "GSCTwitchEmotesCrafterScroll", crafters, "UIPanelScrollFrameTemplate")
    U.crafterScroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 20, -108)
    U.crafterScroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -38, 16)
    U.crafterContent = CreateFrame("Frame", nil, U.crafterScroll)
    U.crafterContent:SetSize(LIST_WIDTH, 10)
    U.crafterScroll:SetScrollChild(U.crafterContent)
    U.crafterRows = {}

    U.empty = fontString(crafters, "GameFontDisable", "CENTER")
    U.empty:SetPoint("TOP", parent, "TOP", 0, -200)
    U.empty:SetWidth(440)

    -------------------------------------------------- recipes view
    local recipes = CreateFrame("Frame", nil, panel)
    recipes:SetAllPoints(panel)
    U.recipes = recipes

    U.recipeHeaderIcon = recipes:CreateTexture(nil, "ARTWORK")
    U.recipeHeaderIcon:SetSize(30, 30)
    U.recipeHeaderIcon:SetPoint("TOPLEFT", parent, "TOPLEFT", 26, -48)
    U.recipeHeader = fontString(recipes, "GameFontNormalLarge", "LEFT")
    U.recipeHeader:SetPoint("TOPLEFT", parent, "TOPLEFT", 64, -48)
    U.recipeSub = fontString(recipes, "GameFontHighlightSmall", "LEFT")
    U.recipeSub:SetPoint("TOPLEFT", parent, "TOPLEFT", 64, -68)

    local searchLabel = fontString(recipes, "GameFontNormalSmall", "LEFT")
    searchLabel:SetPoint("TOPLEFT", parent, "TOPLEFT", 330, -54)
    searchLabel:SetText("Search:")
    U.searchBox = CreateFrame("EditBox", nil, recipes, "InputBoxTemplate")
    U.searchBox:SetSize(130, 20)
    U.searchBox:SetPoint("LEFT", searchLabel, "RIGHT", 8, 0)
    U.searchBox:SetAutoFocus(false)
    U.searchBox:SetMaxLetters(40)
    U.searchBox:SetScript("OnTextChanged", function(self)
        recipeFilter = self:GetText() or ""
        if U.recipeScroll then U.recipeScroll:SetVerticalScroll(0) end
        Prof.Refresh()
    end)
    U.searchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    U.searchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

    U.recipeCount = fontString(recipes, "GameFontDisableSmall", "LEFT")
    U.recipeCount:SetPoint("TOPLEFT", parent, "TOPLEFT", 26, -88)
    U.recipeCount:SetWidth(280)

    U.collapseAll = makeButton(recipes, "Collapse all", 86, 20)
    U.collapseAll:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -24, -84)
    U.collapseAll:SetScript("OnClick", function() setAllCollapsed(true) end)
    U.expandAll = makeButton(recipes, "Expand all", 86, 20)
    U.expandAll:SetPoint("RIGHT", U.collapseAll, "LEFT", -6, 0)
    U.expandAll:SetScript("OnClick", function() setAllCollapsed(false) end)

    U.recipeScroll = CreateFrame("ScrollFrame", "GSCTwitchEmotesRecipeScroll", recipes, "UIPanelScrollFrameTemplate")
    U.recipeScroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 20, -112)
    U.recipeScroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -38, 16)
    U.recipeContent = CreateFrame("Frame", nil, U.recipeScroll)
    U.recipeContent:SetSize(LIST_WIDTH, 10)
    U.recipeScroll:SetScrollChild(U.recipeContent)
    U.recipeHeaders, U.recipeRows = {}, {}

    U.recipeEmpty = fontString(recipes, "GameFontDisable", "CENTER")
    U.recipeEmpty:SetPoint("TOP", parent, "TOP", 0, -220)
    U.recipeEmpty:SetWidth(440)

    panel:SetScript("OnShow", function()
        requestRoster()
        Prof.Refresh()
    end)
    showView("home")
end

-- Called by the emote window when the Professions tab is selected.
function Prof.Show(parent)
    if not parent then return end
    if not U.panel then build(parent) end
    refreshRoster()        -- who is online, straight from the game's roster
    showView("home")
    U.panel:Show()
    Prof.Refresh()
end

function Prof.Hide()
    if U.panel then U.panel:Hide() end
end

function Prof.IsShown()
    return panelVisible()
end

------------------------------------------------------------------ events
local frame = CreateFrame("Frame")
Prof.frame = frame

local EVENTS = {
    "ADDON_LOADED", "PLAYER_LOGIN", "CHAT_MSG_ADDON", "SKILL_LINES_CHANGED",
    "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED",
    "CRAFT_SHOW", "CRAFT_UPDATE", "GUILD_ROSTER_UPDATE", "PLAYER_GUILD_UPDATE",
    "GET_ITEM_INFO_RECEIVED", "ITEM_DATA_LOAD_RESULT",
}
-- Each client lacks some of these events, and registering an unknown one throws.
for _, event in ipairs(EVENTS) do pcall(frame.RegisterEvent, frame, event) end

frame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        if select(1, ...) == addonName then root() end
    elseif event == "PLAYER_LOGIN" then
        -- Also fires after /reload, so this is the login and /reload sync.
        root()
        selectGuild()
        local register = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
        if register then Prof.prefixResult = register(PREFIX) end
        requestRoster()
        -- Probe first so our name matches what guildmates see before the real sync goes out.
        later(2, function() send("V|" .. key() .. "|" .. PROTOCOL) end)
        later(5, function()
            syncReady = true
            Prof.Sync(false)
        end)
    elseif event == "CHAT_MSG_ADDON" then
        local prefix, msg, channel, sender = ...
        if prefix == PREFIX and channel == "GUILD" and type(msg) == "string" and not isSecret(msg) then
            selectGuild()
            handleMessage(msg, sender)
        end
    elseif event == "SKILL_LINES_CHANGED" then
        if updateOwnSkills() then announce(false); redraw = true end
    elseif event == "PLAYER_GUILD_UPDATE" then
        if selectGuild() and syncReady then Prof.Sync(false) end
        requestRoster()
    elseif event == "GUILD_ROSTER_UPDATE" then
        refreshRoster()
        selectGuild()
        pruneFormerMembers()
        redraw = true
    elseif event == "GET_ITEM_INFO_RECEIVED" or event == "ITEM_DATA_LOAD_RESULT" then
        redraw = true
    else
        -- A profession window: scan it now, and again once Forever has loaded its recipes.
        if not scanScheduled then scanScheduled = true; later(0.3, scanRecipes) end
        if event == "TRADE_SKILL_SHOW" then later(2, scanRecipes); later(5, scanRecipes) end
    end
end)

local sinceRedraw, sinceRoster, sinceCleanup = 0, 0, 0
frame:SetScript("OnUpdate", function(_, elapsed)
    drain(elapsed)
    if announceDue and now() >= announceDue then announce(false) end

    sinceRedraw = sinceRedraw + elapsed
    if redraw and sinceRedraw >= 0.3 then
        redraw = false
        sinceRedraw = 0
        Prof.Refresh()
    end

    sinceRoster = sinceRoster + elapsed
    if sinceRoster >= 60 then
        sinceRoster = 0
        requestRoster()
        if Prof.IsShown() then redraw = true end    -- keeps "x min ago" and online status current
    end

    sinceCleanup = sinceCleanup + elapsed
    if sinceCleanup >= 30 then
        sinceCleanup = 0
        local t = now()
        for k, p in pairs(pending) do if t - p.at > 120 then pending[k] = nil end end
    end
end)

------------------------------------------------------------------ commands
function Prof.Status()
    local rec = mine()
    print("|cff00ccffGSC Professions:|r")
    print("  you: " .. tostring(key()) .. "  guild: " .. tostring(guildName()) .. "  prefix registered: " .. tostring(Prof.prefixResult))
    local names = {}
    for _, p in ipairs(rec and rec.professions or {}) do
        local n = rec.recipes[p.name]
        local seen, categories = {}, 0
        for _, e in ipairs(n or {}) do
            if (e.cat or "") ~= "" and not seen[e.cat] then seen[e.cat] = true; categories = categories + 1 end
        end
        names[#names + 1] = string.format("%s %d/%d (%s recipes, %d categories)", p.name, p.rank, p.max, n and #n or "no", categories)
    end
    print("  your professions: " .. (#names > 0 and table.concat(names, "; ") or "none found"))
    local count = 0
    for _ in pairs(members()) do count = count + 1 end
    print(string.format("  guildmates saved: %d  sent: %d  received: %d  lists: %d  asks: %d  bad: %d  queued: %d",
        count, stats.sent, stats.received, stats.lists, stats.asks, stats.bad, queued()))
end

function Prof.Command(arg)
    arg = (arg or ""):lower()
    if arg == "sync" then
        Prof.Sync(true)
        print("|cff00ccffGSC Professions:|r sync started.")
    elseif arg == "status" then
        Prof.Status()
    elseif arg == "clear" then
        if db then
            local me = myId()
            local keep = db[me]
            for id in pairs(db) do db[id] = nil end
            if keep then db[me] = keep end
        end
        for k in pairs(askedAt) do askedAt[k] = nil end
        redraw = true
        Prof.Sync(true)
        print("|cff00ccffGSC Professions:|r forgot guildmates' data and asked the guild again.")
    end
end

-- Test hooks (used by the simulation, harmless in game).
Prof._internal = {
    listHash = listHash, handleMessage = handleMessage, queueRecipes = queueRecipes,
    scanRecipes = scanRecipes, mine = mine, members = members, nameId = nameId,
    refreshRoster = refreshRoster, key = key, announce = announce,
}
