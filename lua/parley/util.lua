local M = {}

-- The title shows where a notifier plugin draws one; plain `vim.notify` drops it, so the prefix stays too.
---@param msg string
---@param level? integer a `vim.log.levels` value, INFO by default
function M.notify(msg, level)
    vim.notify("parley: " .. msg, level or vim.log.levels.INFO, { title = "parley.nvim" })
end

---@param msg string
function M.warn(msg)
    M.notify(msg, vim.log.levels.WARN)
end

---@param msg string
function M.error(msg)
    M.notify(msg, vim.log.levels.ERROR)
end

--- Asks `question` with `buttons`, each with "&" before its key, blocking until it is answered, and gives the index of
--- the button chosen, or nil when none was (<Esc>, or <C-c>, which makes `confirm()` raise). The last button is the
--- default. `confirm()` answers itself with its default in Neovim without a UI, so there the answer is read as a key: a
--- button's key chooses it, any other key none.
---@param question string
---@param buttons string[]
---@return integer|nil
function M.choose(question, buttons)
    if #vim.api.nvim_list_uis() > 0 then
        local ok, index = pcall(vim.fn.confirm, question, table.concat(buttons, "\n"), #buttons)
        return ok and index > 0 and index or nil
    end
    local labels = vim.tbl_map(function(button)
        return (button:gsub("&", ""))
    end, buttons)
    vim.api.nvim_echo({ { ("%s (%s) "):format(question, table.concat(labels, "/")), "Question" } }, false, {})
    local ok, key = pcall(vim.fn.getcharstr)
    vim.api.nvim_echo({ { "" } }, false, {})
    if not ok then
        return nil
    end
    for index, button in ipairs(buttons) do
        local letter = button:match("&(.)")
        if letter and letter:lower() == key:lower() then
            return index
        end
    end
end

--- Asks a yes or no question with `choose`; only Yes is yes, and No is the default.
---@param question string
---@return boolean
function M.ask(question)
    return M.choose(question, { "&Yes", "&No" }) == 1
end

-- The height in lines of the window `edit` opens, where the editor has room for it.
local EDIT_HEIGHT = 15

---@class parley.EditOpts
---@field title string
---@field footer string how to finish
---@field lines? string[] the text it opens with

--- Asks for text of several lines in a scratch window, a markdown buffer in a float across the foot of the editor, with
--- `opts.title` and `opts.footer`, holding `opts.lines` when given. The buffer opens as changed, so `:x`, `ZZ` and
--- `:wq` always write it, and `:q` or `:close` must be forced. Calls `done` once, on the next turn of the loop, when
--- the window ends or its buffer leaves it: with the lines last written when nothing was changed since, else nil (`:q!`
--- with changes not written). The buffer is wiped and the window closed then.
---@param opts parley.EditOpts
---@param done fun(lines: string[]|nil)
function M.edit(opts, done)
    local api = vim.api
    local buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(buf, ("parley-edit://%d"):format(buf))
    vim.bo[buf].buftype = "acwrite"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].filetype = "markdown"
    if opts.lines then
        api.nvim_buf_set_lines(buf, 0, -1, false, opts.lines)
    end
    vim.bo[buf].modified = true
    -- The rows above the command line, less the borders.
    local room = vim.o.lines - vim.o.cmdheight - 2
    local height = math.max(1, math.min(EDIT_HEIGHT, room))
    local win = api.nvim_open_win(buf, true, {
        relative = "editor",
        row = math.max(0, room - height),
        col = 0,
        width = vim.o.columns,
        height = height,
        style = "minimal",
        border = { "", "─", "", "", "", "─", "", "" },
        title = (" %s "):format(opts.title),
        footer = (" %s "):format(opts.footer),
    })
    vim.wo[win].winhighlight = "NormalFloat:Normal"
    vim.wo[win].wrap = true

    local group = api.nvim_create_augroup(("parley.edit.%d"):format(buf), { clear = true })
    local written ---@type string[]|nil
    local ended = false
    local function finish()
        if ended then
            return
        end
        ended = true
        local saved = api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified
        pcall(api.nvim_del_augroup_by_id, group)
        vim.schedule(function()
            pcall(api.nvim_buf_delete, buf, { force = true })
            if api.nvim_win_is_valid(win) then
                pcall(api.nvim_win_close, win, true)
            end
            done(saved and written or nil)
        end)
    end
    api.nvim_create_autocmd("BufWriteCmd", {
        group = group,
        buffer = buf,
        desc = "parley: edit written",
        callback = function()
            written = api.nvim_buf_get_lines(buf, 0, -1, false)
            vim.bo[buf].modified = false
        end,
    })
    api.nvim_create_autocmd("WinClosed", {
        group = group,
        pattern = tostring(win),
        desc = "parley: edit closed",
        callback = finish,
    })
    api.nvim_create_autocmd("BufWipeout", {
        group = group,
        buffer = buf,
        desc = "parley: edit wiped",
        callback = finish,
    })
    vim.schedule(function()
        if api.nvim_get_current_win() == win then
            vim.cmd.startinsert()
        end
    end)
end

local said = {}

--- As `error`, the first time `msg` comes up in this Neovim only.
---@param msg string
function M.error_once(msg)
    if not said[msg] then
        said[msg] = true
        M.error(msg)
    end
end

--- `s` on one line: each control character, a line break or tab say, made a space.
---@param s string
---@return string
function M.flat(s)
    return (s:gsub("%c", " "))
end

--- Whether snacks.nvim and its picker can be required; under lazy.nvim, requiring snacks loads it.
---@return boolean
function M.has_snacks()
    local ok, snacks = pcall(require, "snacks")
    if not ok or type(snacks) ~= "table" then
        return false
    end
    local found, picker = pcall(function()
        return snacks.picker
    end)
    return found and type(picker) == "table" and type(picker.pick) == "function"
end

return M
