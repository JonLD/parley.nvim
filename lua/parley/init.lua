local M = {}

--- Whether `setup` has run, for :checkhealth.
M.did_setup = false

local DESC = "parley: buffers"

-- The autocommands that attach code buffers and keep their threads saved, replacing any made before.
local function autocommands()
    local api = vim.api
    local pane = require("parley.pane")
    local threads = require("parley.threads")
    local watch = require("parley.watch")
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
        -- The checkout may have moved to another branch since the buffer's pane was last resolved.
        pane.forget(ev.buf)
        threads.attach(ev.buf)
    end)
    on("BufWinEnter", function(ev)
        if not threads.is_attached(ev.buf) then
            threads.attach(ev.buf)
        end
    end)
    -- Only a write of the buffer's own file is the text its threads are saved against; `:write other.lua` is not.
    on("BufWritePost", function(ev)
        if pane.same_file(ev.match, api.nvim_buf_get_name(ev.buf)) then
            threads.rebase(ev.buf)
        end
    end)
    -- A buffer given another name (:saveas, :file) shows the threads of that name.
    on("BufFilePost", function(ev)
        pane.forget(ev.buf)
        if not threads.attach(ev.buf) then
            threads.detach(ev.buf)
        end
    end)
    -- An unloaded buffer has no text for its threads to be on. It is attached and tracked again when it is read.
    on("BufUnload", function(ev)
        threads.detach(ev.buf)
        watch.release(ev.buf)
    end)
    on("BufDelete", function(ev)
        watch.release(ev.buf)
    end)
    on("BufWipeout", function(ev)
        threads.detach(ev.buf)
        pane.forget(ev.buf)
        watch.release(ev.buf)
    end)
    on("VimLeavePre", function()
        require("parley.view.thread_buf").push_all()
        threads.flush()
        watch.stop_all()
    end)
    -- Diffview reuses a revision's buffer, so the next entry can show it in the other pane, where BufWinEnter finds it
    -- attached already. A buffer is attached again only when what diffview says of it changed.
    api.nvim_create_autocmd("User", {
        group = group,
        desc = DESC,
        pattern = "DiffviewDiffBufWinEnter",
        callback = function()
            for _, buf in ipairs(pane.diffview_bufs()) do
                if pane.recheck(buf) and not threads.attach(buf) and threads.is_attached(buf) then
                    threads.detach(buf)
                    require("parley.view").refresh(true)
                end
            end
        end,
    })
end

--- Sets parley up, or replaces its settings, keys and autocommands when called again.
---@param opts? parley.Opts
function M.setup(opts)
    if vim.fn.has("nvim-0.11") == 0 then
        vim.notify_once("parley: parley.nvim needs Neovim 0.11 or later", vim.log.levels.ERROR, {
            title = "parley.nvim",
        })
        return
    end
    local config = require("parley.config")
    local threads = require("parley.threads")
    local dir = config.options.dir
    config.setup(opts)
    M.did_setup = true
    require("parley.view").setup()
    autocommands()
    require("parley.watch").setup()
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
