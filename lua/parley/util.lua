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
