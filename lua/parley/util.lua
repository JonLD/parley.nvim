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

--- Asks a yes or no question, blocking until it is answered; only yes is yes, and no is the default. `confirm()`
--- answers itself with its default in Neovim without a UI, so there the answer is read as a key, and anything but "y"
--- is no.
---@param question string
---@return boolean
function M.ask(question)
    if #vim.api.nvim_list_uis() > 0 then
        return vim.fn.confirm(question, "&Yes\n&No", 2) == 1
    end
    vim.api.nvim_echo({ { question .. " (y/n) ", "Question" } }, false, {})
    local ok, key = pcall(vim.fn.getcharstr)
    vim.api.nvim_echo({ { "" } }, false, {})
    return ok and key:lower() == "y"
end

--- Asks `question` with `buttons`, each with "&" before its key, blocking until it is answered, and gives the index of
--- the button chosen, or nil when none was (<Esc>). The last button is the default. Without a UI, as in `ask`, the
--- answer is read as a key: a button's key chooses it, any other key none.
---@param question string
---@param buttons string[]
---@return integer|nil
function M.choose(question, buttons)
    if #vim.api.nvim_list_uis() > 0 then
        local index = vim.fn.confirm(question, table.concat(buttons, "\n"), #buttons)
        return index > 0 and index or nil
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

local said = {}

--- As `error`, the first time `msg` comes up in this Neovim only.
---@param msg string
function M.error_once(msg)
    if not said[msg] then
        said[msg] = true
        M.error(msg)
    end
end

return M
