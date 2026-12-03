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
