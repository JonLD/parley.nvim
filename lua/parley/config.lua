---@class parley.config: parley.Config
local M = {}

--- What `setup` takes: any of the options, each merged over its default.
---@class parley.Opts
---@field dir? string|fun(info: parley.FolderInfo): string
---@field save_delay_ms? integer
---@field bars? "kind"|"author"
---@field keys? parley.KeysOpts
---@field agent? parley.AgentOpts

---@class parley.AgentOpts
---@field send? fun(prompt: string): boolean, string|nil
---@field focus? boolean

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
---@field agent parley.AgentOpts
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
    agent = {
        -- How a prompt reaches Claude. nil: typed into claudecode.nvim's
        -- Claude terminal. A function(prompt) returning true, or false
        -- and why not, replaces that, for another agent or terminal.
        send = nil,
        -- Whether the default sender shows and focuses the Claude
        -- terminal after typing the prompt, and focuses one it starts.
        focus = false,
    },
}

---@type parley.Config?
local options

--- What the last `setup` found wrong with the options it was given; `:checkhealth parley` lists them.
---@type { key: string, msg: string }[]
M.issues = {}

--- Replaces each wrong value in `opts` with its default and records an issue for it.
---@param opts parley.Config
local function check(opts)
    local fresh = vim.deepcopy(defaults)

    ---@param key string
    ---@param ok boolean
    ---@param expected string
    ---@param value any
    local function expect(key, ok, expected, value)
        if not ok then
            table.insert(M.issues, { key = key, msg = ("expected %s, got %s"):format(expected, vim.inspect(value)) })
        end
        return ok
    end

    local dir = opts.dir
    if
        not expect(
            "dir",
            dir == nil or type(dir) == "string" or type(dir) == "function",
            "a folder name or a function",
            dir
        )
    then
        opts.dir = fresh.dir
    end

    local delay = opts.save_delay_ms
    if
        not expect(
            "save_delay_ms",
            type(delay) == "number" and delay >= 0,
            "a number of milliseconds, 0 or more",
            delay
        )
    then
        opts.save_delay_ms = fresh.save_delay_ms
    end

    local bars = opts.bars
    if not expect("bars", bars == "kind" or bars == "author", '"kind" or "author"', bars) then
        opts.bars = fresh.bars
    end

    local agent = opts.agent
    if not expect("agent", type(agent) == "table", "a table", agent) then
        opts.agent = fresh.agent
    else
        if not expect("agent.send", agent.send == nil or type(agent.send) == "function", "a function", agent.send) then
            agent.send = fresh.agent.send
        end
        if not expect("agent.focus", type(agent.focus) == "boolean", "true or false", agent.focus) then
            agent.focus = fresh.agent.focus
        end
    end

    if not expect("keys", type(opts.keys) == "table", "a table of keys", opts.keys) then
        opts.keys = fresh.keys
        return
    end
    for name in pairs(fresh.keys) do
        local key = opts.keys[name]
        if not expect("keys." .. name, type(key) == "string" and key ~= "" or key == false, "a key or false", key) then
            opts.keys[name] = fresh.keys[name]
        end
    end
end

--- Deep-merges `opts` over the defaults, checks the result, stores it as the settings and returns it. Wrong values
--- are replaced by their defaults and reported in one notification.
---@param opts? parley.Opts
---@return parley.Config
function M.setup(opts)
    options = vim.tbl_deep_extend("force", {}, vim.deepcopy(defaults), opts or {})
    M.issues = {}
    check(options)
    if #M.issues > 0 then
        local lines = { "invalid options, defaults used instead:" }
        for _, issue in ipairs(M.issues) do
            table.insert(lines, ("opts.%s: %s"):format(issue.key, issue.msg))
        end
        require("parley.util").error(table.concat(lines, "\n"))
    end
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
