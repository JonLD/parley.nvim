local M = {}

local DESC = "parley: buffers"

-- gitdir -> fs_event handle watching it for a change of HEAD
local watchers = {}
local reload_timer
local subscribed = false

local function reload_soon()
    reload_timer = reload_timer or assert(vim.uv.new_timer())
    reload_timer:stop()
    reload_timer:start(
        100,
        0,
        vim.schedule_wrap(function()
            require("parley.threads").reload()
        end)
    )
end

-- Git replaces HEAD by renaming a new file over it, so the folder is watched rather than the file.
local function watch(gitdir)
    if watchers[gitdir] then
        return
    end
    local handle = vim.uv.new_fs_event()
    if not handle then
        return
    end
    local ok = handle:start(gitdir, {}, function(err, filename)
        if not err and filename == "HEAD" then
            reload_soon()
        end
    end)
    if ok then
        watchers[gitdir] = handle
    else
        handle:close()
    end
end

local function unwatch_all()
    for _, handle in pairs(watchers) do
        handle:stop()
        handle:close()
    end
    watchers = {}
    if reload_timer then
        reload_timer:stop()
        reload_timer:close()
        reload_timer = nil
    end
end

-- Watches the git folder of every buffer that gets threads placed, so a change of branch reloads them.
local function watch_heads()
    if subscribed then
        return
    end
    subscribed = true
    require("parley.threads").on_change(function(event, _, buf)
        if event ~= "placed" or not buf then
            return
        end
        local info = require("parley.pane").of(buf)
        if info then
            watch(info.gitdir)
        end
    end)
end

-- The autocommands that attach code buffers and keep their threads saved, replacing any made before.
local function autocommands()
    local api = vim.api
    local threads = require("parley.threads")
    local group = api.nvim_create_augroup("Parley", { clear = false })
    for _, autocmd in ipairs(api.nvim_get_autocmds({ group = group })) do
        if autocmd.desc == DESC then
            api.nvim_del_autocmd(autocmd.id)
        end
    end
    local function on(event, callback)
        api.nvim_create_autocmd(event, { group = group, desc = DESC, callback = callback })
    end
    on("BufReadPost", function(ev)
        threads.attach(ev.buf)
    end)
    on("BufWinEnter", function(ev)
        if not threads.is_attached(ev.buf) then
            threads.attach(ev.buf)
        end
    end)
    on("BufWritePost", function(ev)
        threads.rebase(ev.buf)
    end)
    on("BufWipeout", function(ev)
        threads.detach(ev.buf)
        require("parley.pane").forget(ev.buf)
    end)
    on("VimLeavePre", function()
        unwatch_all()
        threads.flush()
    end)
end

--- Sets parley up, or replaces its settings, keys and autocommands when called again.
---@param opts? parley.Opts
function M.setup(opts)
    if vim.fn.has("nvim-0.10") == 0 then
        vim.notify_once("parley: parley.nvim needs Neovim 0.10 or later", vim.log.levels.ERROR, {
            title = "parley.nvim",
        })
        return
    end
    local config = require("parley.config")
    local threads = require("parley.threads")
    local dir = config.options.dir
    config.setup(opts)
    require("parley.view").setup()
    autocommands()
    watch_heads()
    require("parley.keys").setup()
    if config.options.dir ~= dir then
        threads.reload()
    end
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(buf) and not threads.is_attached(buf) then
            threads.attach(buf)
        end
    end
end

return setmetatable(M, {
    __index = function(_, key)
        return require("parley.actions")[key]
    end,
})
