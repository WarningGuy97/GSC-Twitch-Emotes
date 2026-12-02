-- GSC standalone ":" autocomplete
--
-- When TwitchEmotes is already loaded it owns SetupAutoComplete +
-- EditBoxAutoCompleteBox; we only merge our names into its suggestion list.
-- When TwitchEmotes is absent we install a compatible implementation so
-- typing :emoteName still shows a dropdown.

local maximumButtonCount = 10

local function TwitchOwnsAutocomplete()
    return type(SetupAutoComplete) == "function" and _G.EditBoxAutoCompleteBox ~= nil
end

-- ---------------------------------------------------------------------------
-- Standalone lib (only when Twitch is not present)
-- ---------------------------------------------------------------------------

if not TwitchOwnsAutocomplete() then

    local old_ChatEdit_GetNextTellTarget = ChatEdit_GetNextTellTarget
    local InChatMessagingLockdown = (C_ChatInfo and C_ChatInfo.InChatMessagingLockdown) or function()
        return false
    end

    -- UI frames
    local box = CreateFrame("Frame", "EditBoxAutoCompleteBox", UIParent, "BackdropTemplate")
    box:SetSize(5, 5)
    box:SetPoint("CENTER")
    box:Hide()
    box:SetFrameStrata("DIALOG")
    box:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
        tile = true,
        tileSize = 32,
        edgeSize = 1,
        insets = { left = 0, right = 0, top = 0, bottom = 0 },
    })
    box.mouseInside = false
    box.existingButtonCount = 1
    box.selectedIndex = 0
    box.numResults = 0
    box.resultOffset = 0
    box.currentResults = {}
    box:SetScript("OnEnter", function(self) self.mouseInside = true end)
    box:SetScript("OnLeave", function(self) self.mouseInside = false end)

    local instructions = box:CreateFontString("AutoCompleteInstructions", "ARTWORK", "GameFontDisableSmall")
    instructions:SetPoint("BOTTOMLEFT", 15, 10)
    instructions:SetText("|cffbbbbbb" .. (PRESS_TAB or "Press Tab") .. "|r")

    local function MakeButton(index, parent, relativeTo)
        local btn = CreateFrame("Button", "EditBoxAutoCompleteButton" .. index, parent)
        btn:SetSize(120, 14)
        if relativeTo then
            btn:SetPoint("TOPLEFT", relativeTo, "BOTTOMLEFT", 0, 0)
        else
            btn:SetPoint("TOPLEFT", 0, -10)
        end
        btn:SetNormalFontObject("GameFontNormal")
        btn:SetHighlightFontObject("GameFontHighlight")
        btn:SetDisabledFontObject("GameFontDisable")
        local fs = btn:CreateFontString(nil, "ARTWORK", "GameFontNormal")
        fs:SetPoint("LEFT", btn, "LEFT", 15, 0)
        btn:SetFontString(fs)
        local hl = btn:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        hl:SetColorTexture(1, 1, 1, 0.15)
        btn:SetHighlightTexture(hl)
        btn:SetScript("OnEnter", function() parent.mouseInside = true end)
        btn:SetScript("OnLeave", function() parent.mouseInside = false end)
        btn:SetScript("OnClick", function(self)
            EditBoxAutoCompleteButton_OnClick(self)
        end)
        return btn
    end

    local btn1 = MakeButton(1, box, nil)
    _G.EditBoxAutoCompleteButton1 = btn1

    function TwitchEmotesPauseElvUIHistory(editbox)
        if editbox.historyLines then
            editbox.gscSavedHistoryLines = editbox.historyLines
            editbox.historyLines = nil
        end
    end

    function TwitchEmotesResumeElvUIHistory(editbox)
        if editbox and editbox.gscSavedHistoryLines then
            editbox.historyLines = editbox.gscSavedHistoryLines
            editbox.gscSavedHistoryLines = nil
        end
    end

    function EditBoxAutoComplete_GetAutoCompleteButton(index)
        local buttonName = "EditBoxAutoCompleteButton" .. index
        if not _G[buttonName] then
            local prev = EditBoxAutoComplete_GetAutoCompleteButton(index - 1)
            local btn = MakeButton(index, box, prev)
            _G[buttonName] = btn
            box.existingButtonCount = math.max(index, box.existingButtonCount or 1)
        end
        return _G[buttonName]
    end

    local function GetResults(text, valueList, fuzzyMatch)
        local results = {}
        if type(valueList) ~= "table" or type(text) ~= "string" or text == "" then
            return results
        end
        local lower = text:lower()
        for _, value in ipairs(valueList) do
            if type(value) == "string" then
                local vlow = value:lower()
                local ok
                if fuzzyMatch then
                    ok = vlow:find(lower, 1, true) ~= nil
                else
                    ok = vlow:sub(1, #lower) == lower
                end
                if ok then
                    results[#results + 1] = value
                end
            end
        end
        return results
    end

    function EditBoxAutoComplete_HideIfAttachedTo(parent)
        local self = EditBoxAutoCompleteBox
        if self.parent == parent then
            TwitchEmotesResumeElvUIHistory(parent)
            self.parent = nil
            self:Hide()
        end
    end

    function EditBoxAutoComplete_SetSelectedIndex(self, index)
        self.selectedIndex = index
        for i = 1, maximumButtonCount do
            EditBoxAutoComplete_GetAutoCompleteButton(i):UnlockHighlight()
        end
        if index ~= 0 then
            EditBoxAutoComplete_GetAutoCompleteButton(index):LockHighlight()
        end
    end

    function EditBoxAutoComplete_GetSelectedIndex(self)
        return self.selectedIndex
    end

    function EditBoxAutoComplete_GetNumResults(self)
        return self.numResults
    end

    function EditBoxAutoComplete_UpdateResults(self, results, indexOffset)
        indexOffset = indexOffset or 0
        local totalReturns = #results - indexOffset
        local numReturns = math.min(totalReturns, maximumButtonCount)
        local maxWidth = 150

        for i = 1, numReturns do
            local button = EditBoxAutoComplete_GetAutoCompleteButton(i)
            local name = results[i + indexOffset]
            button.name = name
            if self.parent and self.parent.settings and self.parent.settings.renderSuggestionFN then
                button:SetText(self.parent.settings.renderSuggestionFN(name) or name)
            else
                button:SetText(name)
            end
            local fs = button:GetFontString()
            if fs then
                maxWidth = math.max(maxWidth, fs:GetStringWidth() + 30)
            end
            button:Enable()
            button:Show()
        end

        for i = numReturns + 1, (self.existingButtonCount or 1) do
            EditBoxAutoComplete_GetAutoCompleteButton(i):Hide()
        end

        if numReturns > 0 then
            if AutoCompleteInstructions then
                maxWidth = math.max(maxWidth, AutoCompleteInstructions:GetStringWidth() + 30)
            end
            self:SetHeight(numReturns * EditBoxAutoCompleteButton1:GetHeight() + 35)
            self:SetWidth(maxWidth)
            self:Show()
            EditBoxAutoComplete_SetSelectedIndex(self, 1)
        else
            self:Hide()
        end

        if totalReturns > maximumButtonCount then
            local button = EditBoxAutoComplete_GetAutoCompleteButton(maximumButtonCount)
            button:SetText(CONTINUED or "...")
            button:Disable()
            self.numResults = numReturns - 1
        else
            self.numResults = numReturns
        end
    end

    function EditBoxAutoComplete_IncrementSelection(editBox, up)
        local autoComplete = EditBoxAutoCompleteBox
        autoComplete.resultOffset = autoComplete.resultOffset or 0
        if not (autoComplete:IsShown() and autoComplete.parent == editBox) then
            return false
        end

        local selected = EditBoxAutoComplete_GetSelectedIndex(autoComplete)
        local num = EditBoxAutoComplete_GetNumResults(autoComplete)

        if up then
            local nextSel = selected - 1
            if nextSel < 1 then
                if autoComplete.resultOffset > 0 then
                    autoComplete.resultOffset = autoComplete.resultOffset - 1
                    EditBoxAutoComplete_UpdateResults(autoComplete, autoComplete.currentResults, autoComplete.resultOffset)
                    EditBoxAutoComplete_SetSelectedIndex(autoComplete, 1)
                else
                    EditBoxAutoComplete_SetSelectedIndex(autoComplete, num)
                end
            else
                EditBoxAutoComplete_SetSelectedIndex(autoComplete, nextSel)
            end
        else
            local nextSel = selected + 1
            if nextSel > num then
                if autoComplete.resultOffset + maximumButtonCount < #autoComplete.currentResults then
                    autoComplete.resultOffset = autoComplete.resultOffset + 1
                    EditBoxAutoComplete_UpdateResults(autoComplete, autoComplete.currentResults, autoComplete.resultOffset)
                    EditBoxAutoComplete_SetSelectedIndex(autoComplete, num)
                else
                    EditBoxAutoComplete_SetSelectedIndex(autoComplete, 1)
                end
            else
                EditBoxAutoComplete_SetSelectedIndex(autoComplete, nextSel)
            end
        end
        return true
    end

    function EditBoxAutoComplete_OnArrowPressed(self, key)
        if key == "UP" then
            return EditBoxAutoComplete_IncrementSelection(self, true)
        elseif key == "DOWN" then
            return EditBoxAutoComplete_IncrementSelection(self, false)
        end
        return false
    end

    function EditBoxAutoComplete_OnEnterPressed(self)
        local autoComplete = EditBoxAutoCompleteBox
        if not (autoComplete:IsShown() and autoComplete.parent == self) then
            return false
        end
        local selected = EditBoxAutoComplete_GetSelectedIndex(autoComplete)
        if selected and selected > 0 then
            local button = EditBoxAutoComplete_GetAutoCompleteButton(selected)
            if button and button:IsEnabled() then
                EditBoxAutoCompleteButton_OnClick(button)
                return true
            end
        end
        return false
    end

    function EditBoxAutoComplete_OnTextChanged(editBox, changedByUser)
        if not changedByUser or not editBox.settings then return end
        EditBoxAutoComplete_Update(editBox, editBox:GetText() or "", editBox:GetCursorPosition() or 0)
    end

    function EditBoxAutoComplete_Update(parent, text, cursorPosition)
        local self = EditBoxAutoCompleteBox
        if not self:IsShown() then
            self.currentResults = {}
            self.resultOffset = 0
        end

        local settings = parent.settings or {}
        local searchText = text

        if settings.perWord then
            local words = {}
            for word in string.gmatch(text, "([^%s]+)") do
                words[#words + 1] = word
            end
            searchText = words[#words] or ""
        end

        local activation = settings.activationChar or ""
        if activation ~= "" then
            if searchText:sub(1, #activation) ~= activation then
                EditBoxAutoComplete_HideIfAttachedTo(parent)
                return
            end
            searchText = searchText:sub(#activation + 1)
        end

        local minChars = settings.minChars or 0
        if #searchText < minChars then
            EditBoxAutoComplete_HideIfAttachedTo(parent)
            return
        end

        local results = GetResults(searchText, parent.valueList, settings.fuzzyMatch)

        if type(settings.suggestionBiasFN) == "function" and #results > 1 then
            table.sort(results, function(a, b)
                local ba = settings.suggestionBiasFN(a, searchText) or 0
                local bb = settings.suggestionBiasFN(b, searchText) or 0
                if ba ~= bb then return ba > bb end
                return a < b
            end)
        end

        self.currentResults = results
        self.resultOffset = 0
        self.parent = parent

        if #results == 0 then
            EditBoxAutoComplete_HideIfAttachedTo(parent)
            return
        end

        self:ClearAllPoints()
        self:SetPoint("BOTTOMLEFT", parent, "TOPLEFT", 0, 0)
        self:SetFrameStrata("DIALOG")
        EditBoxAutoComplete_UpdateResults(self, results, 0)
    end

    function EditBoxAutoComplete_OnChar(self)
        local autoComplete = EditBoxAutoCompleteBox
        return autoComplete:IsShown() and autoComplete.parent == self
    end

    function EditBoxAutoComplete_OnEscapePressed(self)
        local autoComplete = EditBoxAutoCompleteBox
        if autoComplete:IsShown() and autoComplete.parent == self then
            EditBoxAutoComplete_HideIfAttachedTo(self)
            return true
        end
        return false
    end

    function EditBoxAutoCompleteButton_OnClick(self)
        local autoComplete = self:GetParent()
        local editBox = autoComplete.parent
        if not editBox then return end

        local editBoxText = editBox:GetText() or ""
        local name = self.name or ""
        local settings = editBox.settings or {}
        local newSentence

        if settings.perWord then
            local words = {}
            for word in string.gmatch(editBoxText, "([^%s]+)") do
                words[#words + 1] = word
            end
            if #words > 0 then
                words[#words] = name
            else
                words[1] = name
            end
            newSentence = table.concat(words, " ")
            if settings.addSpace then
                newSentence = newSentence .. " "
            end
        else
            newSentence = name
            if settings.addSpace then
                newSentence = newSentence .. " "
            end
        end

        editBox:SetText(newSentence)
        editBox:SetCursorPosition(#newSentence)
        autoComplete:Hide()

        if type(settings.onSuggestionApplied) == "function" then
            pcall(settings.onSuggestionApplied, name)
        end
    end

    function SetupAutoComplete(editbox, valueList, maxButtonCount, settings)
        if not editbox then return end

        editbox.old_OnKeyDown = editbox.old_OnKeyDown or editbox:GetScript("OnKeyDown")

        local defaultsettings = {
            perWord = false,
            activationChar = "",
            closingChar = "",
            minChars = 0,
            fuzzyMatch = false,
            onSuggestionApplied = nil,
            renderSuggestionFN = nil,
            suggestionBiasFN = nil,
            interceptOnEnterPressed = false,
            addSpace = false,
            useTabToConfirm = false,
            useArrowButtons = false,
        }

        editbox.settings = defaultsettings
        if settings ~= nil then
            for k, v in pairs(settings) do
                editbox.settings[k] = v
            end
        end

        editbox.valueList = valueList or {}
        editbox.buttonCount = maxButtonCount or 10
        editbox.addHighlightedText = true

        EditBoxAutoCompleteBox:SetScript("OnHide", function(self)
            ChatEdit_GetNextTellTarget = old_ChatEdit_GetNextTellTarget
            TwitchEmotesResumeElvUIHistory(self.parent)
        end)

        editbox:HookScript("OnTabPressed", function(eb)
            if eb.settings.useTabToConfirm then
                EditBoxAutoComplete_OnEnterPressed(eb)
            else
                EditBoxAutoComplete_IncrementSelection(eb, IsShiftKeyDown())
            end
        end)

        if settings and settings.useArrowButtons then
            editbox:SetScript("OnKeyDown", function(eb, key)
                if key == "ENTER" and eb.settings.interceptOnEnterPressed then
                    if EditBoxAutoComplete_OnEnterPressed(eb) then
                        return
                    end
                end
                if EditBoxAutoComplete_OnArrowPressed(eb, key) then
                    TwitchEmotesPauseElvUIHistory(eb)
                elseif eb.old_OnKeyDown then
                    eb.old_OnKeyDown(eb, key)
                end
            end)
        end

        editbox:HookScript("OnTextChanged", function(eb, changedByUser)
            if not InChatMessagingLockdown() then
                EditBoxAutoComplete_OnTextChanged(eb, changedByUser)
            end
        end)

        editbox:HookScript("OnChar", function(eb, char)
            if char == eb.settings.closingChar
                and eb:GetUTF8CursorPosition() == #eb:GetText()
                and eb:GetUTF8CursorPosition() > 1 then
                EditBoxAutoComplete_OnEnterPressed(eb)
            else
                EditBoxAutoComplete_OnChar(eb)
            end
        end)

        editbox:HookScript("OnEditFocusLost", function(eb)
            if not EditBoxAutoCompleteBox.mouseInside then
                EditBoxAutoComplete_HideIfAttachedTo(eb)
            end
        end)

        editbox:HookScript("OnEscapePressed", EditBoxAutoComplete_OnEscapePressed)
    end

end -- end standalone lib install

-- ---------------------------------------------------------------------------
-- Helpers always available (work with our lib or Twitch's)
-- ---------------------------------------------------------------------------

function GSC_RenderSuggestionFN(text)
    local path = (GSC_defaultpack and GSC_defaultpack[text])
        or (TwitchEmotes_defaultpack and TwitchEmotes_defaultpack[text])
    if not path then
        return text
    end

    local purePath = path:match("(.*%.tga)") or path
    local animdata = (GSCTwitchEmotes_animation_metadata and GSCTwitchEmotes_animation_metadata[purePath])
        or (TwitchEmotes_animation_metadata and TwitchEmotes_animation_metadata[purePath])

    if animdata and type(GSC_BuildEmoteFrameStringWithDimensions) == "function" then
        local frame = GSC_BuildEmoteFrameStringWithDimensions(purePath, animdata, animdata.previewFrame or 0, 16, 16)
        return frame .. " " .. text
    end

    return "|T" .. purePath .. ":16:16|t " .. text
end

function GSC_BuildSuggestionList()
    local suggestions, seen = {}, {}

    if type(GSCTwitchEmotes_emotes) == "table" then
        for name in pairs(GSCTwitchEmotes_emotes) do
            if type(name) == "string" and not seen[name] then
                local disabled = type(GSCTwitchEmotes_Settings) == "table"
                    and type(GSCTwitchEmotes_Settings.disabledEmotes) == "table"
                    and GSCTwitchEmotes_Settings.disabledEmotes[name] == true
                if not disabled then
                    seen[name] = true
                    suggestions[#suggestions + 1] = name
                end
            end
        end
    end

    if type(AllTwitchEmoteNames) == "table" then
        for _, name in ipairs(AllTwitchEmoteNames) do
            if type(name) == "string" and not seen[name] then
                seen[name] = true
                suggestions[#suggestions + 1] = name
            end
        end
    end

    table.sort(suggestions)
    return suggestions
end

function GSC_InstallAutocomplete()
    if type(SetupAutoComplete) ~= "function" then return end

    local suggestions = GSC_BuildSuggestionList()
    local settings = {
        perWord = true,
        activationChar = ":",
        closingChar = ":",
        minChars = 2,
        fuzzyMatch = true,
        renderSuggestionFN = GSC_RenderSuggestionFN,
        interceptOnEnterPressed = true,
        addSpace = true,
        useTabToConfirm = false,
        useArrowButtons = true,
    }

    for i = 1, (NUM_CHAT_WINDOWS or 10) do
        local chat = _G["ChatFrame" .. i]
        if chat and chat.editBox then
            pcall(SetupAutoComplete, chat.editBox, suggestions, 20, settings)
        end
    end

    if ChatFrame1EditBox and ChatFrame1EditBox ~= (ChatFrame1 and ChatFrame1.editBox) then
        pcall(SetupAutoComplete, ChatFrame1EditBox, suggestions, 20, settings)
    end
end
