--[[
The Program tab: a list of Lua programs, a full-screen editor with a Lua
keyboard, and running them in the sandbox.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local Notification = require("ui/widget/notification")
local PathChooser = require("ui/widget/pathchooser")
local RenderText = require("ui/rendertext")
local TextViewer = require("ui/widget/textviewer")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = ffiutil.template
local Screen = Device.screen

local LuaInputText = require("mathpad.ui.luakeyboard")
local Sandbox = require("mathpad.sandbox")
local Safe = require("mathpad.ui.safe")

local function isFile(p) return p and lfs.attributes(p, "mode") == "file" end
local function isDir(p) return p and lfs.attributes(p, "mode") == "directory" end

local HELP = _([[
Programs are written in Lua and run inside MathPad.

What they can use
• print(…) writes its values separated by spaces; printf(format, …) works like string.format; fmt(x, digits) formats a number.
• input("prompt") asks for a value (a number when it looks like one, otherwise text).
• plot(f, …) draws functions on the Graph tab: Lua functions like function(x) return x^2 end, or expressions like "sin(x)". point(x, y, label) marks a point.
• The calculator: diff, integrate, solve, limit, taylor, sum, simplify, expand, factor, det, inv, gcd, isprime, … They work on exact values: expr("x^2+1"), num("1/3"), var("x"). Strings are read as expressions: diff("x^3", "x"). solve returns a list of the solutions.
• Exact values combine with + − * / ^ and compare with < and >. e:value() gives a decimal number, e:subs("x", 2) substitutes.
• sin, cos, sqrt, ln, … work on numbers (in radians) and on exact values.
• The usual math, string and table libraries.

Functions you define (function hyp(a, b) … end) can be used on the Calc tab after the program has run. Turn on “Run when MathPad opens” in the program's menu to have them every time.

Programs cannot read or write files or run commands. A program that runs longer than the time limit, or uses too much memory, is stopped.]])

-- Program list ------------------------------------------------------------------------------

local ProgramList = InputContainer:extend{
    width = nil,
    height = nil,
    tab = nil,
}

function ProgramList:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.name_face = Font:getFace("NotoSans-Bold.ttf", 17)
    self.desc_face = Font:getFace("x_smallinfofont", 14)
    self.run_face = Font:getFace("cfont", 22)
    self.row_height = math.floor(Screen:scaleBySize(58))
    self.offset = 0
    local range = function() return self.dimen end
    self.ges_events = {
        TapProgram = { GestureRange:new{ ges = "tap", range = range } },
        HoldProgram = { GestureRange:new{ ges = "hold", range = range } },
        HoldReleaseProgram = { GestureRange:new{ ges = "hold_release", range = range } },
        SwipeProgram = { GestureRange:new{ ges = "swipe", range = range } },
    }
end

function ProgramList:getSize() return Geom:new{ w = self.width, h = self.height } end

function ProgramList:perPage() return math.max(1, math.floor(self.height / self.row_height)) end

function ProgramList:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, Blitbuffer.COLOR_WHITE)
    local files = self.tab:programs()
    local pad = math.floor(Screen:scaleBySize(12))
    local runW = math.floor(Screen:scaleBySize(64))
    if #files == 0 then
        local text = _("No programs yet. Tap New, or Examples to get a few to start from.")
        local TextBoxWidget = require("ui/widget/textboxwidget")
        local box = TextBoxWidget:new{ text = text, face = self.desc_face, width = self.width - 4 * pad,
            fgcolor = Blitbuffer.COLOR_DARK_GRAY }
        box:paintTo(bb, x + 2 * pad, y + math.floor(self.height / 3))
        box:free()
        return
    end
    local n = self:perPage()
    if self.offset >= #files then self.offset = math.max(0, #files - n) end
    for i = 1, n do
        local f = files[self.offset + i]
        if not f then break end
        local ry = y + (i - 1) * self.row_height
        local nh, nasc = self.name_face.ftsize:getHeightAndAscender()
        local dh, dasc = self.desc_face.ftsize:getHeightAndAscender()
        local top = ry + math.floor((self.row_height - nh - dh) / 2)
        local name = f.name
        if self.tab.app:get("autorun", {})[f.name] then name = name .. "  ⟳" end
        RenderText:renderUtf8Text(bb, x + pad, top + nasc, self.name_face, name, true, false,
            Blitbuffer.COLOR_BLACK, self.width - runW - 2 * pad)
        RenderText:renderUtf8Text(bb, x + pad, top + nh + dasc, self.desc_face, f.description or "", true, false,
            Blitbuffer.COLOR_DARK_GRAY, self.width - runW - 2 * pad)
        -- run button
        local bx = x + self.width - runW
        bb:paintRect(bx, ry + 6, 1, self.row_height - 12, Blitbuffer.COLOR_LIGHT_GRAY)
        local rw = RenderText:sizeUtf8Text(0, runW, self.run_face, "▶", true, false).x
        local rh, rasc = self.run_face.ftsize:getHeightAndAscender()
        RenderText:renderUtf8Text(bb, bx + math.floor((runW - rw) / 2), ry + math.floor((self.row_height - rh) / 2 + rasc),
            self.run_face, "▶", true, false, Blitbuffer.COLOR_BLACK)
        bb:paintRect(x, ry + self.row_height - 1, self.width, 1, Blitbuffer.COLOR_LIGHT_GRAY)
    end
    if #files > n then
        local text = T(_("%1–%2 of %3 · swipe for more"), self.offset + 1, math.min(#files, self.offset + n), #files)
        local h, asc = self.desc_face.ftsize:getHeightAndAscender()
        RenderText:renderUtf8Text(bb, x + pad, y + self.height - math.ceil(h) + asc - 2, self.desc_face, text,
            true, false, Blitbuffer.COLOR_DARK_GRAY)
    end
end
Safe.guardPaint(ProgramList)

function ProgramList:refresh()
    if not self.dimen.x then return end
    self:paintTo(Screen.bb, self.dimen.x, self.dimen.y)
    UIManager:setDirty(nil, "ui", self.dimen)
end

function ProgramList:fileAt(pos)
    local i = math.floor((pos.y - self.dimen.y) / self.row_height) + 1
    if i > self:perPage() then return nil end
    return self.tab:programs()[self.offset + i], pos.x - self.dimen.x
end

function ProgramList:onTapProgram(_, ges)
    local f, px = self:fileAt(ges.pos)
    if not f then return true end
    if px > self.width - Screen:scaleBySize(64) then
        Safe.call(self.tab.runFile, self.tab, f.name)
    else
        Safe.call(self.tab.openEditor, self.tab, f.name)
    end
    return true
end

function ProgramList:onHoldProgram(_, ges)
    local f = self:fileAt(ges.pos)
    self.hold_handled = true
    if f then self.tab:programMenu(f.name) end
    return true
end

function ProgramList:onHoldReleaseProgram()
    if self.hold_handled then
        self.hold_handled = nil
        return true
    end
    return false
end

function ProgramList:onSwipeProgram(_, ges)
    local n = self:perPage()
    local total = #self.tab:programs()
    if ges.direction == "north" or ges.direction == "west" then
        if self.offset + n < total then self.offset = self.offset + n end
    elseif ges.direction == "south" or ges.direction == "east" then
        self.offset = math.max(0, self.offset - n)
    end
    self:refresh()
    return true
end

-- Program tab -----------------------------------------------------------------------------

local ProgramTab = VerticalGroup:extend{
    app = nil,
    width = nil,
    height = nil,
}

function ProgramTab:init()
    self.buttons = ButtonTable:new{
        width = self.width,
        zero_sep = true,
        buttons = { {
            { text = _("New"), callback = Safe.wrap(function() self:newProgram() end) },
            { text = _("Examples"), callback = Safe.wrap(function() self:copyExamples(true) end) },
            { text = _("Folder…"), callback = Safe.wrap(function() self:chooseFolder() end) },
            { text = _("Help"), callback = function()
                UIManager:show(TextViewer:new{ title = _("Programs"), text = HELP, justified = false })
            end },
        } },
    }
    self.list = ProgramList:new{
        width = self.width,
        height = self.height - self.buttons:getSize().h,
        tab = self,
    }
    self[1] = self.list
    self[2] = self.buttons
end

-- Files --------------------------------------------------------------------------------------

function ProgramTab:folder()
    local dir = self.app:get("programs_dir")
    if not dir then
        if isDir("/mnt/onboard/code") then
            dir = "/mnt/onboard/code/mathpad"
        else
            dir = require("datastorage"):getFullDataDir() .. "/mathpad-programs"
        end
    end
    if not isDir(dir) then
        util.makePath(dir)
        if isDir(dir) and not self.app:get("examples_copied") then
            self:copyExamples(false, dir)
        end
    end
    return dir
end

function ProgramTab:pathOf(name) return self:folder() .. "/" .. name end

local function description(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local first = f:read("*l")
    f:close()
    if first then
        local d = first:match("^%-%-%s*(.-)%s*$")
        if d and d ~= "" then return d end
    end
    return nil
end

function ProgramTab:programs()
    local dir = self:folder()
    local list = {}
    if isDir(dir) then
        for name in lfs.dir(dir) do
            if name:match("%.lua$") and isFile(dir .. "/" .. name) then
                list[#list + 1] = { name = name, description = description(dir .. "/" .. name) }
            end
        end
    end
    table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
    return list
end

function ProgramTab:read(name)
    return util.readFromFile(self:pathOf(name), "rb") or ""
end

function ProgramTab:write(name, code)
    local f, err = io.open(self:pathOf(name), "wb")
    if not f then
        UIManager:show(InfoMessage:new{ text = T(_("Could not save %1:\n%2"), name, err or "") })
        return false
    end
    f:write(code)
    f:close()
    return true
end

function ProgramTab:copyExamples(announce, dir)
    dir = dir or self:folder()
    local src = self.app.plugin_dir .. "/examples"
    local copied = 0
    if isDir(src) then
        for name in lfs.dir(src) do
            if name:match("%.lua$") and not isFile(dir .. "/" .. name) then
                local code = util.readFromFile(src .. "/" .. name, "rb")
                local f = code and io.open(dir .. "/" .. name, "wb")
                if f then
                    f:write(code)
                    f:close()
                    copied = copied + 1
                end
            end
        end
    end
    self.app:set("examples_copied", true)
    if announce then
        UIManager:show(Notification:new{ text = copied > 0 and T(_("Added %1 example programs"), copied)
            or _("The examples are already there") })
        self.list:refresh()
    end
end

local function cleanName(name)
    name = util.trim(name or "")
    if name == "" or name:find("/") then return nil end
    if not name:match("%.lua$") then name = name .. ".lua" end
    return name
end

function ProgramTab:askName(title, okText, initial, callback)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = initial or "",
        input_hint = "name.lua",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = okText, is_enter_default = true, callback = function()
                local name = cleanName(dialog:getInputText())
                if not name then
                    UIManager:show(Notification:new{ text = _("Enter a file name without /") })
                    return
                end
                UIManager:close(dialog)
                callback(name)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function ProgramTab:newProgram()
    self:askName(_("New program"), _("Create"), "", function(name)
        if isFile(self:pathOf(name)) then
            UIManager:show(InfoMessage:new{ text = T(_("%1 already exists."), name) })
            return
        end
        self:write(name, "-- " .. name:gsub("%.lua$", "") .. "\n\n")
        self.list:refresh()
        self:openEditor(name)
    end)
end

function ProgramTab:programMenu(name)
    local autorun = self.app:get("autorun", {})
    local dialog
    local function item(text, fn)
        return { { text = text, align = "left", callback = function()
            UIManager:close(dialog)
            fn()
        end } }
    end
    dialog = ButtonDialog:new{
        title = name,
        title_align = "left",
        buttons = {
            item(_("Run"), function() self:runFile(name) end),
            item(_("Edit"), function() self:openEditor(name) end),
            item(autorun[name] and _("✓ Run when MathPad opens") or _("Run when MathPad opens"), function()
                autorun[name] = not autorun[name] or nil
                self.app:set("autorun", autorun)
                self.list:refresh()
            end),
            item(_("Rename…"), function()
                self:askName(_("Rename"), _("Rename"), name, function(new)
                    if isFile(self:pathOf(new)) then
                        UIManager:show(InfoMessage:new{ text = T(_("%1 already exists."), new) })
                        return
                    end
                    os.rename(self:pathOf(name), self:pathOf(new))
                    if autorun[name] then
                        autorun[name] = nil
                        autorun[new] = true
                        self.app:set("autorun", autorun)
                    end
                    self.list:refresh()
                end)
            end),
            item(_("Duplicate…"), function()
                self:askName(_("Duplicate as"), _("Save"), name:gsub("%.lua$", "") .. "-copy.lua", function(new)
                    if isFile(self:pathOf(new)) then
                        UIManager:show(InfoMessage:new{ text = T(_("%1 already exists."), new) })
                        return
                    end
                    self:write(new, self:read(name))
                    self.list:refresh()
                end)
            end),
            item(_("Delete"), function()
                UIManager:show(ConfirmBox:new{
                    text = T(_("Delete %1?"), name),
                    ok_text = _("Delete"),
                    ok_callback = function()
                        os.remove(self:pathOf(name))
                        autorun[name] = nil
                        self.app:set("autorun", autorun)
                        self.list:refresh()
                    end,
                })
            end),
        },
    }
    UIManager:show(dialog)
end

function ProgramTab:chooseFolder()
    UIManager:show(PathChooser:new{
        title = _("Long-press a folder to choose it"),
        path = self:folder(),
        select_directory = true,
        select_file = false,
        onConfirm = function(dir)
            self.app:set("programs_dir", dir)
            self.list.offset = 0
            self.list:refresh()
        end,
    })
end

-- Running ------------------------------------------------------------------------------------

function ProgramTab:sandbox()
    if not self.sb then
        self.sb = Sandbox.new(self.app.session, {
            timeLimit = self.app:get("time_limit", 10),
            memoryLimitKB = 128 * 1024,
        })
    end
    self.sb.timeLimit = self.app:get("time_limit", 10)
    return self.sb
end

-- Run code; `after` gets the final state (for showing output).
function ProgramTab:run(code, name, after)
    local sb = self:sandbox()
    -- a fresh message each time: a closed widget has freed its text buffer
    local function showBusy()
        local busy = InfoMessage:new{ text = _("Running…"), dismissable = false }
        UIManager:show(busy)
        UIManager:forceRePaint()
        return busy
    end
    local busy = showBusy()
    local elapsed = 0
    local t0 = os.clock()
    local st = sb:run(code, name)
    elapsed = elapsed + (os.clock() - t0)
    UIManager:close(busy)
    local function continue(state)
        if state.state == "input" then
            local dialog
            dialog = InputDialog:new{
                title = state.prompt ~= "" and state.prompt or _("Input"),
                description = state.output ~= "" and state.output:sub(-300) or nil,
                input = "",
                buttons = { {
                    { text = _("Stop"), id = "close", callback = function()
                        UIManager:close(dialog)
                        continue(sb:resume(nil))
                    end },
                    { text = _("OK"), is_enter_default = true, callback = function()
                        local value = dialog:getInputText()
                        UIManager:close(dialog)
                        local again = showBusy()
                        local t1 = os.clock()
                        local nextState = sb:resume(value)
                        elapsed = elapsed + (os.clock() - t1)
                        UIManager:close(again)
                        continue(nextState)
                    end },
                } },
            }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
            return
        end
        state.elapsed = elapsed
        after(state)
    end
    continue(st)
end

function ProgramTab:runFile(name)
    local code = self:read(name)
    self:run(code, name, function(st) self:showOutput(name, st) end)
end

function ProgramTab:showOutput(name, st, editor)
    local text = st.output or ""
    local title
    if st.state == "done" then
        title = T(_("%1 · done in %2 s"), name, string.format("%.2f", st.elapsed or 0))
    elseif st.state == "stopped" then
        title = st.error or _("Stopped")
    else
        title = T(_("%1 · error"), name)
        text = text .. (text ~= "" and "\n" or "") .. "⚠ " .. tostring(st.error)
    end
    if text == "" then text = _("(nothing printed)") end
    local hasGraph = (st.plots and #st.plots > 0) or (st.points and #st.points > 0)
    if hasGraph then
        self.app:programPlots(st.plots, st.points, name)
    end
    local viewer
    local row = {}
    if st.state == "error" and st.line then
        row[#row + 1] = { text = T(_("Go to line %1"), st.line), callback = function()
            viewer:onClose()
            if editor and self.editor == editor then
                editor._input_widget:goToLine(st.line)
            else
                self:openEditor(name, st.line)
            end
        end }
    end
    if hasGraph then
        row[#row + 1] = { text = _("Show graph"), callback = function()
            viewer:onClose()
            if self.editor then UIManager:close(self.editor) end
            self.app:switchTab(2)
        end }
    end
    row[#row + 1] = { text = _("Copy"), callback = function()
        Device.input.setClipboardText(text)
        UIManager:show(Notification:new{ text = _("Output copied") })
    end }
    row[#row + 1] = { text = _("Run again"), callback = function()
        viewer.close_callback = nil
        viewer:onClose()
        if editor and self.editor == editor then
            self:runEditor()
        else
            self:runFile(name)
        end
    end }
    viewer = TextViewer:new{
        title = title,
        text = text,
        text_type = "code",
        justified = false,
        buttons_table = { row },
        add_default_buttons = true,
        close_callback = function()
            if editor and self.editor == editor and self.restore_keyboard then
                self.restore_keyboard()
            end
        end,
    }
    UIManager:show(viewer)
end

-- Run the programs marked “Run when MathPad opens” (quietly).
function ProgramTab:runAutorun()
    for name in pairs(self.app:get("autorun", {})) do
        if isFile(self:pathOf(name)) then
            local sb = self:sandbox()
            local st = sb:run(self:read(name), name)
            if st.state == "input" then sb:resume(nil) end
            if st.state == "error" then
                logger.warn("mathpad: autorun", name, st.error)
            end
        end
    end
end

-- Editor -----------------------------------------------------------------------------------

function ProgramTab:hideKeyboard()
    local editor = self.editor
    if editor and editor:isKeyboardVisible() then
        editor:toggleKeyboard(false)
        return function()
            if self.editor == editor and not editor:isKeyboardVisible() then
                editor:toggleKeyboard(true)
            end
        end
    end
    return function() end
end

function ProgramTab:saveEditor()
    if self.editor and self.editor_name then
        return self:write(self.editor_name, self.editor:getInputText())
    end
    return true
end

function ProgramTab:runEditor()
    self:saveEditor()
    local restore = self:hideKeyboard()
    self.restore_keyboard = restore
    local editor = self.editor
    self:run(self.editor:getInputText(), self.editor_name, function(st)
        self:showOutput(self.editor_name, st, editor)
    end)
end

function ProgramTab:openEditor(name, line)
    local code = self:read(name)
    local dialog
    local autosave = function() self:saveEditor() end
    dialog = InputDialog:new{
        title = T(_("Lua · %1"), name),
        title_bar_left_icon = "appbar.menu",
        title_bar_left_icon_tap_callback = function() self:editorMenu() end,
        input = code,
        input_face = Font:getFace("smallinfont", self.app:get("code_font_size", 18)),
        inputtext_class = LuaInputText,
        para_direction_rtl = false,
        auto_para_direction = false,
        fullscreen = true,
        condensed = true,
        allow_newline = true,
        cursor_at_end = line == nil,
        add_nav_bar = true,
        scroll_by_pan = true,
        edited_callback = function(edited)
            if not edited then return end
            UIManager:unschedule(autosave)
            UIManager:scheduleIn(2, autosave)
        end,
        buttons = { {
            { text = _("Close"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = "⇤", callback = function() dialog._input_widget:dedentLine() end },
            { text = "⇥", callback = function() dialog._input_widget:indentLine() end },
            { text = _("Run ▶"), callback = Safe.wrap(function() self:runEditor() end) },
        } },
    }
    local orig = dialog.onCloseWidget
    dialog.onCloseWidget = function(this, ...)
        UIManager:unschedule(autosave)
        if self.editor == this then
            self:saveEditor()
            self.editor = nil
            self.editor_name = nil
            self.list:refresh()
        end
        return orig(this, ...)
    end
    self.editor = dialog
    self.editor_name = name
    UIManager:show(dialog)
    dialog:onShowKeyboard()
    if line then dialog._input_widget:goToLine(line) end
end

function ProgramTab:editorMenu()
    local restore = self:hideKeyboard()
    local dialog
    local function item(text, fn)
        return { text = text, align = "left", callback = function()
            UIManager:close(dialog)
            fn()
        end }
    end
    local sizes = { 14, 16, 18, 20, 22 }
    local current = self.app:get("code_font_size", 18)
    local sizeRow = {}
    for _, s in ipairs(sizes) do
        sizeRow[#sizeRow + 1] = { text = (s == current and "✓ " or "") .. s, callback = function()
            UIManager:close(dialog)
            self.app:set("code_font_size", s)
            local name = self.editor_name
            UIManager:close(self.editor)
            self:openEditor(name)
        end }
    end
    local limits = { 5, 10, 30, 60 }
    local limitRow = {}
    local currentLimit = self.app:get("time_limit", 10)
    for _, s in ipairs(limits) do
        limitRow[#limitRow + 1] = { text = (s == currentLimit and "✓ " or "") .. s .. " s", callback = function()
            UIManager:close(dialog)
            self.app:set("time_limit", s)
            restore()
        end }
    end
    dialog = ButtonDialog:new{
        title = T(_("Program: %1\nFont size and time limit:"), self.editor_name),
        title_align = "left",
        tap_close_callback = restore,
        buttons = {
            sizeRow,
            limitRow,
            { item(_("Help"), function()
                UIManager:show(TextViewer:new{ title = _("Programs"), text = HELP, justified = false,
                    close_callback = restore })
            end) },
        },
    }
    UIManager:show(dialog)
end

return ProgramTab
