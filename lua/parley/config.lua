---@class parley.config: parley.Config
local M = {}

--- What `setup` takes: any of the options, each merged over its default.
---@class parley.Opts
---@field dir? string|fun(info: parley.FolderInfo): string
---@field save_delay_ms? integer
---@field bars? "kind"|"author"
---@field keys? parley.KeysOpts
---@field agent? parley.AgentOpts
---@field forge? parley.ForgeOpts

--- Where a host's token comes from: a function(host) giving it, deciding by the host, or a command printing it. At
--- the top of `forge.token` a command must hold "{host}"; in a table of hosts it need not, and a value may also be
--- the token itself.
---@alias parley.TokenSource (fun(host: string): string|nil)|string[]

---@class parley.ForgeOpts
---@field token? parley.TokenSource|table<string, string|parley.TokenSource>
---@field hosts? table<string, string>
---@field auto_fetch? boolean
---@field post? "pending"|"comment"
---@field review_list? "auto"|"picker"|"question"

---@class parley.ForgeConfig
---@field token parley.TokenSource|table<string, string|parley.TokenSource>|nil
---@field hosts table<string, string>
---@field auto_fetch boolean
---@field post "pending"|"comment"
---@field review_list "auto"|"picker"|"question"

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
---@field forge parley.ForgeConfig
local defaults = {
    -- Where thread files go. nil: stdpath("data") .. "/parley", with
    -- "<repo>/<branch>" below it. A string: that base folder, with
    -- "<repo>/<branch>" below it. A function(info) returning the folder
    -- itself, where info = { root, branch, repo_slug, branch_slug }.
    dir = nil,
    -- milliseconds to wait after the last edit of a thread before writing
    -- its file
    save_delay_ms = 500,
    -- what the bar left of a thread is coloured by: "kind" (AI or
    -- review) or "author"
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
    forge = {
        -- The token for a forge's API, always tied to a host. nil: the
        -- one in the forge's own environment variable, if it reads one. A
        -- function(host) returning it, which must decide by the host. A
        -- command, a list of strings with "{host}" for the host, printing
        -- it; it runs once a session per host, so it can read a keyring,
        -- as GitLab's glab does with
        -- { "glab", "config", "get", "token", "--host", "{host}" }. A
        -- table of hosts to the token, a function or a command.
        token = nil,
        -- The forge of each host it cannot tell by name, as
        -- { ["code.example.com"] = "gitlab" }.
        hosts = {},
        -- Whether opening a file fetches the review threads of its
        -- branch's merge request, once per branch a session.
        auto_fetch = true,
        -- Where a post goes: "pending" adds it to your pending review,
        -- seen by no one else until you submit the review with
        -- :Parley submit; "comment" posts it at once, for everyone.
        -- :Parley post pending and :Parley post comment choose once.
        post = "pending",
        -- How :Parley submit lists your pending comments before you
        -- choose Comment, Approve or Request changes: "picker" in a
        -- snacks.nvim picker, each comment's text in its preview;
        -- "question" in a confirm() question; "auto" the picker when
        -- snacks.nvim is installed, else the question.
        review_list = "auto",
    },
}

---@type parley.Config?
local options

--- What the last `setup` found wrong with the options it was given; `:checkhealth parley` lists them.
---@type { key: string, msg: string }[]
M.issues = {}

-- Why `forge.review_list = "picker"` is not followed.
local NO_SNACKS = 'opts.forge.review_list is "picker", but snacks.nvim cannot be loaded: :Parley submit asks with a '
    .. "question instead"

local TOKEN_FORMS = "a function, a command with {host} in it, or a table of hosts to a token, a function or a command"

--- Whether `value` is a command: a list of one or more strings.
---@param value any
---@return boolean
local function is_command(value)
    if type(value) ~= "table" or #value == 0 or not vim.islist(value) then
        return false
    end
    for _, item in ipairs(value) do
        if type(item) ~= "string" then
            return false
        end
    end
    return true
end

--- Whether `value` fits `forge.token`: nil, a function, a command with `{host}` in it, or a table of hosts to a
--- token, a function or a command. A token, or a command for no host in particular, is not tied to a host.
---@param value any
---@return boolean
local function token_option(value)
    if value == nil or type(value) == "function" then
        return true
    elseif is_command(value) then
        return vim.iter(value):any(function(item)
            return item:find("{host}", 1, true) ~= nil
        end)
    elseif type(value) ~= "table" then
        return false
    end
    for host, source in pairs(value) do
        local ok = type(source) == "string" or type(source) == "function" or is_command(source)
        if type(host) ~= "string" or not ok then
            return false
        end
    end
    return true
end

--- Replaces each wrong value in `opts` with its default and records an issue for it.
---@param opts parley.Config
local function check(opts)
    local fresh = vim.deepcopy(defaults)

    ---@param key string
    ---@param ok boolean
    ---@param expected string
    ---@param value any
    ---@param secret? boolean the value may hold a token, so only its type is told
    local function expect(key, ok, expected, value, secret)
        if not ok then
            local got = secret and ("a " .. type(value)) or vim.inspect(value)
            table.insert(M.issues, { key = key, msg = ("expected %s, got %s"):format(expected, got) })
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

    local forge = opts.forge
    if not expect("forge", type(forge) == "table", "a table", forge, true) then
        opts.forge = fresh.forge
    else
        if not expect("forge.token", token_option(forge.token), TOKEN_FORMS, forge.token, true) then
            forge.token = fresh.forge.token
        end
        local hosts_ok = type(forge.hosts) == "table"
        for host, name in pairs(hosts_ok and forge.hosts or {}) do
            hosts_ok = hosts_ok and type(host) == "string" and type(name) == "string"
        end
        if not expect("forge.hosts", hosts_ok, "a table of hosts to forge names", forge.hosts) then
            forge.hosts = fresh.forge.hosts
        end
        if not expect("forge.auto_fetch", type(forge.auto_fetch) == "boolean", "true or false", forge.auto_fetch) then
            forge.auto_fetch = fresh.forge.auto_fetch
        end
        if
            not expect(
                "forge.post",
                forge.post == "pending" or forge.post == "comment",
                '"pending" or "comment"',
                forge.post
            )
        then
            forge.post = fresh.forge.post
        end
        local list = forge.review_list
        local lists = { auto = true, picker = true, question = true }
        if not expect("forge.review_list", lists[list] == true, '"auto", "picker" or "question"', list) then
            forge.review_list = fresh.forge.review_list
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
--- are replaced by their defaults and reported in one notification. `forge.review_list = "picker"` without snacks is
--- kept, and warned of.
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
    -- A right value that cannot be followed: kept, and not an issue.
    if options.forge.review_list == "picker" and not require("parley.forge.review_list").has_snacks() then
        require("parley.util").warn(NO_SNACKS)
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
