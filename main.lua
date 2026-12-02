local addonName = ...
local ns = select(2, ...)

local BUTTON_NAME = "GSCTwitchEmotes"
local LDB_BUTTON_NAME = "LibDBIcon10_" .. BUTTON_NAME
local ICON_PATH = "Interface\\AddOns\\GSCTwitchEmotes\\emotes\\Guild.tga"

local VALID_MODES = {
    always = true,
    hover = true,
    never = true,
}

local NEXT_MODE = {
    always = "hover",
    hover = "never",
    never = "always",
}

local MODE_LABEL = {
    always = "Always",
    hover = "On Hover",
    never = "Never",
}

local DEFAULT_SETTINGS = {
    enabled = true,
    minimapMode = "hover",
    minimap = {
        hide = false,
    },
}

local registeredEmotes = {}
local animatorWrapped = false
local autocompleteWrapped = false
local autocompleteRebuilt = false

local LDB = nil
local LDBIcon = nil

local minimapHover = false
local buttonHover = false
local hoverHooksInstalled = false

local BROWSER_COLUMNS = 4
local BROWSER_ROWS = 8
local BROWSER_PER_PAGE = BROWSER_COLUMNS * BROWSER_ROWS
local BROWSER_CELL_WIDTH = 132
local BROWSER_CELL_HEIGHT = 66
local BROWSER_ICON_SIZE = 32
local currentEmotePage = 1
local emoteBrowser = nil
local emoteCells = {}
local browserPageText = nil
local browserPrevButton = nil
local browserNextButton = nil

-- Emotes / Professions tabs along the top of the window.
local browserTab = "emotes"
local browserTitleText = nil
local browserContentFrame = nil
local browserDisabledButton = nil
local browserTabs = {}

-- "Disabled Emotes" panel (opened from the button in the browser's top-left).
local DISABLED_COLUMNS = 2
local DISABLED_ROWS = 15
local DISABLED_PER_PAGE = DISABLED_COLUMNS * DISABLED_ROWS
local DISABLED_COL_WIDTH = 272
local DISABLED_ROW_HEIGHT = 28
local DISABLED_ICON_HEIGHT = 24
local disabledPanel = nil
local disabledRows = {}
local disabledPageText = nil
local disabledCountText = nil
local disabledPrevButton = nil
local disabledNextButton = nil
local disabledSearchBox = nil
local disabledPage = 1
local disabledFilter = ""

local OWN_TAG_PATTERN = "(|TInterface\\AddOns\\GSCTwitchEmotes\\.-|t)"

local SetMinimapMode -- forward declaration
local ToggleEmoteBrowser -- forward declaration
local RefreshSettingsPanel -- forward declaration

local function SafeCall(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c
end

local legacyIsAddOnLoaded = IsAddOnLoaded

local function IsAddOnLoaded(name)
    if C_AddOns and C_AddOns.IsAddOnLoaded then
        return C_AddOns.IsAddOnLoaded(name) == true
    end

    if type(legacyIsAddOnLoaded) == "function" then
        return legacyIsAddOnLoaded(name) == true
    end

    return false
end

local function EnsureSettings()
    if type(GSCTwitchEmotes_Settings) ~= "table" then
        GSCTwitchEmotes_Settings = {}
    end

    for key, value in pairs(DEFAULT_SETTINGS) do
        if GSCTwitchEmotes_Settings[key] == nil then
            GSCTwitchEmotes_Settings[key] = value
        end
    end

    if type(GSCTwitchEmotes_Settings.minimap) ~= "table" then
        GSCTwitchEmotes_Settings.minimap = {}
    end

    if not VALID_MODES[GSCTwitchEmotes_Settings.minimapMode] then
        GSCTwitchEmotes_Settings.minimapMode = "hover"
    end

    GSCTwitchEmotes_Settings.minimap.hide = (GSCTwitchEmotes_Settings.minimapMode == "never")

    -- Emotes the player switched off: [name] = true
    if type(GSCTwitchEmotes_Settings.disabledEmotes) ~= "table" then
        GSCTwitchEmotes_Settings.disabledEmotes = {}
    end
end

local function IsEmoteDisabled(name)
    return type(GSCTwitchEmotes_Settings) == "table"
        and type(GSCTwitchEmotes_Settings.disabledEmotes) == "table"
        and GSCTwitchEmotes_Settings.disabledEmotes[name] == true
end

local function CountDisabledEmotes()
    local count = 0
    if type(GSCTwitchEmotes_Settings) == "table" and type(GSCTwitchEmotes_Settings.disabledEmotes) == "table" then
        for name, off in pairs(GSCTwitchEmotes_Settings.disabledEmotes) do
            if off == true and GSCTwitchEmotes_emotes and GSCTwitchEmotes_emotes[name] then
                count = count + 1
            end
        end
    end
    return count
end

-- Disabled emotes are removed from the active lookup tables so the name
-- stays plain text in chat. Works with both the standalone tables and
-- TwitchEmotes_emoticons when that addon is also loaded.
local function ApplyDisabledEmotes()
    for name in pairs(registeredEmotes) do
        if IsEmoteDisabled(name) then
            if type(GSC_emoticons) == "table" then
                GSC_emoticons[name] = nil
            end
            if type(TwitchEmotes_emoticons) == "table" then
                TwitchEmotes_emoticons[name] = nil
            end
        else
            if type(GSC_emoticons) == "table" then
                GSC_emoticons[name] = name
            end
            if type(TwitchEmotes_emoticons) == "table" then
                TwitchEmotes_emoticons[name] = name
            end
        end
    end
end

-- Optional: push our animation metadata into TwitchEmotes if it is present
-- so both animators can see the same data. Safe to no-op when standalone.
local function CopyAnimationMetadata()
    if type(GSCTwitchEmotes_animation_metadata) ~= "table" then return end
    if type(TwitchEmotes_animation_metadata) ~= "table" then return end

    for path, meta in pairs(GSCTwitchEmotes_animation_metadata) do
        if type(meta) == "table" and not meta.grid then
            TwitchEmotes_animation_metadata[path] = meta
        end
    end
end

local function RebuildAutocomplete()
    -- Prefer GSC's own installer (works standalone; also merges Twitch names
    -- when AllTwitchEmoteNames exists). Falls back to the Twitch-only path.
    if type(GSC_InstallAutocomplete) == "function" then
        SafeCall(GSC_InstallAutocomplete)
        autocompleteRebuilt = true
        return
    end

    local suggestions = {}
    local seenSuggestion = {}

    for name in pairs(registeredEmotes) do
        if not seenSuggestion[name] then
            seenSuggestion[name] = true
            suggestions[#suggestions + 1] = name
        end
    end

    if type(AllTwitchEmoteNames) == "table" then
        for _, name in ipairs(AllTwitchEmoteNames) do
            if not seenSuggestion[name] then
                seenSuggestion[name] = true
                suggestions[#suggestions + 1] = name
            end
        end
    end

    table.sort(suggestions)

    if type(SetupAutoComplete) ~= "function" then return end

    local renderFN = GSC_RenderSuggestionFN or Emoticons_RenderSuggestionFN
    local useTab = Emoticons_Settings and Emoticons_Settings["AUTOCOMPLETE_CONFIRM_WITH_TAB"]

    for i = 1, (NUM_CHAT_WINDOWS or 0) do
        local chat = _G["ChatFrame" .. i]
        if chat and chat.editBox then
            SafeCall(SetupAutoComplete, chat.editBox, suggestions, 20, {
                perWord = true,
                activationChar = ":",
                closingChar = ":",
                minChars = 2,
                fuzzyMatch = true,
                onSuggestionApplied = function(suggestion)
                    if type(UpdateEmoteStats) == "function" then
                        SafeCall(UpdateEmoteStats, suggestion, true, false, false)
                    end
                end,
                renderSuggestionFN = renderFN,
                suggestionBiasFN = function(suggestion)
                    local stats = TwitchEmoteStatistics and TwitchEmoteStatistics[suggestion]
                    if type(stats) == "table" and tonumber(stats[1]) then
                        return tonumber(stats[1]) * 5
                    end
                    return 0
                end,
                interceptOnEnterPressed = true,
                addSpace = true,
                useTabToConfirm = useTab,
                useArrowButtons = true,
            })
        end
    end

    autocompleteRebuilt = true
end

local function MergeIntoAllTwitchEmoteNames()
    if type(AllTwitchEmoteNames) ~= "table" then return end

    local seen = {}
    for _, name in ipairs(AllTwitchEmoteNames) do
        seen[name] = true
    end

    for name in pairs(registeredEmotes) do
        if not seen[name] then
            AllTwitchEmoteNames[#AllTwitchEmoteNames + 1] = name
            seen[name] = true
        end
    end

    table.sort(AllTwitchEmoteNames)
end

-- Merge our emotes into every SetupAutoComplete call. Giga and the base addon
-- both rebuild the dropdown on their own; wrapping the function means our
-- names survive whichever one runs last.
local function WrapSetupAutoComplete()
    if autocompleteWrapped then return end
    if type(SetupAutoComplete) ~= "function" then return end

    local original = SetupAutoComplete

    SetupAutoComplete = function(editbox, valueList, maxButtonCount, settings)
        if type(valueList) == "table" then
            -- Merge our names in and drop any duplicates, editing the list in
            -- place because the other addons keep a reference to it.
            local seen, unique = {}, {}
            for _, name in ipairs(valueList) do
                if not seen[name] then
                    seen[name] = true
                    unique[#unique + 1] = name
                end
            end

            for name in pairs(GSCTwitchEmotes_emotes or {}) do
                if not seen[name] then
                    seen[name] = true
                    unique[#unique + 1] = name
                end
            end

            table.sort(unique)

            for i = #valueList, 1, -1 do
                valueList[i] = nil
            end
            for i = 1, #unique do
                valueList[i] = unique[i]
            end
        end

        return original(editbox, valueList, maxButtonCount, settings)
    end

    autocompleteWrapped = true
end

local function RegisterEmotes()
    registeredEmotes = {}

    if type(GSCTwitchEmotes_emotes) ~= "table" then return end

    local hasTwitch = type(TwitchEmotes) == "table" and type(TwitchEmotes.AddEmote) == "function"
    local hasStandalone = type(GSC_AddEmote) == "function"

    for name, path in pairs(GSCTwitchEmotes_emotes) do
        if type(name) == "string" and type(path) == "string" then
            -- Always register into our own tables so we work standalone
            if hasStandalone then
                SafeCall(GSC_AddEmote, name, name, path)
            end
            -- Also register into TwitchEmotes when it is present (dual mode)
            if hasTwitch then
                SafeCall(TwitchEmotes.AddEmote, TwitchEmotes, name, name, path)
            end
            registeredEmotes[name] = true
        end
    end

    ApplyDisabledEmotes()
    MergeIntoAllTwitchEmoteNames()
    RebuildAutocomplete()
end

-- SexyMap automatically positions LibDBIcon buttons around the active map
-- shape and handles always/never/hover visibility when its "Let SexyMap
-- control button visibility" option is enabled. Mirror our mode into its
-- profile so the settings panel and SexyMap's UI stay in sync.
local function GetSexyMapButtonsProfile()
    if type(SexyMap2DB) ~= "table" then return nil end
    if not IsAddOnLoaded("SexyMap") then return nil end

    local profileName
    if RegionalUniqueNamesEnabled and RegionalUniqueNamesEnabled() then
        local name, surname = UnitNameUnmodified("player")
        profileName = (name or "") .. " " .. (surname or "")
    else
        local name = UnitNameUnmodified and UnitNameUnmodified("player") or UnitName("player")
        profileName = (name or "") .. "-" .. (GetRealmName() or "")
    end

    local profile = SexyMap2DB[profileName]
    if type(profile) == "string" then
        profile = SexyMap2DB[profile]
    end

    if type(profile) ~= "table" then return nil end
    if type(profile.buttons) ~= "table" then return nil end

    return profile.buttons
end

local function SexyMapControlsVisibility()
    local profile = GetSexyMapButtonsProfile()
    return profile ~= nil and profile.controlVisibility ~= false
end

local function SetSexyMapMode(mode)
    local profile = GetSexyMapButtonsProfile()
    if not profile then return false end

    if type(profile.visibilitySettings) ~= "table" then
        profile.visibilitySettings = {}
    end

    profile.visibilitySettings[LDB_BUTTON_NAME] = mode

    -- Best effort immediate apply. Newer builds expose their addon table
    -- globally; older ones only have the saved variable above.
    local sm = _G.SexyMap
    local module = sm and sm.buttons
    local button = LDBIcon and type(LDBIcon.GetMinimapButton) == "function"
        and LDBIcon:GetMinimapButton(BUTTON_NAME) or nil

    local appliedImmediately = false
    if module and button and type(module.ChangeFrameVisibility) == "function" then
        SafeCall(module.ChangeFrameVisibility, module, button, mode)
        appliedImmediately = true
    end

    return true, appliedImmediately
end

local function GetMinimapLDBButton()
    if not LDBIcon or type(LDBIcon.GetMinimapButton) ~= "function" then return nil end
    return LDBIcon:GetMinimapButton(BUTTON_NAME)
end

-- LibDBIcon:Show() repositions from db.minimapPos. SexyMap owns the position,
-- so use the button directly to avoid snapping back on reload.
local function ShowMinimapButton()
    local button = GetMinimapLDBButton()
    if button then
        SafeCall(button.Show, button)
    elseif LDBIcon then
        SafeCall(LDBIcon.Show, LDBIcon, BUTTON_NAME)
    end
end

local function HideMinimapButton()
    local button = GetMinimapLDBButton()
    if button then
        SafeCall(button.Hide, button)
    elseif LDBIcon then
        SafeCall(LDBIcon.Hide, LDBIcon, BUTTON_NAME)
    end
end

local hoverHideToken = 0
local HOVER_HIDE_DELAY = 0.3

local function IsMouseOverFrame(f)
    return f ~= nil and type(f.IsMouseOver) == "function" and f:IsMouseOver() and true or false
end

-- Hover mode used to hide the button the instant the cursor left the minimap.
-- Moving onto the button itself counts as leaving the minimap, so the button
-- hid, the cursor was over the minimap again, the button showed again, and so
-- on: flicker. Now a hide is delayed and cancelled if the cursor is back over
-- the minimap or the button, and Show/Hide are only called on a real change.
local function UpdateFallbackHover()
    if not LDBIcon then return end
    if not GSCTwitchEmotes_Settings then return end
    if SexyMapControlsVisibility() then return end

    local mode = GSCTwitchEmotes_Settings.minimapMode
    local show = false

    if mode == "always" then
        show = true
    elseif mode == "hover" then
        show = (minimapHover == true or buttonHover == true)
    end

    hoverHideToken = hoverHideToken + 1    -- any new state cancels a pending hide

    if show then
        GSCTwitchEmotes_Settings.minimap.hide = false
        local button = GetMinimapLDBButton()
        if not (button and type(button.IsShown) == "function" and button:IsShown()) then
            ShowMinimapButton()
        end
        return
    end

    if mode == "hover" and C_Timer and type(C_Timer.After) == "function" then
        local token = hoverHideToken
        C_Timer.After(HOVER_HIDE_DELAY, function()
            if token ~= hoverHideToken then return end
            if minimapHover or buttonHover then return end
            local button = GetMinimapLDBButton()
            if IsMouseOverFrame(Minimap) or IsMouseOverFrame(button) then return end
            if button and type(button.IsShown) == "function" and not button:IsShown() then return end
            HideMinimapButton()
        end)
    else
        local button = GetMinimapLDBButton()
        if not (button and type(button.IsShown) == "function" and not button:IsShown()) then
            HideMinimapButton()
        end
    end
end

local function InstallHoverHooks()
    if hoverHooksInstalled then return end

    local button = LDBIcon and type(LDBIcon.GetMinimapButton) == "function"
        and LDBIcon:GetMinimapButton(BUTTON_NAME) or nil

    if button then
        button:HookScript("OnEnter", function()
            buttonHover = true
            UpdateFallbackHover()
        end)
        button:HookScript("OnLeave", function()
            buttonHover = false
            UpdateFallbackHover()
        end)
    end

    if Minimap and type(Minimap.HookScript) == "function" then
        Minimap:HookScript("OnEnter", function()
            minimapHover = true
            UpdateFallbackHover()
        end)
        Minimap:HookScript("OnLeave", function()
            minimapHover = false
            UpdateFallbackHover()
        end)
    end

    hoverHooksInstalled = true
end

SetMinimapMode = function(mode, silent)
    if not VALID_MODES[mode] then return false end

    GSCTwitchEmotes_Settings.minimapMode = mode
    GSCTwitchEmotes_Settings.minimap.hide = (mode == "never")

    local sexyMapUpdated, sexyMapApplied = SetSexyMapMode(mode)

    if LDBIcon then
        if mode == "never" then
            if not sexyMapApplied then
                HideMinimapButton()
            end
        else
            ShowMinimapButton()
        end
    end

    UpdateFallbackHover()
    RefreshSettingsPanel()

    if not silent then
        print("|cFF7CFC00[GSC Twitch Emotes]|r Minimap button: " .. MODE_LABEL[mode])

        if IsAddOnLoaded("SexyMap") and not sexyMapApplied then
            print("|cFF7CFC00[GSC Twitch Emotes]|r SexyMap setting saved; /reload if the button does not update immediately.")
        end
    end

    return true
end

-- Point one browser icon at a flipbook frame. Uses the same texel convention
-- as the base animator so menu frames match chat frames.
local function SetBrowserCellFrame(cell, framenum)
    local meta = cell.meta
    if type(meta) ~= "table" or not meta.nFrames then return end

    local frameWidth = tonumber(meta.frameWidth) or 32
    local frameHeight = tonumber(meta.frameHeight) or 32
    local imageWidth = tonumber(meta.imageWidth) or frameWidth
    local imageHeight = tonumber(meta.imageHeight) or frameHeight

    framenum = math.floor(framenum or 0) % meta.nFrames

    if meta.grid and imageWidth > 0 and imageHeight > 0 then
        local cols = tonumber(meta.cols) or 1
        local rows = tonumber(meta.rows) or 1
        local col = framenum % cols
        local row = math.floor(framenum / cols) % rows
        cell.icon:SetTexCoord(
            (col * frameWidth) / imageWidth,
            ((col + 1) * frameWidth) / imageWidth,
            (row * frameHeight) / imageHeight,
            ((row + 1) * frameHeight) / imageHeight
        )
    elseif imageHeight > 0 then
        cell.icon:SetTexCoord(
            0, 1,
            (framenum * frameHeight) / imageHeight,
            ((framenum + 1) * frameHeight) / imageHeight
        )
    end
end

local function UpdateEmoteBrowserPage()
    if not emoteBrowser then return end

    local names = {}
    for name in pairs(GSCTwitchEmotes_emotes or {}) do
        names[#names + 1] = name
    end

    table.sort(names)

    local totalPages = math.max(1, math.ceil(#names / BROWSER_PER_PAGE))
    if currentEmotePage < 1 then currentEmotePage = 1 end
    if currentEmotePage > totalPages then currentEmotePage = totalPages end

    local firstIndex = (currentEmotePage - 1) * BROWSER_PER_PAGE + 1

    for i = 1, BROWSER_PER_PAGE do
        local cell = emoteCells[i]
        local name = names[firstIndex + i - 1]

        if not name then
            cell.meta = nil
            cell.frame:Hide()
        else
            cell.frame:Show()

            local path = GSCTwitchEmotes_emotes[name]
            local texturePath = type(path) == "string" and path:match("^(.-%.tga)") or nil
            cell.icon:SetTexture(texturePath)

            -- Keep wide emotes at their real shape (tag is path:height:width).
            local tagH, tagW = nil, nil
            if type(path) == "string" then
                tagH, tagW = path:match(":(%d+):(%d+)$")
            end
            local iconAspect = 1
            if tagH and tagW and tonumber(tagH) > 0 then
                iconAspect = tonumber(tagW) / tonumber(tagH)
            end
            local iconWidth = math.min(math.floor(BROWSER_ICON_SIZE * iconAspect + 0.5), BROWSER_CELL_WIDTH - 12)
            cell.icon:SetSize(iconWidth, BROWSER_ICON_SIZE)

            local meta = texturePath
                and ((GSCTwitchEmotes_animation_metadata and GSCTwitchEmotes_animation_metadata[texturePath])
                    or (TwitchEmotes_animation_metadata and TwitchEmotes_animation_metadata[texturePath]))
                or nil

            cell.meta = meta

            if type(meta) == "table" and meta.nFrames then
                local pf = tonumber(meta.previewFrame) or 0
                if pf < 0 or pf >= meta.nFrames then pf = 0 end
                SetBrowserCellFrame(cell, pf)
            else
                cell.icon:SetTexCoord(0, 1, 0, 1)
            end

            cell.label:SetText(name)

            local off = IsEmoteDisabled(name)
            cell.icon:SetAlpha(off and 0.35 or 1)
            cell.label:SetAlpha(off and 0.5 or 1)
        end
    end

    browserPageText:SetText(string.format("Page %d / %d  (%d emotes)", currentEmotePage, totalPages, #names))

    if currentEmotePage <= 1 then
        browserPrevButton:Disable()
    else
        browserPrevButton:Enable()
    end

    if currentEmotePage >= totalPages then
        browserNextButton:Disable()
    else
        browserNextButton:Enable()
    end
end

local function GetDisabledPanelNames()
    local names = {}
    local filter = (disabledFilter or ""):lower()

    for name in pairs(GSCTwitchEmotes_emotes or {}) do
        if filter == "" or name:lower():find(filter, 1, true) then
            names[#names + 1] = name
        end
    end

    table.sort(names)
    return names
end

local function RefreshDisabledPanel()
    if not disabledPanel then return end

    local names = GetDisabledPanelNames()
    local totalPages = math.max(1, math.ceil(#names / DISABLED_PER_PAGE))
    if disabledPage < 1 then disabledPage = 1 end
    if disabledPage > totalPages then disabledPage = totalPages end

    local firstIndex = (disabledPage - 1) * DISABLED_PER_PAGE + 1

    for i = 1, DISABLED_PER_PAGE do
        local row = disabledRows[i]
        local name = names[firstIndex + i - 1]
        row.emoteName = name

        if not name then
            row.frame:Hide()
        else
            row.frame:Show()
            row.check:SetChecked(IsEmoteDisabled(name))

            local path = GSCTwitchEmotes_emotes[name]
            local texturePath = type(path) == "string" and path:match("^(.-%.tga)") or nil
            row.icon:SetTexture(texturePath)

            local tagH, tagW
            if type(path) == "string" then
                tagH, tagW = path:match(":(%d+):(%d+)$")
            end
            local aspect = 1
            if tagH and tagW and tonumber(tagH) > 0 then
                aspect = tonumber(tagW) / tonumber(tagH)
            end
            row.icon:SetSize(math.min(math.floor(DISABLED_ICON_HEIGHT * aspect + 0.5), 44), DISABLED_ICON_HEIGHT)

            local meta = texturePath
                and ((GSCTwitchEmotes_animation_metadata and GSCTwitchEmotes_animation_metadata[texturePath])
                    or (TwitchEmotes_animation_metadata and TwitchEmotes_animation_metadata[texturePath]))
                or nil
            if type(meta) == "table" and meta.nFrames and meta.imageHeight and meta.imageHeight > 0 then
                local frameHeight = tonumber(meta.frameHeight) or 32
                local pf = tonumber(meta.previewFrame) or 0
                if pf < 0 or pf >= meta.nFrames then pf = 0 end
                row.icon:SetTexCoord(0, 1, (pf * frameHeight) / meta.imageHeight, ((pf + 1) * frameHeight) / meta.imageHeight)
            else
                row.icon:SetTexCoord(0, 1, 0, 1)
            end

            row.label:SetText(name)
            if IsEmoteDisabled(name) then
                row.label:SetTextColor(0.55, 0.55, 0.55)
                row.icon:SetAlpha(0.45)
            else
                row.label:SetTextColor(1, 0.82, 0)
                row.icon:SetAlpha(1)
            end
        end
    end

    disabledPageText:SetText(string.format("Page %d / %d  (%d emotes)", disabledPage, totalPages, #names))
    disabledCountText:SetText(string.format("%d disabled", CountDisabledEmotes()))

    if disabledPage <= 1 then disabledPrevButton:Disable() else disabledPrevButton:Enable() end
    if disabledPage >= totalPages then disabledNextButton:Disable() else disabledNextButton:Enable() end
end

local function CreateDisabledPanel()
    if disabledPanel or not emoteBrowser then return end

    local panel = CreateFrame("Frame", nil, emoteBrowser, "BackdropTemplate")
    panel:SetPoint("TOPLEFT", emoteBrowser, "TOPLEFT", 10, -48)
    panel:SetPoint("BOTTOMRIGHT", emoteBrowser, "BOTTOMRIGHT", -10, 10)
    panel:SetFrameLevel(emoteBrowser:GetFrameLevel() + 10)   -- above the emote grid and page buttons
    panel:EnableMouse(true)
    if type(panel.EnableMouseWheel) == "function" then
        panel:EnableMouseWheel(true)
    end
    panel:SetBackdrop({ bgFile = "Interface\\AddOns\\GSCTwitchEmotes\\emotes\\solid.tga" })
    panel:SetBackdropColor(0.04, 0.04, 0.06, 1)
    panel:Hide()
    disabledPanel = panel

    panel:SetScript("OnMouseWheel", function(_, delta)
        if delta > 0 then
            disabledPage = disabledPage - 1
        else
            disabledPage = disabledPage + 1
        end
        RefreshDisabledPanel()
    end)
    panel:SetScript("OnHide", function()
        UpdateEmoteBrowserPage()    -- grid shows the new disabled (dimmed) state
    end)

    local info = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    info:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -12)
    info:SetText("Tick an emote to stop it showing in chat. It will appear as plain text instead.")

    local searchLabel = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    searchLabel:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -42)
    searchLabel:SetText("Search:")

    disabledSearchBox = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    disabledSearchBox:SetSize(170, 20)
    disabledSearchBox:SetPoint("LEFT", searchLabel, "RIGHT", 10, 0)
    disabledSearchBox:SetAutoFocus(false)
    disabledSearchBox:SetMaxLetters(40)
    disabledSearchBox:SetScript("OnTextChanged", function(self)
        disabledFilter = self:GetText() or ""
        disabledPage = 1
        RefreshDisabledPanel()
    end)
    disabledSearchBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    disabledSearchBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)

    disabledCountText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    disabledCountText:SetPoint("LEFT", disabledSearchBox, "RIGHT", 16, 0)

    local backButton = CreateFrame("Button", nil, panel, "GameMenuButtonTemplate")
    backButton:SetSize(80, 24)
    backButton:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, -34)
    backButton:SetText("Back")
    backButton:SetScript("OnClick", function() panel:Hide() end)

    local enableAllButton = CreateFrame("Button", nil, panel, "GameMenuButtonTemplate")
    enableAllButton:SetSize(90, 24)
    enableAllButton:SetPoint("RIGHT", backButton, "LEFT", -6, 0)
    enableAllButton:SetText("Enable all")
    enableAllButton:SetScript("OnClick", function()
        GSCTwitchEmotes_Settings.disabledEmotes = {}
        ApplyDisabledEmotes()
        RefreshDisabledPanel()
    end)

    for i = 1, DISABLED_PER_PAGE do
        local col = (i - 1) % DISABLED_COLUMNS
        local r = math.floor((i - 1) / DISABLED_COLUMNS)

        local rowFrame = CreateFrame("Frame", nil, panel)
        rowFrame:SetSize(DISABLED_COL_WIDTH, DISABLED_ROW_HEIGHT)
        rowFrame:SetPoint("TOPLEFT", panel, "TOPLEFT", 12 + col * DISABLED_COL_WIDTH, -72 - r * DISABLED_ROW_HEIGHT)

        local row = { frame = rowFrame }

        local check = CreateFrame("CheckButton", nil, rowFrame, "UICheckButtonTemplate")
        check:SetSize(24, 24)
        check:SetPoint("LEFT", rowFrame, "LEFT", 0, 0)
        check:SetScript("OnClick", function(self)
            local name = row.emoteName
            if not name then return end

            if self:GetChecked() then
                GSCTwitchEmotes_Settings.disabledEmotes[name] = true
            else
                GSCTwitchEmotes_Settings.disabledEmotes[name] = nil
            end

            ApplyDisabledEmotes()
            RefreshDisabledPanel()
        end)
        check:SetScript("OnEnter", function(self)
            if GameTooltip then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText("Disable this emote")
                GameTooltip:AddLine("Tick to show it as plain text in new chat messages.", 1, 1, 1, true)
                GameTooltip:Show()
            end
        end)
        check:SetScript("OnLeave", function()
            if GameTooltip then GameTooltip:Hide() end
        end)
        row.check = check

        local icon = rowFrame:CreateTexture(nil, "ARTWORK")
        icon:SetSize(DISABLED_ICON_HEIGHT, DISABLED_ICON_HEIGHT)
        icon:SetPoint("LEFT", rowFrame, "LEFT", 30, 0)
        row.icon = icon

        local label = rowFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetPoint("LEFT", rowFrame, "LEFT", 78, 0)
        label:SetWidth(DISABLED_COL_WIDTH - 84)
        label:SetJustifyH("LEFT")
        if type(label.SetWordWrap) == "function" then label:SetWordWrap(false) end
        row.label = label

        disabledRows[i] = row
    end

    disabledPageText = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    disabledPageText:SetPoint("BOTTOM", panel, "BOTTOM", 0, 14)

    disabledPrevButton = CreateFrame("Button", nil, panel, "GameMenuButtonTemplate")
    disabledPrevButton:SetSize(90, 26)
    disabledPrevButton:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 12, 6)
    disabledPrevButton:SetText("Previous")
    disabledPrevButton:SetScript("OnClick", function()
        disabledPage = disabledPage - 1
        RefreshDisabledPanel()
    end)

    disabledNextButton = CreateFrame("Button", nil, panel, "GameMenuButtonTemplate")
    disabledNextButton:SetSize(90, 26)
    disabledNextButton:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -12, 6)
    disabledNextButton:SetText("Next")
    disabledNextButton:SetScript("OnClick", function()
        disabledPage = disabledPage + 1
        RefreshDisabledPanel()
    end)
end

local function ToggleDisabledPanel()
    if not disabledPanel then return end

    if disabledPanel:IsShown() then
        disabledPanel:Hide()
        return
    end

    disabledFilter = ""
    disabledPage = 1
    if disabledSearchBox then disabledSearchBox:SetText("") end
    disabledPanel:Show()
    RefreshDisabledPanel()
end

-- Switches the window between the emote list and the guild professions.
local function StyleBrowserTab(tab, selected)
    if selected then
        tab:SetBackdropColor(0.14, 0.12, 0.05, 0.95)
        tab:SetBackdropBorderColor(1, 0.82, 0, 1)
        tab.text:SetTextColor(1, 0.82, 0)
    else
        tab:SetBackdropColor(0.03, 0.03, 0.05, 0.9)
        tab:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
        tab.text:SetTextColor(0.65, 0.65, 0.65)
    end
end

local function SetBrowserTab(tab)
    if not emoteBrowser then return end
    browserTab = (tab == "professions") and "professions" or "emotes"

    for name, button in pairs(browserTabs) do
        StyleBrowserTab(button, name == browserTab)
    end

    local prof = ns and ns.Prof

    if browserTab == "emotes" then
        if prof and prof.Hide then prof.Hide() end
        if browserTitleText then browserTitleText:SetText("GSC Twitch Emotes") end
        if browserContentFrame then browserContentFrame:Show() end
        if browserPageText then browserPageText:Show() end
        if browserPrevButton then browserPrevButton:Show() end
        if browserNextButton then browserNextButton:Show() end
        if browserDisabledButton then browserDisabledButton:Show() end
        UpdateEmoteBrowserPage()
    else
        if disabledPanel then disabledPanel:Hide() end
        if browserContentFrame then browserContentFrame:Hide() end
        if browserPageText then browserPageText:Hide() end
        if browserPrevButton then browserPrevButton:Hide() end
        if browserNextButton then browserNextButton:Hide() end
        if browserDisabledButton then browserDisabledButton:Hide() end
        if browserTitleText then browserTitleText:SetText("Guild Professions") end
        if prof and prof.Show then
            prof.Show(emoteBrowser)
        elseif browserTitleText then
            browserTitleText:SetText("Guild Professions (not loaded)")
        end
    end
end

local function CreateBrowserTabs()
    local labels = { { "emotes", "Emotes" }, { "professions", "Professions" } }
    for i, info in ipairs(labels) do
        local tab = CreateFrame("Button", nil, emoteBrowser, "BackdropTemplate")
        tab:SetSize(112, 26)
        tab:SetPoint("BOTTOMLEFT", emoteBrowser, "TOPLEFT", 20 + (i - 1) * 116, -3)
        tab:SetBackdrop({
            bgFile = "Interface\\AddOns\\GSCTwitchEmotes\\emotes\\solid.tga",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = false,
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        tab.text = tab:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        tab.text:SetPoint("CENTER", tab, "CENTER", 0, 1)
        tab.text:SetText(info[2])
        tab:SetScript("OnClick", function() SetBrowserTab(info[1]) end)
        browserTabs[info[1]] = tab
    end
end

ToggleEmoteBrowser = function()
    if not emoteBrowser then
        emoteBrowser = CreateFrame("Frame", "GSCTwitchEmotesBrowser", UIParent, "BackdropTemplate")
        emoteBrowser:SetSize(580, 620)
        emoteBrowser:SetPoint("CENTER")
        emoteBrowser:SetFrameStrata("DIALOG")
        emoteBrowser:SetMovable(true)
        emoteBrowser:EnableMouse(true)
        if type(emoteBrowser.EnableMouseWheel) == "function" then
            emoteBrowser:EnableMouseWheel(true)
        end
        emoteBrowser:RegisterForDrag("LeftButton")
        emoteBrowser:SetScript("OnDragStart", emoteBrowser.StartMoving)
        emoteBrowser:SetScript("OnDragStop", emoteBrowser.StopMovingOrSizing)
        emoteBrowser:SetScript("OnMouseWheel", function(_, delta)
            if browserTab ~= "emotes" then return end
            if delta > 0 then
                if currentEmotePage > 1 then
                    currentEmotePage = currentEmotePage - 1
                    UpdateEmoteBrowserPage()
                end
            else
                currentEmotePage = currentEmotePage + 1
                UpdateEmoteBrowserPage()
            end
        end)

        -- Giga animates its menu by re-rendering visible fontstrings on a timer.
        -- Do the same for our texture icons while the browser is open.
        local browserElapsed = 0
        emoteBrowser:SetScript("OnUpdate", function(_, deltaTime)
            if not emoteBrowser:IsShown() or browserTab ~= "emotes" then return end

            browserElapsed = browserElapsed + deltaTime
            if browserElapsed < 0.033 then return end
            browserElapsed = 0

            for i = 1, BROWSER_PER_PAGE do
                local cell = emoteCells[i]
                local meta = cell and cell.meta
                if type(meta) == "table" and meta.nFrames
                    and cell.frame:IsShown() then
                    local framenum = 0
                    if type(TwitchEmotes_GetCurrentFrameNum) == "function" then
                        framenum = SafeCall(TwitchEmotes_GetCurrentFrameNum, meta) or 0
                    elseif type(GetTime) == "function" then
                        framenum = math.floor(
                            (GetTime() * (tonumber(meta.framerate) or 18)) % meta.nFrames
                        )
                    end
                    SetBrowserCellFrame(cell, framenum)
                end
            end
        end)

        emoteBrowser:SetBackdrop({
            bgFile = "Interface\\AddOns\\GSCTwitchEmotes\\emotes\\solid.tga",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = false,
            edgeSize = 16,
            insets = { left = 4, right = 4, top = 4, bottom = 4 },
        })
        emoteBrowser:SetBackdropColor(0, 0, 0, 0.8)
        emoteBrowser:SetBackdropBorderColor(1, 1, 1, 1)

        if type(UISpecialFrames) == "table" then
            tinsert(UISpecialFrames, emoteBrowser:GetName())
        end

        local title = emoteBrowser:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        title:SetPoint("TOP", 0, -18)
        title:SetText("GSC Twitch Emotes")
        browserTitleText = title

        local content = CreateFrame("Frame", nil, emoteBrowser)
        content:SetSize(BROWSER_COLUMNS * BROWSER_CELL_WIDTH, BROWSER_ROWS * BROWSER_CELL_HEIGHT)
        content:SetPoint("TOPLEFT", emoteBrowser, "TOPLEFT", 26, -54)
        browserContentFrame = content

        for i = 1, BROWSER_PER_PAGE do
            local col = (i - 1) % BROWSER_COLUMNS
            local row = math.floor((i - 1) / BROWSER_COLUMNS)

            local cell = CreateFrame("Frame", nil, content)
            cell:SetSize(BROWSER_CELL_WIDTH, BROWSER_CELL_HEIGHT)
            cell:SetPoint("TOPLEFT", content, "TOPLEFT", col * BROWSER_CELL_WIDTH, -row * BROWSER_CELL_HEIGHT)

            local icon = cell:CreateTexture(nil, "ARTWORK")
            icon:SetSize(BROWSER_ICON_SIZE, BROWSER_ICON_SIZE)
            icon:SetPoint("TOP", cell, "TOP", 0, -4)

            local label = cell:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            label:SetWidth(BROWSER_CELL_WIDTH - 8)
            label:SetPoint("TOP", cell, "TOP", 0, -42)
            label:SetJustifyH("CENTER")

            emoteCells[i] = { frame = cell, icon = icon, label = label }
        end

        browserPageText = emoteBrowser:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        browserPageText:SetPoint("BOTTOM", 0, 22)

        browserPrevButton = CreateFrame("Button", nil, emoteBrowser, "GameMenuButtonTemplate")
        browserPrevButton:SetSize(90, 26)
        browserPrevButton:SetPoint("BOTTOMLEFT", emoteBrowser, "BOTTOMLEFT", 24, 12)
        browserPrevButton:SetText("Previous")
        browserPrevButton:SetScript("OnClick", function()
            if currentEmotePage > 1 then
                currentEmotePage = currentEmotePage - 1
                UpdateEmoteBrowserPage()
            end
        end)

        browserDisabledButton = CreateFrame("Button", nil, emoteBrowser, "GameMenuButtonTemplate")
        browserDisabledButton:SetSize(120, 24)
        browserDisabledButton:SetPoint("TOPLEFT", emoteBrowser, "TOPLEFT", 24, -14)
        browserDisabledButton:SetText("Disabled Emotes")
        browserDisabledButton:SetScript("OnClick", ToggleDisabledPanel)

        local closeButton = CreateFrame("Button", nil, emoteBrowser, "GameMenuButtonTemplate")
        closeButton:SetSize(70, 24)
        closeButton:SetPoint("TOPRIGHT", emoteBrowser, "TOPRIGHT", -24, -14)
        closeButton:SetText("Close")
        closeButton:SetScript("OnClick", function()
            emoteBrowser:Hide()
        end)

        browserNextButton = CreateFrame("Button", nil, emoteBrowser, "GameMenuButtonTemplate")
        browserNextButton:SetSize(90, 26)
        browserNextButton:SetPoint("BOTTOMRIGHT", emoteBrowser, "BOTTOMRIGHT", -24, 12)
        browserNextButton:SetText("Next")
        browserNextButton:SetScript("OnClick", function()
            currentEmotePage = currentEmotePage + 1
            UpdateEmoteBrowserPage()
        end)

        CreateDisabledPanel()
        CreateBrowserTabs()
        StyleBrowserTab(browserTabs.emotes, true)
        StyleBrowserTab(browserTabs.professions, false)
    end

    local wasShown = emoteBrowser:IsShown()

    if not wasShown then
        currentEmotePage = 1
        if disabledPanel then disabledPanel:Hide() end
        SetBrowserTab("emotes")
    end

    UpdateEmoteBrowserPage()
    emoteBrowser:Show()
    emoteBrowser:Raise()
end

-- Native AddOns settings page.
local SETTINGS_TITLE = "GSC Twitch Emotes"
local settingsCategory = nil
local legacySettingsPanel = nil
local modeCheckButtons = {}

RefreshSettingsPanel = function()
    for mode, button in pairs(modeCheckButtons) do
        if button.SetChecked then
            button:SetChecked(GSCTwitchEmotes_Settings.minimapMode == mode)
        end
    end
end

local function BuildSettingsPanel()
    local panel = CreateFrame("Frame", "GSCTwitchEmotesSettingsPanel", UIParent)
    panel.name = SETTINGS_TITLE

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText(SETTINGS_TITLE)

    local intro = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    intro:SetPoint("TOPLEFT", 16, -42)
    intro:SetText("Minimap button visibility. Shape and dragging are handled by SexyMap when installed.")

    local section = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    section:SetPoint("TOPLEFT", 16, -74)
    section:SetText("Minimap Button")

    local modes = {
        { key = "always", label = "Always show" },
        { key = "hover", label = "Show only on hover" },
        { key = "never", label = "Hide button" },
    }

    for i, def in ipairs(modes) do
        local check = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
        check:SetPoint("TOPLEFT", 20, -100 - ((i - 1) * 30))
        check.tooltipText = def.label
        check:SetScript("OnClick", function(self)
            if self:GetChecked() then
                SetMinimapMode(def.key)
            else
                self:SetChecked(true)
            end
        end)

        local text = check:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
        text:SetPoint("LEFT", check, "RIGHT", 4, 0)
        text:SetText(def.label)

        modeCheckButtons[def.key] = check
    end

    local openBrowser = CreateFrame("Button", nil, panel, "GameMenuButtonTemplate")
    openBrowser:SetSize(180, 28)
    openBrowser:SetPoint("TOPLEFT", 20, -210)
    openBrowser:SetText("Open Emote Browser")
    openBrowser:SetScript("OnClick", function()
        ToggleEmoteBrowser()
    end)

    local hint = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", 16, -250)
    hint:SetText("Left-click minimap button: emote browser | Right-click: settings | Shift+Right-click: hide button")

    RefreshSettingsPanel()
    return panel
end

local function RegisterSettingsPage()
    local panel = BuildSettingsPanel()

    if Settings
        and type(Settings.RegisterCanvasLayoutCategory) == "function"
        and type(Settings.RegisterAddOnCategory) == "function"
    then
        local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
        settingsCategory = category
        return
    end

    if type(InterfaceOptions_AddCategory) == "function" then
        InterfaceOptions_AddCategory(panel)
        legacySettingsPanel = panel
    end
end

local function OpenSettingsPage()
    if InCombatLockdown and InCombatLockdown() then
        print("|cFF7CFC00[GSC Twitch Emotes]|r Settings cannot be opened in combat.")
        return
    end

    if settingsCategory and Settings and type(Settings.OpenToCategory) == "function" then
        Settings.OpenToCategory(settingsCategory:GetID())
    elseif legacySettingsPanel and type(InterfaceOptionsFrame_OpenToCategory) == "function" then
        InterfaceOptionsFrame_OpenToCategory(legacySettingsPanel)
        InterfaceOptionsFrame_OpenToCategory(legacySettingsPanel)
    else
        print("|cFF7CFC00[GSC Twitch Emotes]|r Use the GSC Twitch Emotes settings panel.")
    end
end

local function InstallMinimapButton()
    if LibStub then
        LDB = LibStub("LibDataBroker-1.1", true)
        LDBIcon = LibStub("LibDBIcon-1.0", true)
    end

    if not LDB or not LDBIcon then return end

    local dataObject = LDB:GetDataObjectByName(BUTTON_NAME)
        or LDB:NewDataObject(BUTTON_NAME, {
            type = "launcher",
            text = "GSC Twitch Emotes",
            icon = ICON_PATH,
            OnClick = function(_, clickButton)
                if clickButton == "RightButton" then
                    if IsShiftKeyDown and IsShiftKeyDown() then
                        SetMinimapMode("never")
                    else
                        OpenSettingsPage()
                    end
                else
                    ToggleEmoteBrowser()
                end
            end,
            OnTooltipShow = function(tooltip)
                if not tooltip or not tooltip.AddLine then return end
                tooltip:AddLine("GSC Twitch Emotes")
                tooltip:AddLine("Left-click: open emote browser", 1, 1, 1)
                tooltip:AddLine("Right-click: open settings", 1, 1, 1)
                tooltip:AddLine("Shift+Right-click: hide button", 1, 1, 1)
                tooltip:AddLine("Current: " .. (MODE_LABEL[GSCTwitchEmotes_Settings.minimapMode] or "?"))
            end,
        })

    if not dataObject then return end

    GSCTwitchEmotes_Settings.minimap.hide = (GSCTwitchEmotes_Settings.minimapMode == "never")

    if not LDBIcon:IsRegistered(BUTTON_NAME) then
        LDBIcon:Register(BUTTON_NAME, dataObject, GSCTwitchEmotes_Settings.minimap)
    end

    InstallHoverHooks()
end

local function BuildGridFrameString(path, meta, framenum, displayHeight, displayWidth)
    local cols = tonumber(meta.cols) or 1
    local rows = tonumber(meta.rows) or 1
    local frameWidth = tonumber(meta.frameWidth) or 32
    local frameHeight = tonumber(meta.frameHeight) or 32
    local imageWidth = tonumber(meta.imageWidth) or (cols * frameWidth)
    local imageHeight = tonumber(meta.imageHeight) or (rows * frameHeight)

    local col = framenum % cols
    local row = math.floor(framenum / cols) % rows
    local left = col * frameWidth
    local right = left + frameWidth
    local top = row * frameHeight
    local bottom = top + frameHeight

    return "|T" .. path .. ":" .. displayHeight .. ":" .. displayWidth
        .. ":0:0:" .. imageWidth .. ":" .. imageHeight
        .. ":" .. left .. ":" .. right .. ":" .. top .. ":" .. bottom .. "|t"
end

-- Animates only GSCTwitchEmotes textures.
-- Prefer our own GSC_* helpers; fall back to TwitchEmotes helpers when present.
local function ProcessOwnFontString(fontstring, widthOverride, heightOverride)
    if not fontstring or type(fontstring.GetText) ~= "function" then return end
    if fontstring.IsForbidden and fontstring:IsForbidden() then return end

    local isHovered = GSC_HoverMessageInfo and fontstring.messageInfo == GSC_HoverMessageInfo

    local txt = SafeCall(fontstring.GetText, fontstring)
    if type(txt) ~= "string" then return end
    if canaccessvalue and not canaccessvalue(txt) then return end
    if issecretvalue and issecretvalue(txt) then return end

    local metadata = type(GSCTwitchEmotes_animation_metadata) == "table"
        and GSCTwitchEmotes_animation_metadata
        or TwitchEmotes_animation_metadata
    if type(metadata) ~= "table" then return end

    local getFrameNum = GSC_GetCurrentFrameNum
        or TwitchEmotes_GetCurrentFrameNum
        or function(animdata)
            return math.floor((GetTime() * (animdata.framerate or 18)) % animdata.nFrames)
        end

    local buildWithDims = GSC_BuildEmoteFrameStringWithDimensions
        or TwitchEmotes_BuildEmoteFrameStringWithDimensions
    local buildSimple = GSC_BuildEmoteFrameString
        or TwitchEmotes_BuildEmoteFrameString

    local changed = false

    local newTxt = txt:gsub(OWN_TAG_PATTERN, function(tag)
        local imagepath = tag:match("|T([^:]+%.tga)")
        local animdata = imagepath and metadata[imagepath]

        if type(animdata) ~= "table" or not animdata.nFrames then
            return tag
        end

        local framenum = SafeCall(getFrameNum, animdata) or 0

        local frameWidth = tonumber(animdata.frameWidth) or 32
        local frameHeight = tonumber(animdata.frameHeight) or 32
        local frameString

        if animdata.grid then
            local h = tonumber(heightOverride)
            local displayHeight = (h and h > 0) and h or 28
            local displayWidth = widthOverride or math.floor(
                displayHeight * frameWidth / frameHeight + 0.5
            )
            frameString = BuildGridFrameString(
                imagepath, animdata, framenum, displayHeight, displayWidth
            )
        elseif math.abs((tonumber(animdata.aspect) or (frameWidth / frameHeight)) - 1) > 0.03
            and type(buildWithDims) == "function" then
            local h = tonumber(heightOverride)
            local displayHeight = (h and h > 0) and h or 28
            local trueAspect = tonumber(animdata.aspect) or (frameWidth / frameHeight)
            local displayWidth = math.floor(displayHeight * trueAspect + 0.5)
            frameString = SafeCall(
                buildWithDims,
                imagepath, animdata, framenum, displayHeight, displayWidth
            )
        elseif widthOverride and heightOverride and type(buildWithDims) == "function" then
            frameString = SafeCall(
                buildWithDims,
                imagepath, animdata, framenum, heightOverride, widthOverride
            )
        elseif type(buildSimple) == "function" then
            frameString = SafeCall(buildSimple, imagepath, animdata, framenum)
        end

        if type(frameString) ~= "string" then return tag end
        changed = true
        return frameString
    end)

    if not changed then return end

    if type(fontstring.messageInfo) == "table" then
        fontstring.messageInfo.message = newTxt
    end

    SafeCall(fontstring.SetText, fontstring, newTxt)
    if isHovered and type(GSC_RefreshHoverTooltip) == "function" then
        GSC_RefreshHoverTooltip(fontstring)
    end
end

local function InstallAnimatorWrapper()
    if animatorWrapped then return end

    -- If TwitchEmotes animator exists, wrap it so our emotes also animate.
    local original = _G.TwitchEmotesAnimator_UpdateEmoteInFontString
    if type(original) == "function" then
        _G.TwitchEmotesAnimator_UpdateEmoteInFontString = function(fontstring, widthOverride, heightOverride)
            SafeCall(original, fontstring, widthOverride, heightOverride)
            ProcessOwnFontString(fontstring, widthOverride, heightOverride)
        end
        animatorWrapped = true
    end

    -- Always install our own OnUpdate animator so animated emotes work
    -- even when TwitchEmotes is missing or its animator never runs for us.
    if type(GSC_InstallStandaloneAnimator) == "function" then
        SafeCall(GSC_InstallStandaloneAnimator)
    end
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == addonName then
        EnsureSettings()

        -- Detect whether TwitchEmotes is present. If not, we run fully standalone.
        local hasTwitch = IsAddOnLoaded("TwitchEmotes")
            or (type(TwitchEmotes) == "table" and type(TwitchEmotes.AddEmote) == "function")
        if type(GSC_SetStandalone) == "function" then
            GSC_SetStandalone(not hasTwitch)
        end

        -- Always install our own chat filters so GSC emotes work without
        -- TwitchEmotes. Harmless when both are loaded (both will replace).
        if type(GSC_InstallChatFilters) == "function" then
            SafeCall(GSC_InstallChatFilters)
        end
        if type(GSC_InstallHyperlinkHandlers) == "function" then
            SafeCall(GSC_InstallHyperlinkHandlers)
        end

        CopyAnimationMetadata()
        WrapSetupAutoComplete()
        RegisterEmotes()
        InstallMinimapButton()
        RegisterSettingsPage()
    elseif event == "PLAYER_LOGIN" then
        CopyAnimationMetadata()
        InstallAnimatorWrapper()
        WrapSetupAutoComplete()

        if not autocompleteRebuilt then
            RegisterEmotes()
        end

        ApplyDisabledEmotes()

        SetMinimapMode(GSCTwitchEmotes_Settings.minimapMode, true)

        -- Reapply after other PLAYER_LOGIN handlers (SexyMap included).
        if C_Timer and type(C_Timer.After) == "function" then
            C_Timer.After(0, function()
                SetMinimapMode(GSCTwitchEmotes_Settings.minimapMode, true)
                UpdateFallbackHover()
            end)
        end
    end
end)

SLASH_GSCTWITCHEMOTES1 = "/gsc"

local function OpenBrowserOnTab(tab)
    if not emoteBrowser or not emoteBrowser:IsShown() then
        ToggleEmoteBrowser()
    end
    SetBrowserTab(tab)
end

SlashCmdList["GSCTWITCHEMOTES"] = function(message)
    local arg = (message or ""):lower():match("^%s*(.-)%s*$")
    local prof = ns and ns.Prof

    if arg == "prof" or arg == "professions" then
        OpenBrowserOnTab("professions")
    elseif (arg == "prof sync" or arg == "sync") and prof then
        prof.Command("sync")
    elseif (arg == "prof status" or arg == "status") and prof then
        prof.Command("status")
    elseif arg == "prof clear" and prof then
        prof.Command("clear")
    else
        ToggleEmoteBrowser()
    end
end