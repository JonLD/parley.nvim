local M = {}

--- Whether `setup` has run, for :checkhealth.
M.did_setup = false

--- Sets parley up, or replaces its settings, keys and autocommands when called again.
---@param opts? parley.Opts
function M.setup(opts)
    if vim.fn.has("nvim-0.11") == 0 then
        vim.notify_once("parley: parley.nvim needs Neovim 0.11 or later", vim.log.levels.ERROR, {
            title = "parley.nvim",
        })
        return
    end
    local Config = require("parley.config")
    local dir = Config.dir
    Config.setup(opts)
    M.did_setup = true
    require("parley.view").setup()
    require("parley.attach").setup()
    require("parley.watch").setup()
    require("parley.forge").setup()
    require("parley.keys").setup()
    require("parley.agent").setup()
    if Config.dir ~= dir then
        require("parley.threads").reload()
    end
    require("parley.attach").all()
end

return setmetatable(M, {
    __index = function(_, key)
        return require("parley.actions")[key]
    end,
})
