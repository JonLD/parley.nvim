-- Sending threads to Claude, and which threads are with it.
local Config = require("parley.config")
local ThreadBuf = require("parley.view.thread_buf")
local Threads = require("parley.threads")
local Util = require("parley.util")

local M = {}

local api = vim.api

local NO_SESSION = "no Claude session: start one with :ClaudeCode"
local PROMPT = "Answer parley threads %s, using the parley skill."

-- The Claude terminal the default sender last handed a prompt to; its closing ends Claude's turn.
local terminal ---@type integer|nil
local did_setup = false

--- Whether the thread waits for Claude: an AI thread, not resolved and not with Claude, with an unsent reply that is
--- not blank or whose last comment is "You"'s.
---@param thread parley.Thread
---@return boolean
function M.waiting(thread)
    if thread.kind ~= "ai" or thread.resolved or thread.rt.with_agent then
        return false
    end
    if thread.reply and table.concat(thread.reply, "\n"):find("%S") then
        return true
    end
    local last = thread.comments[#thread.comments]
    return last ~= nil and last.author == "You"
end

--- claudecode.nvim's terminal module, when it is loaded.
local function claudecode()
    local term = package.loaded["claudecode.terminal"]
    if type(term) == "table" and type(term.get_active_terminal_bufnr) == "function" then
        return term
    end
    return nil
end

--- claudecode.nvim's Claude terminal buffer, when one is running.
---@return integer|nil
function M.session()
    local term = claudecode()
    if not term then
        return nil
    end
    local ok, buf = pcall(term.get_active_terminal_bufnr)
    if ok and type(buf) == "number" and api.nvim_buf_is_valid(buf) then
        return buf
    end
    return nil
end

--- The default sender: types `prompt` into claudecode.nvim's Claude terminal, and submits it.
---@param prompt string
---@return boolean sent, string|nil why_not
function M.terminal_send(prompt)
    local buf = M.session()
    if not buf then
        return false, NO_SESSION
    end
    local term = assert(claudecode())
    if not did_setup then
        M.setup()
    end
    terminal = buf
    local ok, sent = pcall(term.send_to_terminal, prompt)
    if ok and sent then
        return true
    end
    return false, "the Claude terminal did not take the prompt"
end

--- Claude's turn ended: no thread is with Claude any longer.
function M.stopped()
    for _, dir in ipairs(Threads.dirs()) do
        for _, thread in ipairs(Threads.all(dir)) do
            Threads.set_with_agent(thread, false)
        end
    end
end

--- Sends the AI threads among `threads` that are not resolved to Claude: each reply becomes a sent comment, and a
--- thread with none is sent as it is. They are with Claude until it answers them or its turn ends. False, with a
--- warning, when nothing was sent; then only the sent comments stay.
---@param threads parley.Thread[]
---@return boolean
function M.send(threads)
    ThreadBuf.push_all()
    local list = {}
    for _, thread in ipairs(threads) do
        thread = Threads.get(thread.rt.dir, thread.id)
        if thread and thread.kind == "ai" and not thread.resolved then
            table.insert(list, thread)
        end
    end
    if #list == 0 then
        Util.warn("nothing to send to Claude")
        return false
    end
    table.sort(list, function(a, b)
        return a.id < b.id
    end)

    local send = Config.agent.send
    if not send then
        if not M.session() then
            Util.warn(NO_SESSION)
            return false
        end
        send = M.terminal_send
    end

    local ids = {}
    for _, thread in ipairs(list) do
        Threads.send_reply(thread)
        table.insert(ids, thread.id)
    end
    for _, thread in ipairs(list) do
        Threads.set_with_agent(thread, true)
    end

    local ok, sent, why = pcall(send, PROMPT:format(table.concat(ids, " ")))
    if ok and sent then
        return true
    end
    Util.warn(ok and (why or "Claude did not take the prompt") or ("agent.send failed: %s"):format(sent))
    for _, thread in ipairs(list) do
        Threads.set_with_agent(thread, false)
    end
    return false
end

--- Clears every thread's "with Claude" when the Claude terminal last sent to closes.
function M.setup()
    did_setup = true
    api.nvim_create_autocmd("TermClose", {
        group = api.nvim_create_augroup("parley.agent", { clear = true }),
        desc = "parley: Claude terminal closed",
        callback = function(ev)
            if terminal and ev.buf == terminal then
                terminal = nil
                M.stopped()
            end
        end,
    })
end

return M
