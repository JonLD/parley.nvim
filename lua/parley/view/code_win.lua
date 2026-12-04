-- The threads shown in one code window: the floats laid over the rows reserved for them, where each sits, and the
-- extmarks that reserve the rows.
local Highlights = require("parley.view.highlights")
local Keys = require("parley.keys")
local Render = require("parley.view.render")
local ThreadBuf = require("parley.view.thread_buf")
local Threads = require("parley.threads")
local Workarounds = require("parley.view.workarounds")

local api = vim.api
local fn = vim.fn

local STATUSCOLUMN = "%{%v:lua.require'parley.view.thread_buf'.bar()%}"

---@class parley.CodeWin
---@field win integer
---@field buf integer the buffer the window showed when its rows were reserved
---@field ns integer extmarks shown in `win` only
---@field floats table<string, integer> thread id -> float window
---@field cfg table<string, vim.api.keyset.win_config> thread id -> config last set
---@field pos table<string, { line: integer, off: integer, rows: integer }> thread id -> where its rows sit
---@field tick? integer the buffer's changedtick when `pos` was worked out
---@field marks integer[] extmark ids, in line order
---@field mark_rows table<integer, { n: integer, above: boolean }> extmark id -> rows it reserves
---@field textoff? integer the text column its floats were last placed at
local CW = {}
CW.__index = CW

local wins = {} ---@type table<integer, parley.CodeWin>

--- The object for code window `win`, or nil.
---@return parley.CodeWin|nil
function CW.get(win)
    return wins[win]
end

--- The object for code window `win`, made when missing and reset when the window shows another buffer than it was
--- made for.
---@return parley.CodeWin
function CW.ensure(win)
    local buf = api.nvim_win_get_buf(win)
    local self = wins[win]
    if not self then
        self = setmetatable({
            win = win,
            buf = buf,
            ns = Workarounds.take_namespace(win),
            floats = {},
            cfg = {},
            pos = {},
            marks = {},
            mark_rows = {},
        }, CW)
        wins[win] = self
    elseif self.buf ~= buf then
        if api.nvim_buf_is_valid(self.buf) then
            api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
        end
        self:close_floats()
        self.pos, self.marks, self.mark_rows, self.buf = {}, {}, {}, buf
    end
    return self
end

--- Whether the buffer's text has changed since `pos` was worked out, so its line numbers may name lines that are
--- gone. An undo can move the cursor, and so place the floats, before the change that lays them out again.
---@return boolean
function CW:stale()
    return self.tick ~= nil and api.nvim_buf_is_valid(self.buf) and api.nvim_buf_get_changedtick(self.buf) ~= self.tick
end

--- The live objects, by window. Read-only to callers.
---@return table<integer, parley.CodeWin>
function CW.all()
    return wins
end

--- The object whose float `float` is, or nil when it is not one of ours.
---@return parley.CodeWin|nil
function CW.of_float(float)
    for _, self in pairs(wins) do
        for _, f in pairs(self.floats) do
            if f == float then
                return self
            end
        end
    end
    return nil
end

--- Closes the objects whose window is gone.
function CW.sweep()
    for win, self in pairs(wins) do
        if not api.nvim_win_is_valid(win) then
            self:close()
        end
    end
end

---@private
function CW:close_floats()
    for id, float in pairs(self.floats) do
        if api.nvim_win_is_valid(float) then
            pcall(api.nvim_win_close, float, true)
        end
        self.floats[id] = nil
    end
    self.cfg = {}
end

--- Closes its floats, clears its rows, gives back its namespace and forgets it. Does nothing once it is closed.
function CW:close()
    if wins[self.win] ~= self then
        return
    end
    self:close_floats()
    if api.nvim_buf_is_valid(self.buf) then
        api.nvim_buf_clear_namespace(self.buf, self.ns, 0, -1)
    end
    Workarounds.give_namespace(self.ns)
    wins[self.win] = nil
end

--- The float showing `thread`, or nil.
---@return integer|nil
function CW:float(thread)
    local float = self.floats[thread.id]
    return float and api.nvim_win_is_valid(float) and float or nil
end

--- The float showing `thread`, opened hidden when there is none.
---@return integer
function CW:open_float(thread)
    local float = self.floats[thread.id]
    if float and api.nvim_win_is_valid(float) then
        return float
    end
    float = api.nvim_open_win(ThreadBuf.ensure(thread), false, {
        relative = "win",
        win = self.win,
        row = 0,
        col = 0,
        width = 20,
        height = 1,
        style = "minimal",
        -- The right side of the box; the left is the bar in its 'statuscolumn'.
        border = { "", "", "", "│", "", "", "", "" },
        focusable = false,
        zindex = 30,
        hide = true,
        noautocmd = true,
    })
    local options = vim.tbl_extend("force", {
        wrap = true,
        linebreak = true,
        breakindent = true,
        scrolloff = 0,
        sidescrolloff = 0,
        winfixbuf = true,
        statuscolumn = STATUSCOLUMN,
        winhighlight = "Normal:ParleyBody,NormalNC:ParleyBody,NormalFloat:ParleyBody,EndOfBuffer:ParleyBody,FloatBorder:"
            .. Highlights.kind(thread.kind).line_hl,
    }, Workarounds.float_options())
    for name, value in pairs(options) do
        api.nvim_set_option_value(name, value, { win = float, scope = "local" })
    end
    Keys.thread(api.nvim_win_get_buf(float))
    self.floats[thread.id] = float
    self.cfg[thread.id] = nil
    return float
end

--- How wide its thread boxes are: its text's width, or its buffer's 'textwidth' when that is set and narrower.
---@param info vim.fn.getwininfo.ret.item its window's info
---@return integer
function CW:width(info)
    local width = info.width - info.textoff
    local textwidth = vim.bo[self.buf].textwidth
    if textwidth > 0 then
        width = math.min(width, textwidth)
    end
    return math.max(width, 10)
end

--- How wide its floats are: a box's width less the float's right border.
---@param info vim.fn.getwininfo.ret.item its window's info
---@return integer
function CW:float_width(info)
    return self:width(info) - 1
end

--- The virtual lines under each line of its buffer that has threads, opening floats for the open threads and
--- noting where each sits.
---@return table<integer, table> line -> virtual lines
function CW:blocks()
    local by_line, lines = Threads.by_line(self.buf)
    local info = fn.getwininfo(self.win)[1]
    local width, float_width = self:width(info), self:float_width(info)
    local blocks, shown = {}, {}
    self.pos = {}
    self.tick = api.nvim_buf_get_changedtick(self.buf)
    for _, line in ipairs(lines) do
        local virt = {}
        -- The open thread whose box still needs its bottom edge.
        local open
        for _, thread in ipairs(by_line[line]) do
            local first, last = Threads.range(self.buf, thread)
            local outdated = Threads.outdated(self.buf, thread)
            if thread.rt.collapsed then
                if open then
                    table.insert(virt, Render.footer(open, width))
                    open = nil
                end
                table.insert(virt, Render.summary(thread, width, first, last, outdated))
            else
                local float = self:open_float(thread)
                shown[thread.id] = true
                api.nvim_win_set_config(float, { width = float_width })
                local rows = api.nvim_win_text_height(float, {}).all
                table.insert(virt, Render.header(thread, width, open ~= nil, first, last, outdated))
                self.pos[thread.id] = { line = line, off = #virt, rows = rows }
                for _ = 1, rows do
                    table.insert(virt, { { (" "):rep(width), "ParleyBody" } })
                end
                open = thread
            end
        end
        if open then
            table.insert(virt, Render.footer(open, width))
        end
        blocks[line] = virt
    end
    for id, float in pairs(self.floats) do
        if not shown[id] then
            if api.nvim_win_is_valid(float) then
                pcall(api.nvim_win_close, float, true)
            end
            self.floats[id], self.cfg[id] = nil, nil
        end
    end
    return blocks
end

--- Sets its virtual lines, reusing its extmarks so nothing flickers. Line 0 is above the first line.
---@param blocks table<integer, table> line -> virtual lines
function CW:reserve(blocks)
    local lines = vim.tbl_keys(blocks)
    table.sort(lines)
    local ids, mark_rows = {}, {}
    for i, line in ipairs(lines) do
        local virt = blocks[line]
        local above = line == 0
        local id = api.nvim_buf_set_extmark(self.buf, self.ns, math.max(line - 1, 0), 0, {
            id = self.marks[i],
            virt_lines = virt,
            virt_lines_above = above,
        })
        ids[i] = id
        mark_rows[id] = { n = #virt, above = above }
    end
    for i = #lines + 1, #self.marks do
        api.nvim_buf_del_extmark(self.buf, self.ns, self.marks[i])
    end
    self.marks, self.mark_rows = ids, mark_rows
end

--- Rows of ours reserved under `line`.
---@return integer
function CW:rows_below(line)
    local rows = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(self.buf, self.ns, { line - 1, 0 }, { line - 1, -1 }, {})) do
        local reserved = self.mark_rows[mark[1]]
        if reserved and not reserved.above then
            rows = rows + reserved.n
        end
    end
    return rows
end

--- Rows of ours drawn before the text of `line`, or 0 when the window shows another buffer than they were reserved in.
---@return integer
function CW:rows_above(line)
    if self.buf ~= api.nvim_win_get_buf(self.win) then
        return 0
    end
    local total = 0
    for _, mark in ipairs(api.nvim_buf_get_extmarks(self.buf, self.ns, 0, -1, {})) do
        local rows = self.mark_rows[mark[1]]
        if rows and (rows.above or mark[2] + 1 < line) then
            total = total + rows.n
        end
    end
    return total
end

--- Sets the config of the float for thread `id`, unless it already has it.
---@param id string
---@param float integer
---@param cfg vim.api.keyset.win_config
function CW:configure(id, float, cfg)
    local old = self.cfg[id]
    if cfg.hide then
        if not (old and old.hide) then
            api.nvim_win_set_config(float, { hide = true })
            self.cfg[id] = cfg
        end
        return
    end
    if
        old
        and not old.hide
        and old.row == cfg.row
        and old.col == cfg.col
        and old.width == cfg.width
        and old.height == cfg.height
    then
        return
    end
    api.nvim_win_set_config(float, cfg)
    self.cfg[id] = cfg
end

--- Forgets the config last set on the float for thread `id`, so the next `configure` sets all of it.
function CW:forget_config(id)
    self.cfg[id] = nil
end

--- Records the text column its floats are placed at.
---@param textoff integer
function CW:set_textoff(textoff)
    self.textoff = textoff
end

return CW
