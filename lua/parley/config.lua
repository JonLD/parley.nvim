---@class parley.config: parley.Config
local M = {}

--- What `setup` takes: any of the options, each merged over its default.
---@class parley.Opts
---@field dir? string|fun(info: parley.FolderInfo): string
---@field save_delay_ms? integer
---@field bars? "kind"|"author"
---@field keys? parley.KeysOpts

---@class parley.KeysOpts
---@field down? string|false
---@field up? string|false
---@field fold_toggle? string|false
---@field fold_open? string|false
---@field fold_close? string|false

---@class parley.Keys
---@field down string|false
---@field up string|false
---@field fold_toggle string|false
---@field fold_open string|false
---@field fold_close string|false

---@class parley.Config
---@field dir nil|string|fun(info: parley.FolderInfo): string
---@field save_delay_ms integer
---@field bars "kind"|"author"
---@field keys parley.Keys
local defaults = {
    -- Where thread files go. nil: stdpath("data") .. "/parley", with
    -- "<repo>/<branch>" below it. A string: that base folder, with
    -- "<repo>/<branch>" below it. A function(info) returning the folder
    -- itself, where info = { root, branch, repo_slug, branch_slug }.
    dir = nil,
    -- milliseconds to wait after the last edit of a thread before writing
    -- its file
    save_delay_ms = 500,
    -- what the bar left of a thread is coloured by: "kind" (AI or MR) or
    -- "author"
    bars = "kind",
    -- Keys mapped in attached code buffers and thread buffers; false
    -- turns one off.
    keys = {
        -- next line, stepping into and out of threads
        down = "j",
        -- previous line, stepping into and out of threads
        up = "k",
        -- open or close the thread under the cursor
        fold_toggle = "za",
        -- open the thread under the cursor
        fold_open = "zo",
        -- close the thread under the cursor
        fold_close = "zc",
    },
}

---@type parley.Config?
local options

--- Deep-merges `opts` over the defaults, stores the result as the settings and returns it.
---@param opts? parley.Opts
---@return parley.Config
function M.setup(opts)
    options = vim.tbl_deep_extend("force", {}, vim.deepcopy(defaults), opts or {})
    return options
end

--- Options are read and written on the module itself; the first access runs `setup()` with the defaults.
setmetatable(M, {
    __index = function(_, key)
        options = options or M.setup()
        return options[key]
    end,
    __newindex = function(_, key, value)
        options = options or M.setup()
        options[key] = value
    end,
})

return M
