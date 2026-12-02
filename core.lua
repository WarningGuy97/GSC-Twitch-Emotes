-- GSC Twitch Emotes - standalone core
-- Provides chat message replacement and animation without requiring TwitchEmotesV2.

local addonName = ...
local ns = select(2, ...)

-- Public-ish tables other files can read
GSC_emoticons = GSC_emoticons or {}          -- name -> id (usually same as name)
GSC_defaultpack = GSC_defaultpack or {}      -- id -> "path:h:w" or "path:size"
GSCTwitchEmotes_animation_metadata = GSCTwitchEmotes_animation_metadata or {}

local issecretvalue = issecretvalue or function() return false end
local canaccessvalue = canaccessvalue or function() return true end

-- Time base for animation (mirrors TwitchEmotesAnimator)
local GSC_T = 0
local GSC_TimeSinceLastUpdate = 0
local UPDATE_INTERVAL = 0.033

local OWN_PATH_PREFIX = "Interface\\AddOns\\GSCTwitchEmotes\\"
local OWN_TAG_PATTERN = "(|TInterface\\AddOns\\GSCTwitchEmotes\\.-|t)"
local OWN_PATH_PATTERN = "|T(Interface\\AddOns\\GSCTwitchEmotes\\[^|]-%.tga)([^|]*)|t"

-- Settings used only when TwitchEmotes is not present
local GSC_ChatSettings = {
    CHAT_MSG_SAY = true,
    CHAT_MSG_YELL = true,
    CHAT_MSG_WHISPER = true,
    CHAT_MSG_WHISPER_INFORM = true,
    CHAT_MSG_GUILD = true,
    CHAT_MSG_OFFICER = true,
    CHAT_MSG_PARTY = true,
    CHAT_MSG_PARTY_LEADER = true,
    CHAT_MSG_PARTY_GUIDE = true,
    CHAT_MSG_RAID = true,
    CHAT_MSG_RAID_LEADER = true,
    CHAT_MSG_RAID_WARNING = true,
    CHAT_MSG_INSTANCE_CHAT = true,
    CHAT_MSG_INSTANCE_CHAT_LEADER = true,
    CHAT_MSG_CHANNEL = true,
    CHAT_MSG_BN_WHISPER = true,
    CHAT_MSG_BN_WHISPER_INFORM = true,
    CHAT_MSG_BN_CONVERSATION = true,
    ENABLE_ANIMATEDEMOTES = true,
    LARGEEMOTES = false,
}

local chatFiltersInstalled = false
local animatorFrame = nil
local standaloneMode = false  -- true when TwitchEmotes is not loaded

local function SafeCall(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if ok then return a, b, c, d end
    return nil
end

-- ---------------------------------------------------------------------------
-- Animation helpers (self-contained copies of the Twitch helpers we need)
-- ---------------------------------------------------------------------------

function GSC_GetCurrentFrameNum(animdata)
    if not animdata or not animdata.nFrames then return 0 end
    local n = animdata.nFrames
    local fr = animdata.framerate or 18
    if animdata.pingpong then
        local v = math.floor((GSC_T * fr) % ((n * 2) - 1))
        if v > n then
            v = n - (v % n)
        end
        return v
    end
    return math.floor((GSC_T * fr) % n)
end

function GSC_BuildEmoteFrameString(imagepath, animdata, framenum)
    local top = framenum * animdata.frameHeight
    local bottom = top + animdata.frameHeight
    return "|T" .. imagepath .. ":" .. animdata.frameWidth .. ":" ..
        animdata.frameHeight .. ":0:0:" .. animdata.imageWidth ..
        ":" .. animdata.imageHeight .. ":0:" ..
        animdata.frameWidth .. ":" .. top .. ":" .. bottom .. "|t"
end

function GSC_BuildEmoteFrameStringWithDimensions(imagepath, animdata, framenum, framewidth, frameheight)
    local top = framenum * animdata.frameHeight
    local bottom = top + animdata.frameHeight
    return "|T" .. imagepath .. ":" .. framewidth .. ":" ..
        frameheight .. ":0:0:" .. animdata.imageWidth .. ":" ..
        animdata.imageHeight .. ":0:" .. animdata.frameWidth ..
        ":" .. top .. ":" .. bottom .. "|t"
end

-- ---------------------------------------------------------------------------
-- Message replacement (standalone)
-- ---------------------------------------------------------------------------

local function BuildReplacement(id)
    local path_and_size = GSC_defaultpack[id]
    if not path_and_size then return nil end

    local path = string.match(path_and_size, "(.*%.tga)")
    local size = string.match(path_and_size, ":(.*)") or "28:28"
    if not path then return nil end

    local out
    local animdata = GSCTwitchEmotes_animation_metadata[path]
    if animdata and animdata.nFrames then
        local framenum = animdata.previewFrame or 0
        local displayH, displayW = 28, 28
        if GSC_ChatSettings.LARGEEMOTES then
            displayH, displayW = 64, 64
        end
        if animdata.aspect and math.abs(animdata.aspect - 1) > 0.03 then
            displayW = math.floor(displayH * animdata.aspect + 0.5)
        end
        out = GSC_BuildEmoteFrameStringWithDimensions(
            path, animdata, framenum, displayH, displayW
        )
    else
        -- Static emote
        if not GSC_ChatSettings.LARGEEMOTES then
            if size == "LARGE" or size == "XLARGE" or size == "XXLARGE" then
                path_and_size = path .. ":28:28"
            end
        else
            if size == "28:28" or not size then
                path_and_size = path .. ":64:64"
            end
        end
        out = "|T" .. path_and_size .. "|t"
    end

    return "|Hgscemote:" .. id .. "|h" .. out .. "|h"
end

local function InsertEmoticons(msg)
    if type(msg) ~= "string" or msg == "" then return msg end
    if issecretvalue(msg) then return msg end

    -- Match TwitchEmotes delimiters so behaviour is consistent
    local delimiters = "%s,'<>?-%.!"
    local parts = {}
    local last = 1
    local changed = false

    -- Walk the string, splitting on delimiters while preserving them
    for i = 1, #msg do
        local c = msg:sub(i, i)
        if c:match("[" .. delimiters .. "]") then
            if i > last then
                local word = msg:sub(last, i - 1)
                local id = GSC_emoticons[word]
                if id then
                    local rep = BuildReplacement(id)
                    if rep then
                        parts[#parts + 1] = rep
                        changed = true
                    else
                        parts[#parts + 1] = word
                    end
                else
                    parts[#parts + 1] = word
                end
            end
            parts[#parts + 1] = c
            last = i + 1
        end
    end

    if last <= #msg then
        local word = msg:sub(last)
        local id = GSC_emoticons[word]
        if id then
            local rep = BuildReplacement(id)
            if rep then
                parts[#parts + 1] = rep
                changed = true
            else
                parts[#parts + 1] = word
            end
        else
            parts[#parts + 1] = word
        end
    end

    if not changed then return msg end
    return table.concat(parts)
end

local function MessageFilter(self, event, message, ...)
    if type(message) ~= "string" then return false, message, ... end
    if not GSC_ChatSettings[event] then return false, message, ... end

    local newMsg = InsertEmoticons(message)
    if newMsg ~= message then
        return false, newMsg, ...
    end
    return false, message, ...
end

local CHAT_EVENTS = {
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
    "CHAT_MSG_WHISPER",
    "CHAT_MSG_WHISPER_INFORM",
    "CHAT_MSG_GUILD",
    "CHAT_MSG_OFFICER",
    "CHAT_MSG_PARTY",
    "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_PARTY_GUIDE",
    "CHAT_MSG_RAID",
    "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_RAID_WARNING",
    "CHAT_MSG_INSTANCE_CHAT",
    "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_CHANNEL",
    "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_BN_WHISPER_INFORM",
    "CHAT_MSG_BN_CONVERSATION",
}

function GSC_InstallChatFilters()
    if chatFiltersInstalled then return end
    for _, event in ipairs(CHAT_EVENTS) do
        ChatFrame_AddMessageEventFilter(event, MessageFilter)
    end
    chatFiltersInstalled = true
end

-- ---------------------------------------------------------------------------
-- Hyperlink hover tooltip (show emote name on mouseover)
-- ---------------------------------------------------------------------------

local hyperlinkHandlersInstalled = false
local hookedChatFrames = {}
GSC_HoverMessageInfo = nil
GSC_HoverEmoteName = nil

local hoverX, hoverY = nil, nil
local hoverWidth, hoverHeight = 28, 28
local hoverTooltipElapsed = 0
local HOVER_TOOLTIP_INTERVAL = 0.05
local HOVER_PADDING = 4

local function GetGSCEmoteDisplaySize(name)
    local pathAndSize = type(GSC_defaultpack) == "table" and GSC_defaultpack[name]
    if type(pathAndSize) ~= "string" then return 28, 28 end
    local path = pathAndSize:match("(.*%.tga)")
    local animdata = path and GSCTwitchEmotes_animation_metadata and GSCTwitchEmotes_animation_metadata[path]
    if animdata and animdata.nFrames then
        local h = 28
        local aspect = tonumber(animdata.aspect)
        if not aspect then
            local fw = tonumber(animdata.frameWidth) or 32
            local fh = tonumber(animdata.frameHeight) or 32
            aspect = (fh > 0) and (fw / fh) or 1
        end
        local w = math.floor(h * aspect + 0.5)
        return w, h
    end
    local h, w = pathAndSize:match(":(%d+):(%d+)")
    return tonumber(w) or 28, tonumber(h) or 28
end

local function GSC_ShowHoverTooltip()
    if not GSC_HoverEmoteName then return end
    GameTooltip:SetOwner(UIParent, "ANCHOR_CURSOR_RIGHT")
    GameTooltip:SetText(GSC_HoverEmoteName, 1, 0.82, 0)
    GameTooltip:Show()
end

local function GSC_ClearHover()
    if not GSC_HoverEmoteName then return end
    GSC_HoverEmoteName = nil
    GSC_HoverMessageInfo = nil
    hoverX, hoverY = nil, nil
    hoverWidth, hoverHeight = 28, 28
    hoverTooltipElapsed = 0
    if GameTooltip:IsOwned(UIParent) then
        GameTooltip:Hide()
    end
end

local function GSC_OnHyperlinkEnter(frame, link, _, fontstring, ...)
    if type(link) ~= "string" or issecretvalue(link) then return end
    local linkType, linkContent = link:match("^([^:]+):(.+)")
    if linkType ~= "gscemote" or not linkContent then return end

    GSC_HoverMessageInfo = fontstring and fontstring.messageInfo or nil
    GSC_HoverEmoteName = linkContent
    hoverX, hoverY = GetCursorPosition()
    hoverWidth, hoverHeight = GetGSCEmoteDisplaySize(linkContent)
    hoverTooltipElapsed = 0
    GSC_ShowHoverTooltip()
end

function GSC_RefreshHoverTooltip(fontstring)
    if not GSC_HoverEmoteName then return end
    if not GSC_HoverMessageInfo or fontstring.messageInfo ~= GSC_HoverMessageInfo then return end
    if not GameTooltip:IsShown() then
        GSC_ShowHoverTooltip()
    end
end

function GSC_TrackHoverTooltip(elapsed)
    if not GSC_HoverEmoteName then return end
    hoverTooltipElapsed = hoverTooltipElapsed + (elapsed or 0)
    if hoverTooltipElapsed < HOVER_TOOLTIP_INTERVAL then return end
    hoverTooltipElapsed = 0

    local x, y = GetCursorPosition()
    if not hoverX or not hoverY then
        GSC_ClearHover()
        return
    end

    local scale = (UIParent and UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1
    local dx = math.abs(x - hoverX)
    local dy = math.abs(y - hoverY)
    local maxX = (hoverWidth + HOVER_PADDING) * scale
    local maxY = (hoverHeight + HOVER_PADDING) * scale
    if dx > maxX or dy > maxY then
        GSC_ClearHover()
        return
    end

    if not GameTooltip:IsShown() then
        GSC_ShowHoverTooltip()
    end
end

local function HookChatFrame(frame)
    if not frame or hookedChatFrames[frame] then return end
    if frame.IsForbidden and frame:IsForbidden() then return end
    if type(frame.HookScript) ~= "function" then return end

    hookedChatFrames[frame] = true
    frame:HookScript("OnHyperlinkEnter", GSC_OnHyperlinkEnter)
end

local function HookAllChatFrames()
    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        HookChatFrame(_G["ChatFrame" .. i])
    end
    if CHAT_FRAMES then
        for _, name in pairs(CHAT_FRAMES) do
            HookChatFrame(_G[name])
        end
    end
end

function GSC_InstallHyperlinkHandlers()
    if hyperlinkHandlersInstalled then return end
    hyperlinkHandlersInstalled = true

    HookAllChatFrames()

    -- Hook temporary chat windows created later
    if type(hooksecurefunc) == "function" and type(FCF_OpenTemporaryWindow) == "function" then
        hooksecurefunc("FCF_OpenTemporaryWindow", function()
            HookAllChatFrames()
        end)
    end

    -- Prevent clicking gscemote links from opening ItemRefTooltip; allow modified clicks.
    if LinkUtil and type(LinkUtil.RegisterLinkHandler) == "function" and LinkProcessorResponse then
        local registered = LinkUtil.IsLinkHandlerRegistered and LinkUtil.IsLinkHandlerRegistered("gscemote")
        if not registered then
            LinkUtil.RegisterLinkHandler("gscemote", function()
                if IsModifiedClick and IsModifiedClick() then
                    return LinkProcessorResponse.Unhandled
                end
                return LinkProcessorResponse.Handled
            end)
        end
    elseif type(hooksecurefunc) == "function" and type(SetItemRef) == "function" then
        hooksecurefunc("SetItemRef", function(link)
            if type(link) == "string" and not issecretvalue(link) and link:sub(1, 9) == "gscemote:" then
                if ItemRefTooltip and ItemRefTooltip:IsShown() then
                    ItemRefTooltip:Hide()
                end
            end
        end)
    end
end

-- ---------------------------------------------------------------------------
-- Standalone animator (runs when TwitchEmotes animator is not available)
-- ---------------------------------------------------------------------------

local function UpdateEmoteInFontString(fontstring, widthOverride, heightOverride)
    if not fontstring or type(fontstring.GetText) ~= "function" then return end
    if fontstring.IsForbidden and fontstring:IsForbidden() then return end

    local isHovered = GSC_HoverMessageInfo and fontstring.messageInfo == GSC_HoverMessageInfo

    local txt = SafeCall(fontstring.GetText, fontstring)
    if issecretvalue(txt) then return end
    if canaccessvalue and not canaccessvalue(txt) then return end
    if type(txt) ~= "string" then return end
    if txt == "" then return end

    local metadata = GSCTwitchEmotes_animation_metadata
    if type(metadata) ~= "table" then return end

    local changed = false
    local newTxt = txt:gsub(OWN_PATH_PATTERN, function(imagepath, textureArgs)
        local animdata = metadata[imagepath]
        if type(animdata) ~= "table" or not animdata.nFrames then
            return nil  -- leave unchanged
        end

        local framenum = GSC_GetCurrentFrameNum(animdata)
        local frameWidth = tonumber(animdata.frameWidth) or 32
        local frameHeight = tonumber(animdata.frameHeight) or 32

        local displayH = tonumber(heightOverride) or 28
        local displayW = tonumber(widthOverride)
        if not displayW then
            local aspect = tonumber(animdata.aspect) or (frameWidth / frameHeight)
            displayW = math.floor(displayH * aspect + 0.5)
        end

        changed = true
        return GSC_BuildEmoteFrameStringWithDimensions(
            imagepath, animdata, framenum, displayH, displayW
        )
    end)

    if changed and newTxt ~= txt then
        if type(fontstring.messageInfo) == "table" then
            fontstring.messageInfo.message = newTxt
        end
        SafeCall(fontstring.SetText, fontstring, newTxt)
        if isHovered and type(GSC_RefreshHoverTooltip) == "function" then
            GSC_RefreshHoverTooltip(fontstring)
        end
    end
end

local function UpdateAutoCompleteButtons()
    -- Animate GSC emotes inside the ":" suggestion dropdown (same idea as Giga/Twitch).
    local box = _G.EditBoxAutoCompleteBox
    if not box or not box:IsShown() then return end

    local count = tonumber(box.existingButtonCount) or 20
    if type(EditBoxAutoComplete_GetAutoCompleteButton) == "function" then
        for i = 1, count do
            local btn = EditBoxAutoComplete_GetAutoCompleteButton(i)
            if btn and btn.IsVisible and btn:IsVisible() then
                UpdateEmoteInFontString(btn, 16, 16)
            elseif not btn or not btn:IsVisible() then
                break
            end
        end
    else
        for i = 1, count do
            local btn = _G["EditBoxAutoCompleteButton" .. i]
            if btn and btn:IsVisible() then
                UpdateEmoteInFontString(btn, 16, 16)
            end
        end
    end
end

local function Animator_OnUpdate(self, elapsed)
    GSC_T = GSC_T + elapsed
    GSC_TimeSinceLastUpdate = GSC_TimeSinceLastUpdate + elapsed

    if type(GSC_TrackHoverTooltip) == "function" then
        GSC_TrackHoverTooltip(elapsed)
    end

    if GSC_TimeSinceLastUpdate < UPDATE_INTERVAL then return end
    GSC_TimeSinceLastUpdate = 0

    if not GSC_ChatSettings.ENABLE_ANIMATEDEMOTES then return end

    -- Standard chat frames
    if CHAT_FRAMES then
        for _, frameName in pairs(CHAT_FRAMES) do
            local frame = _G[frameName]
            if frame and frame.GetNumMessages then
                if frame.visibleLines then
                    for i = 1, #frame.visibleLines do
                        local line = frame.visibleLines[i]
                        if line then
                            UpdateEmoteInFontString(line)
                        end
                    end
                else
                    for i = 1, (frame:GetNumRegions() or 0) do
                        local region = select(i, frame:GetRegions())
                        if region and region.GetObjectType and region:GetObjectType() == "FontString" then
                            UpdateEmoteInFontString(region)
                        end
                    end
                end
            end
        end
    end

    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local frame = _G["ChatFrame" .. i]
        if frame and frame.visibleLines then
            for j = 1, #frame.visibleLines do
                local line = frame.visibleLines[j]
                if line then
                    UpdateEmoteInFontString(line)
                end
            end
        end
    end

    -- Animate emotes in the ":" autocomplete suggestion list
    UpdateAutoCompleteButtons()
end

function GSC_InstallStandaloneAnimator()
    if animatorFrame then return end
    animatorFrame = CreateFrame("Frame", "GSCTwitchEmotesAnimator")
    animatorFrame:SetScript("OnUpdate", Animator_OnUpdate)
end

-- ---------------------------------------------------------------------------
-- Registration API used by main.lua
-- ---------------------------------------------------------------------------

function GSC_AddEmote(id, name, path)
    if type(name) ~= "string" or type(path) ~= "string" then return end
    id = id or name
    GSC_defaultpack[id] = path
    GSC_emoticons[name] = id
end


function GSC_SetStandalone(value)
    standaloneMode = not not value
end

-- Expose helpers for main.lua ProcessOwnFontString fallback
ns.GSC_GetCurrentFrameNum = GSC_GetCurrentFrameNum
ns.GSC_BuildEmoteFrameString = GSC_BuildEmoteFrameString
ns.GSC_BuildEmoteFrameStringWithDimensions = GSC_BuildEmoteFrameStringWithDimensions
