-- Attaches code buffers to their threads as they are read, written, renamed and unloaded, and saves the threads on exit.
local Pane = require("parley.pane")
local Threads = require("parley.threads")
local Watch = require("parley.watch")

local M = {}

local DESC = "parley: buffers"

--- The autocommands that attach code buffers and keep their threads saved, replacing any made before.
function M.setup()
    local api = vim.api
    local group = api.nvim_create_augroup("parley.attach", { clear = true })
    local function on(event, callback)
        api.nvim_create_autocmd(event, { group = group, desc = DESC, callback = callback })
    end
    on("BufReadPost", function(ev)
        -- The checkout may have moved to another branch since the buffer's pane was last resolved.
        Pane.forget(ev.buf)
        Threads.attach(ev.buf)
    end)
    on("BufWinEnter", function(ev)
        if not Threads.is_attached(ev.buf) then
            Threads.attach(ev.buf)
        end
    end)
    -- Only a write of the buffer's own file is the text its threads are saved against; `:write other.lua` is not.
    on("BufWritePost", function(ev)
        if Pane.same_file(ev.match, api.nvim_buf_get_name(ev.buf)) then
            Threads.rebase(ev.buf)
        end
    end)
    -- A buffer given another name (:saveas, :file) shows the threads of that name. Diffview names a revision's buffer
    -- before its text is in it, so a buffer that is neither a file buffer nor attached is left to BufWinEnter.
    on("BufFilePost", function(ev)
        if Pane.is_file(ev.buf) or Threads.is_attached(ev.buf) then
            Pane.forget(ev.buf)
            if not Threads.attach(ev.buf) then
                Threads.detach(ev.buf)
            end
        end
    end)
    -- An unloaded buffer has no text for its threads to be on. It is attached and tracked again when it is read.
    on("BufUnload", function(ev)
        Threads.detach(ev.buf)
        Watch.release(ev.buf)
    end)
    on("BufDelete", function(ev)
        Watch.release(ev.buf)
    end)
    on("BufWipeout", function(ev)
        Threads.detach(ev.buf)
        Pane.forget(ev.buf)
        Watch.release(ev.buf)
    end)
    on("VimLeavePre", function()
        require("parley.view.thread_buf").push_all()
        Threads.flush()
        Watch.stop_all()
    end)
    -- Diffview reuses a revision's buffer, so the next entry can show it in the other pane, where BufWinEnter finds it
    -- attached already. A buffer is attached again only when what diffview says of it changed. Diffview sets a pane's
    -- window options, 'diff' among them, after BufWinEnter and before this event, so the rows that line the two sides
    -- up are measured again here.
    api.nvim_create_autocmd("User", {
        group = group,
        desc = DESC,
        pattern = "DiffviewDiffBufWinEnter",
        callback = function()
            for _, buf in ipairs(Pane.diffview_bufs()) do
                if Pane.recheck(buf) and not Threads.attach(buf) and Threads.is_attached(buf) then
                    Threads.detach(buf)
                end
            end
            require("parley.view").refresh(true)
        end,
    })
end

--- Attaches every loaded buffer that is not attached yet.
function M.all()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_loaded(buf) and not Threads.is_attached(buf) then
            Threads.attach(buf)
        end
    end
end

return M
