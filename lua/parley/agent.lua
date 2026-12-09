-- Sending threads to Claude, and which threads are with it.
local Config = require("parley.config")
local Format = require("parley.format")
local ThreadBuf = require("parley.view.thread_buf")
local Threads = require("parley.threads")
local Util = require("parley.util")

local M = {}

local api = vim.api
local uv = vim.uv or vim.loop

local NOT_INSTALLED = "claudecode.nvim is not installed: install it to send threads to Claude, or set agent.send"
local NO_TERMINAL = "no Claude terminal is running"
local CLOSED = "the Claude terminal closed before Claude was ready; nothing was sent"
local TIMED_OUT = "Claude did not start in time; the threads stay waiting"
local PROMPT = "Answer parley threads %s, using the parley skill."
-- The skill's command in Claude Code. The short name finds the skill however it was installed: Claude Code takes it
-- for the plugin's `/parley:parley` too.
local SKILL_COMMAND = "/parley"

-- How often a start checks whether Claude is ready, and how long it waits, in milliseconds.
local READY_CHECK_MS = 100
local READY_TIMEOUT_MS = 30000
-- claudecode.nvim's connection is the only sign it gives that Claude has started, but Claude Code connects while it
-- is still starting up, and text typed before its input box is drawn is lost. So the prompt goes this long after the
-- connection is first seen. claudecode itself waits its connection_wait_delay, 600 ms by default, after a connection
-- before it sends that Claude an @ mention.
local SETTLE_MS = 1000

-- The Claude terminal the default sender last handed a prompt to, or started; its closing ends Claude's turn.
local terminal ---@type integer|nil
local did_setup = false

---@class parley.AgentStart
---@field buf integer the Claude terminal that was started
---@field timer uv.uv_timer_t checks every READY_CHECK_MS ms whether Claude is ready
---@field started integer when the terminal was started, in `uv.now()` milliseconds
---@field connected? integer when Claude was first seen connected, while it stays connected
---@field threads parley.Thread[] the threads to send Claude once it is ready

-- The Claude terminal the default sender started, while it waits for Claude to be ready for the prompt.
local starting ---@type parley.AgentStart|nil

--- Whether the thread waits for Claude: an AI thread, not resolved and not with Claude, with an unsent reply that is
--- not blank or whose last comment is "You"'s.
---@param thread parley.Thread
---@return boolean
function M.waiting(thread)
    if thread.kind ~= "ai" or thread.resolved or thread.rt.with_agent then
        return false
    end
    if Format.has_reply(thread) then
        return true
    end
    local last = thread.comments[#thread.comments]
    return last ~= nil and last.author == Format.OWN_AUTHORS.you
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

--- Whether claudecode.nvim is loaded, so the default sender can start Claude when no terminal is running. It reads
--- `package.loaded` only, and never loads claudecode.
---@return boolean
function M.available()
    local main = package.loaded["claudecode"]
    return claudecode() ~= nil and type(main) == "table" and type(main.is_claude_connected) == "function"
end

--- Loads claudecode.nvim for a send that finds no Claude terminal; under lazy.nvim, requiring it loads the plugin and
--- runs its setup. Only that send calls this, so parley loads claudecode only when the user sends. An optional plugin
--- found with `pcall(require, ...)`, as sidekick's `lua/sidekick/cli/picker/init.lua` finds a picker.
---@return boolean available
local function load_claudecode()
    pcall(require, "claudecode")
    pcall(require, "claudecode.terminal")
    return M.available()
end

--- Whether claudecode.nvim has Claude connected to it.
---@return boolean
local function connected()
    if not M.available() then
        return false
    end
    local ok, yes = pcall(package.loaded["claudecode"].is_claude_connected)
    return ok and yes == true
end

--- The default sender: types `prompt` into claudecode.nvim's Claude terminal after the parley skill's slash command,
--- and submits it. With `agent.focus`, claudecode then shows the terminal and focuses it.
---@param prompt string
---@return boolean sent, string|nil why_not
function M.terminal_send(prompt)
    local buf = M.session()
    if not buf then
        return false, NO_TERMINAL
    end
    local term = assert(claudecode())
    if not did_setup then
        M.setup()
    end
    terminal = buf
    -- The slash command loads the skill with the prompt, saving Claude a step, but only as the first thing in Claude's
    -- input: after text already typed there it is read as words, and Claude loads the skill itself. The trailing
    -- newline makes claudecode send the text as one bracketed paste, so the Enter it adds after the paste's end is
    -- read as a key press: plain text and its Enter in one write are read as typing too fast to be keys when Claude
    -- has just started, and the Enter then adds a line instead of submitting. Claude drops the trailing newline.
    local text = SKILL_COMMAND .. " " .. prompt .. "\n"
    local ok, sent = pcall(term.send_to_terminal, text, Config.agent.focus and { focus = true } or nil)
    if ok and sent then
        return true
    end
    return false, "the Claude terminal did not take the prompt"
end

---@param threads parley.Thread[]
---@return string
local function prompt_for(threads)
    local ids = {}
    for _, thread in ipairs(threads) do
        table.insert(ids, thread.id)
    end
    table.sort(ids)
    return PROMPT:format(table.concat(ids, " "))
end

---@param threads parley.Thread[]
local function unmark(threads)
    for _, thread in ipairs(threads) do
        Threads.set_with_agent(thread, false)
    end
end

--- Ends the wait for the Claude terminal that was started. With `why`, nothing is sent: it is the warning, and the
--- threads that waited are no longer with Claude.
---@param why? string
---@return parley.Thread[] threads the threads that waited
local function finish(why)
    local s = assert(starting)
    starting = nil
    if not s.timer:is_closing() then
        s.timer:stop()
        s.timer:close()
    end
    if why then
        Util.warn(why)
        unmark(s.threads)
    end
    return s.threads
end

--- Run every READY_CHECK_MS ms while a started Claude terminal is waited on: sends the prompt once Claude has been
--- connected for SETTLE_MS ms, and gives up when the terminal is gone or READY_TIMEOUT_MS ms have passed.
local function check()
    local s = starting
    if not s then
        return
    end
    if M.session() ~= s.buf then
        finish(CLOSED)
        return
    end
    local now = uv.now()
    if connected() then
        s.connected = s.connected or now
        if now - s.connected >= SETTLE_MS then
            local threads = finish()
            local sent, why = M.terminal_send(prompt_for(threads))
            if not sent then
                Util.warn(why or "Claude did not take the prompt")
                unmark(threads)
            end
        end
    else
        s.connected = nil
        if now - s.started >= READY_TIMEOUT_MS then
            finish(TIMED_OUT)
        end
    end
end

--- Starts claudecode.nvim's Claude terminal, focused only with `agent.focus`, to send `threads` once Claude is ready.
---@param threads parley.Thread[]
---@return boolean started, string|nil why_not
local function start_claude(threads)
    local term = assert(claudecode())
    if not did_setup then
        M.setup()
    end
    local ok, err = pcall(Config.agent.focus and term.open or term.ensure_visible)
    local buf = M.session()
    if not ok then
        return false, ("claudecode.nvim could not start Claude: %s"):format(err)
    elseif not buf then
        return false, "claudecode.nvim started no Claude terminal"
    end
    terminal = buf
    local timer = assert(uv.new_timer())
    starting = { buf = buf, timer = timer, started = uv.now(), threads = threads }
    timer:start(READY_CHECK_MS, READY_CHECK_MS, vim.schedule_wrap(check))
    return true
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
--- thread with none is sent as it is. They are with Claude until it answers them or its turn ends. With the default
--- sender and no Claude terminal running, a terminal is started and the prompt typed once Claude is ready; a send
--- while that start waits joins its prompt. False, with a warning, when nothing was sent; then only the sent comments
--- stay.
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
    if not send and not starting and not M.session() and not M.available() and not load_claudecode() then
        Util.warn(NOT_INSTALLED)
        return false
    end

    for _, thread in ipairs(list) do
        Threads.send_reply(thread)
    end
    for _, thread in ipairs(list) do
        Threads.set_with_agent(thread, true)
    end

    if not send then
        if starting then
            local queued = {}
            for _, thread in ipairs(starting.threads) do
                queued[thread.rt.dir .. "/" .. thread.id] = true
            end
            for _, thread in ipairs(list) do
                if not queued[thread.rt.dir .. "/" .. thread.id] then
                    table.insert(starting.threads, thread)
                end
            end
            return true
        elseif not M.session() then
            local started, why = start_claude(list)
            if started then
                return true
            end
            Util.warn(why)
            unmark(list)
            return false
        end
        send = M.terminal_send
    end

    local ok, sent, why = pcall(send, prompt_for(list))
    if ok and sent then
        return true
    end
    Util.warn(ok and (why or "Claude did not take the prompt") or ("agent.send failed: %s"):format(sent))
    unmark(list)
    return false
end

--- Clears every thread's "with Claude" when the Claude terminal last sent to closes, and ends the wait for a
--- terminal that was started and closes before Claude was ready.
function M.setup()
    did_setup = true
    api.nvim_create_autocmd("TermClose", {
        group = api.nvim_create_augroup("parley.agent", { clear = true }),
        desc = "parley: Claude terminal closed",
        callback = function(ev)
            if starting and ev.buf == starting.buf then
                finish(CLOSED)
            end
            if terminal and ev.buf == terminal then
                terminal = nil
                M.stopped()
            end
        end,
    })
end

return M
