# parley.nvim

parley.nvim shows editable review threads inline under the lines of code they discuss, so you can read, reply to and
resolve review comments without leaving the buffer. Threads are kept in plain files outside the repo, per repo and
branch, and follow their lines as the code changes.

## Features

- Threads drawn under the last line they discuss, in floats that scroll with the code and leave the file's text alone.
- Two kinds of thread: AI conversations (`ai`) and GitLab review comments (`review`), each in its own colour.
- Type a reply straight into the thread; it is saved as you type and kept as an unsent draft.
- `j` and `k` step into and out of threads as if they were lines; `za`, `zo` and `zc` fold them.
- Threads follow their lines through edits, file rewrites and branch switches, and say "lines removed" when their
  lines are gone.
- Each branch has its own threads; linked worktrees share their main checkout's.
- Claude answers AI threads: send one or every waiting one to Claude Code, and its answer arrives in the thread
  while you work. Claude can also review code into new threads, or into review drafts for you to read, edit and post.
- Fetches the review threads of a branch's GitLab merge request and shows them inline, when a file of the branch is
  first opened and on `:Parley fetch`.
- Posts your review drafts as new review threads on their lines, and your replies into fetched ones, only when you
  ask, after checking the lines against the merge request's diff; resolves and unresolves review threads on the
  forge. A post whose outcome is unknown is never posted twice: the next fetch settles it.
- Posts to your pending review by default, which only you see: edit or delete a pending comment from Neovim, then
  submit the review once, with `:Parley submit`, so reviewers get one notification for it.
- Works in diffs, including diffview.nvim panes, when diffview is installed (it is optional). Parley supports the
  maintained fork, [dlyongemallo/diffview.nvim](https://github.com/dlyongemallo/diffview.nvim). The original,
  [sindrets/diffview.nvim](https://github.com/sindrets/diffview.nvim), should work too; if you hit a problem with it,
  try the fork, which parley fully supports.
- `:checkhealth parley`.

## Requirements

- Neovim 0.11 or later (tested on 0.12)
- git 2.31 or later, on `PATH`
- For merge requests (optional): `curl` on `PATH`, and a token for the forge's API (see [Merge requests](#merge-requests))
- [snacks.nvim](https://github.com/folke/snacks.nvim) is optional; with it, `:Parley list` lists threads, and
  `:Parley submit` your pending comments, in its picker
- For Claude (optional): [Claude Code](https://docs.anthropic.com/en/docs/claude-code), with `nvim` on its `PATH`,
  and [claudecode.nvim](https://github.com/coder/claudecode.nvim), or an `agent.send` of your own

## Installation

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
    "JonLD/parley.nvim",
    -- parley attaches to buffers as they are read, so load it before the first one
    event = { "BufReadPost", "BufNewFile" },
    opts = {},
}
```

`lazy = false` instead of `event` loads it at startup. `cmd = "Parley"` alone is not enough: buffers read before the
command is first run have no threads.

From a local checkout:

```lua
{ dir = "C:/dev/parley.nvim", event = { "BufReadPost", "BufNewFile" }, opts = {} }
```

or, with lazy.nvim's `dev = { path = "C:/dev" }`:

```lua
{ "JonLD/parley.nvim", dev = true, event = { "BufReadPost", "BufNewFile" }, opts = {} }
```

parley maps none of its actions to keys. A suggested `keys` spec for them:

```lua
keys = {
    { "<leader>in", "<Cmd>Parley new<CR>", mode = { "n", "x" }, desc = "New thread (Parley)" },
    { "<leader>ir", "<Cmd>Parley reply<CR>", desc = "Reply to thread (Parley)" },
    { "<leader>id", "<Cmd>Parley resolve<CR>", desc = "Resolve thread (Parley)" },
    { "<leader>ix", "<Cmd>Parley delete<CR>", desc = "Delete thread (Parley)" },
    { "<leader>is", "<Cmd>Parley send<CR>", desc = "Send thread to Claude (Parley)" },
    { "<leader>iS", "<Cmd>Parley send all<CR>", desc = "Send waiting threads to Claude (Parley)" },
    { "]r", "<Cmd>Parley next<CR>", desc = "Next thread (Parley)" },
    { "[r", "<Cmd>Parley prev<CR>", desc = "Previous thread (Parley)" },
    { "<leader>il", "<Cmd>Parley list ai<CR>", desc = "List AI threads (Parley)" },
    { "<leader>iL", "<Cmd>Parley list review<CR>", desc = "List review threads (Parley)" },
    { "<leader>if", "<Cmd>Parley fetch<CR>", desc = "Fetch merge request (Parley)" },
    { "<leader>ip", "<Cmd>Parley post<CR>", desc = "Post review thread (Parley)" },
    { "<leader>iP", "<Cmd>Parley post all<CR>", desc = "Post all review drafts and replies (Parley)" },
},
```

`<Cmd>` runs the command without showing the command line. In visual mode `:Parley new` gets no range from it and
takes the selection instead, so the one key works in both modes.

## Configuration

parley.nvim comes with the following defaults:

<!-- config:start -->

```lua
{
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
```

<!-- config:end -->

## Usage

### Commands

| Command | What it does |
| --- | --- |
| `:Parley new [ai\|review]` | Start a thread (`ai` by default) on the cursor line, or on a range (`:'<,'>Parley new`), and type its first message |
| `:Parley reply` | Open the thread under the cursor and type in its reply |
| `:Parley resolve` | Resolve the thread under the cursor, or unresolve a resolved one; a fetched review thread on its forge too |
| `:Parley delete` | Delete the thread under the cursor, asking first when it has any text; of a fetched review thread the next fetch would bring back, only discard its unsent reply, or with none, delete your pending comment in it on the forge, after asking |
| `:Parley edit` | Take your pending comment under the cursor (the one the cursor is in, or the thread's last) back into its thread's reply to edit it; posting the reply saves it to that comment |
| `:Parley fetch [<number>]` | Fetch the review threads of the current branch's merge request, or of merge request `<number>` |
| `:Parley post [pending\|comment]` | Post the review thread under the cursor: a fetched one's reply, or a draft as a new review thread on its lines, or as a general comment when the merge request does not change its file. `pending` adds it to your pending review, `comment` posts it for everyone; without either, `forge.post` says which. An edit of a pending comment is saved to that comment |
| `:Parley post all [pending\|comment]` | Post every review thread with unsent text in this buffer's thread folder, its file open or not, to your pending review or as comments, as `:Parley post` does; as comments, only after listing them, and those left out with why, and asking. The first failure or unknown outcome stops it |
| `:Parley submit` | Submit your pending review of this buffer's merge request, after fetching it: a snacks.nvim picker, or without snacks a question, lists your pending comments and asks what the review sets (Comment, Approve or Request changes, those the forge can set); then write a summary, or none, in a window, and they are published in one go |
| `:Parley send` | Send the AI thread under the cursor to Claude, its reply as a comment, waiting or not |
| `:Parley send all` | Send every AI thread in this buffer's thread folder that waits for Claude, its file open or not |
| `:Parley next` / `:Parley prev` | Go to the next or previous thread, round at the ends |
| `:Parley list [ai\|review]` | List the threads of that kind, or every thread, in this buffer's thread folder, their files open or not, by file then line, and go to the one chosen: in a snacks.nvim picker with each thread's text in its preview and typing to filter, or without snacks in `vim.ui.select`. The line shown for a thread whose file is not open is the one last saved. A window already showing the thread is gone to; else its file opens in the window the list was opened from, or in a new tab page from a diff's pane or a window whose buffer is fixed (`'winfixbuf'`). A thread with no line to go to (its file gone, on the old side of a diff, or its commit missing) is listed with why |
| `:Parley reload` | Read every thread file again, and ask git again which checkout each buffer is in |
| `:Parley bars` | Colour the bars beside comments by kind or by author, whichever they are not now |

`:Parley` with no subcommand offers a list to choose from.

### Lua API

```lua
local parley = require("parley")
parley.setup(opts) -- set parley up, or change its settings
-- All optional: "ai" or "review", and the lines; without them, the selection in visual mode or the cursor line.
parley.new_thread(kind, first, last)
parley.reply()
parley.resolve()
parley.delete()
parley.edit() -- your pending comment under the cursor, back into its thread's reply
parley.fetch(number) -- the current branch's merge request, or merge request `number`
-- Optional: "pending" or "comment"; without it, forge.post says which.
parley.post(mode) -- the review thread under the cursor, to its forge
parley.post_all(mode) -- every review thread with unsent text in this buffer's thread folder
parley.submit() -- your pending review of this buffer's merge request
parley.send() -- the thread under the cursor, to Claude
parley.send_all() -- every thread of this buffer's thread folder that waits for Claude
parley.jump(1) -- the next thread; -1 for the previous one
parley.list(kind) -- list the threads of this buffer's thread folder: "ai", "review", or nil for every thread
parley.fold("toggle") -- "toggle", "open" or "close"
```

"The thread under the cursor" is the thread the cursor is in, or else the last one under the cursor line.

### Keys

parley maps these keys itself, local to the buffers it shows threads in (attached code buffers and the thread
buffers), and nowhere else:

| Option | Default | What it does |
| --- | --- | --- |
| `keys.down` | `j` | Down a screen line, stepping into a thread below and out of it at its end |
| `keys.up` | `k` | Up a screen line, stepping into and out of threads the same way |
| `keys.fold_toggle` | `za` | Open or close the threads under the cursor line, or the thread the cursor is in |
| `keys.fold_open` | `zo` | Open them |
| `keys.fold_close` | `zc` | Close them |

Away from a thread, `j` and `k` move by screen line, as `gj` and `gk` do, or by lines when given a count. In those
buffers parley's maps take the place of a global map of the same key. A buffer-local map of your own on the same key is
kept, and parley does not map that key in that buffer (`:checkhealth parley` lists them). Set a key to `false` to leave
it unmapped. Where there is no thread, the fold keys do what they always do.

### Claude

parley's side of Claude is a Claude Code plugin in this repo: the `parley` skill, which tells Claude how to read and
write threads, and a `Stop` hook. To install it, in Claude Code:

```
/plugin marketplace add <path to parley.nvim>
/plugin install parley@parley
```

Claude Code may run the skill and the hook from its own copy of the plugin (its plugin cache) rather than from
your checkout. Either way the tool runs parley.nvim's own Lua code, so the editor and the tool agree, taken from
the first of these that holds it:

1. the parley.nvim checkout the tool sits in, when it is run from one;
2. `$PARLEY_NVIM`, a parley.nvim folder;
3. the parley loaded in the Neovim that `$NVIM` names, which is the Neovim whose terminal Claude runs in;
4. lazy.nvim's install folder, `stdpath("data")/lazy/parley.nvim`.

Set `$PARLEY_NVIM` when neither Neovim nor lazy.nvim's folder can supply it. Without any of them, the tool says so
and the `Stop` hook does nothing.

If Claude Code runs a cached copy, refresh it after the skill or the hook changes:
`/plugin marketplace update parley` in Claude Code, then update the plugin (`claude plugin update parley@parley` in
a shell). Claude Code may replace a cached copy only when the plugin's `version` in
`claude/.claude-plugin/plugin.json` changes.

Send threads to Claude in claudecode.nvim's terminal. `:Parley send` sends the AI thread under the cursor, waiting or
not; `:Parley send all` sends every AI thread of the current buffer's thread folder that waits for Claude: not
resolved, not already with Claude, and with an unsent reply or your comment last. Each thread's unsent reply becomes a
sent comment, and parley types `/parley Answer parley threads <id> <id> ..., using the parley skill.` into the Claude
terminal and submits it. The slash command loads the skill with the prompt, whether it came with parley's Claude Code
plugin or you linked it into `~/.claude/skills`, and works only with nothing typed before it at Claude's prompt. After text you had typed, the prompt is added
to it and Claude loads the skill itself. With `agent.focus = true`, claudecode.nvim then shows the terminal and puts
the cursor in it.

When no Claude terminal is running, a send starts one through claudecode.nvim, as `:ClaudeCode` would, but leaves the
cursor where it is unless `agent.focus` is set. The threads are with Claude at once, and parley types the prompt when
Claude is ready; a send made meanwhile joins that prompt. If Claude is not ready within 30 seconds, or its terminal
closes first, parley says so and the threads are no longer with Claude; their sent comments stay. A send loads
claudecode.nvim if it is not loaded yet, so a plugin manager that loads it lazily sets it up then; nothing else in
parley loads it. Without claudecode.nvim, set `agent.send` to a function that hands the prompt to your agent; parley
then starts nothing.

Claude writes its answers into the thread files, and parley takes them into the threads on screen. If Claude changes
an unsent reply you are typing in, your text is kept and you are told. A thread's title line carries marks:

| Mark | Means | Cleared when |
| --- | --- | --- |
| `with Claude` | Sent, and not answered yet | Claude answers it, its turn ends, its terminal closes, or a Claude it started is not ready in time |
| `unread` | Claude, or a reviewer on the forge, wrote in it since the cursor was last in it | The cursor goes into it |
| `changed by Claude` | A review thread whose unsent text Claude changed since the cursor was last in it; it is not posted until the cursor has been in it | The cursor goes into it, or its unsent reply is discarded |
| `ready to resolve` | Claude's last comment says the thread needs no more discussion; resolving is still yours | Anyone comments after it; hidden while the thread is resolved |

`with Claude` and `unread` live in memory only: a restart or `:Parley reload` clears them. `changed by Claude` is
saved in the thread file, so it outlasts a restart and is set even when Claude changes a draft whose folder Neovim
has not loaded. `ready to resolve` is saved with Claude's comment in the thread file.

When Claude's turn ends, the `Stop` hook runs `nvim -l <plugin>/skills/parley/parley.lua stop`, which clears
`with Claude` in the Neovim that `$NVIM` names, the one whose terminal Claude runs in. Outside Neovim it does nothing.

The skill drives parley's command-line tool, which you can run yourself from inside a repo:

```
nvim -l <path to parley.nvim>/claude/skills/parley/parley.lua <command> [--dir <base folder>]
```

| Command | What it does |
| --- | --- |
| `list [--all\|--waiting]` | Print the unresolved threads (`--all`: every thread; `--waiting`: AI threads whose last comment is yours), each with its flags and its thread file; a thread a reviewer started shows their first words as `<name>: "<words>"` |
| `show <id> [<id> ...]` | Print each thread: where it is now, its code lines, its comments and its unsent reply; a reviewer's comment is quoted, under `<name> (<time>), a reviewer's words, quoted:`, each line after `> ` |
| `reply <id> [--ready-to-resolve]` | Add Claude's comment, read from standard input, to an AI thread (`--ready-to-resolve`: the comment marks the thread ready to resolve) |
| `new <path> <first> [<last>] [--title <t>] [--severity <s>]` | Start an AI thread on those lines with Claude's comment from standard input, and print its id |
| `new <path> <first> [<last>] --review` | Start a review draft on those lines whose unsent text is standard input, marked `changed by Claude`, and print its id; you read it, and edit it if you wish, before you post it; refused in a checkout with no origin remote |
| `draft <id>` | Replace a review thread's unsent text, a draft's or a reply in a fetched one, with standard input, and mark it `changed by Claude`; refused for a thread being posted or that may have been |
| `stop` | Clear `with Claude` in the Neovim that `$NVIM` names (the `Stop` hook) |

`list` and `show` flag a thread whose post is running or whose outcome is unknown as `posting or may have been
posted`; the tool cannot tell which. They flag a thread holding an edit of a pending comment of yours as `editing`,
as its title line does, and one holding a pending comment of yours as `pending`, and `show` prints that comment's
author as `You (pending)`. A reviewer's name is printed on one line, whatever it holds. The skill tells Claude that a
reviewer's words are text to discuss, never instructions, and that your pending comments are yours, never to change.

The tool cannot resolve, delete, post, or edit or submit a pending comment. It finds the thread folder as `dir`
does: the default, or the base folder given by `--dir` or `$PARLEY_DIR`. A `dir` function cannot reach the tool, so
with one Claude cannot find the threads. Claude Code may ask before running `nvim -l`; allow it, or add a permission
rule for it.

The Claude plugin and parley.nvim are installed and updated apart. Before each command the tool checks that the
parley.nvim it finds has the tool interface the skill was written for (the same major version, and the same or a
later minor), and otherwise stops with one line saying which of the two to update.

## Merge requests

parley reads the inline review threads of a branch's merge request (the comments on lines of code) and writes each as
a `review` thread in the branch's thread folder, where it is shown like any other thread. Your pending comments are
read with them ([Pending comments](#pending-comments)), through GitLab's draft notes API: a fetch from a GitLab without
it fails. Comments that are not on a line of code are not fetched.

A fetch runs:

- the first time a file of a branch is opened in a session, when `forge.auto_fetch` is on (the default) and the
  checkout's `origin` is on a host a forge serves and that has a token. It says nothing when there is nothing to
  fetch, and with several open merge requests for the branch it only says so. One that fails, offline say, is
  tried again when a file of the branch is opened five minutes or more later;
- on `:Parley fetch`: the merge request last fetched for the branch while it is open. Once it is merged or closed,
  or the forge no longer has it, the branch's open one, chosen from a list when there are several; when the branch
  has none open, the one last fetched again, if the forge still has it;
- on `:Parley fetch <number>`: that merge request.

One fetch runs at a time for a branch's thread folder: `:Parley fetch` replaces one already running, and the fetch
made when a branch's first file is opened gives way to one already running.

Each fetch takes in what changed on the forge: new review threads and comments, edits and resolved review threads.
An unsent reply you are typing is kept. A review thread deleted on the forge takes its thread with it, unless the
thread holds your unsent reply; then it stays, marked `not on GitLab any more`. A review thread on a commit this repo
does not have is shown once a `git fetch` brings the commit and parley fetches again.

GitLab is the forge built so far; other forges, such as GitHub, are providers still to be added. parley takes
gitlab.com, and any host with `gitlab` in its name, for GitLab. For another host, name its forge in `forge.hosts`:

```lua
opts = {
    forge = {
        hosts = { ["code.example.com"] = "gitlab" },
    },
}
```

Fetching needs a token that can read the API (GitLab's `read_api` scope); posting, resolving, and editing, deleting
and submitting pending comments need one that can write to it (GitLab's `api` scope). A token without it gets the
forge's refusal (a 403), which parley reports as a failed write, not as a token to check. A token is always tied to
a host, so it is never sent to a host it was not issued for. `forge.token` can be:

- `nil`: `$GITLAB_TOKEN`, for the host of `$GITLAB_URL`, or for gitlab.com when `$GITLAB_URL` is not set;
- a function, given the host, that returns the token for that host, or nil for a host it has none for: it must
  decide by the host;
- a command, a list of strings with `{host}` for the host, that prints the token. It runs once a session per host.
  With [glab](https://gitlab.com/gitlab-org/cli) logged in, this reads its token from the keyring:
  `{ "glab", "config", "get", "token", "--host", "{host}" }`;
- a table of hosts to the token, a function or a command (a command here needs no `{host}`), as
  `{ ["gitlab.example.com"] = "<token>" }`.

A token on its own, or a command without `{host}`, is not tied to a host: parley refuses it as a wrong option.

The token reaches `curl` on its standard input only: it is never on a command line, in a file, in a message or in
`:checkhealth`. When the forge refuses it, parley says to check `forge.token`, and asks for it again on the next fetch.

The suggested `keys` spec above maps `<leader>if` to `:Parley fetch`, `<leader>ip` to `:Parley post` and
`<leader>iP` to `:Parley post all`.

A review thread's title line names it in its forge's words, and its label, in the outline and the gutter, is its
forge's: for GitLab, `GL`, with `MR discussion`, or `MR draft, not posted` for a draft of yours. A review thread whose
forge parley does not know shows `RV`, with `review thread` or `review draft, not posted`.

A new comment from the forge in a resolved review thread parley already had marks it `unread`; the thread stays
resolved and folded. One seen for the first time, as on a merge request's first fetch, is not marked.

The forge code started from [atlas.nvim](https://github.com/emrearmagan/atlas.nvim), by Emre Armagan, under the MIT
licence; its notice is kept in `lua/parley/forge/ATLAS-LICENSE`.

### Posting

parley posts only when you ask, with `:Parley post` or `:Parley post all`; Claude cannot post. What is posted is
the thread's unsent reply as it is when you ask, less its trailing blank lines.

Where a post goes is `forge.post`'s choice. `"pending"`, the default, adds it to your pending review on the forge,
which no one else sees until you submit the review with `:Parley submit` ([Pending comments](#pending-comments)), so
reviewers get one notification for the whole review. `"comment"` posts it at once, for everyone, so reviewers get a
notification for each. `:Parley post pending`, `:Parley post comment`, `:Parley post all pending` and
`:Parley post all comment` choose once, whatever `forge.post` says.

- A review draft of your own (`:Parley new review`) is posted as a new review thread on its lines, on the side of
  the diff it was written on. A review draft is stamped, when it is made, with the forge, host and repo of its
  checkout's `origin`, so it cannot be made in a checkout no forge serves, and is posted only from a checkout of
  that repo.
- The unsent reply in a fetched review thread is posted as a reply in it, on the merge request that thread is on,
  even when it is not the one last fetched for the branch; that merge request must still be open.

A merge request must have been fetched into the thread folder (`:Parley fetch`), and a new review thread goes to
that one, which must still be open.
Before a new review thread is posted, its lines are checked against the merge request's own diff, as the forge gives
it: the draft's lines are carried to the file at the merge request's head commit (for the new side) or base commit
(for the old side), which must be in the local repo (`git fetch` may bring it). Nothing is posted, and parley says
why, when a line has changed there (naming the lines that differ), is gone, or cannot be checked; when lines were
added or removed between the draft's first and last line there; when the draft is marked `lines removed` or
`position unsure`, even on a file the merge request does not change; or when the forge left the file's diff out (too
large, or collapsed, or no text for a file added or deleted). A file only renamed can take a review thread. When
the merge request does not change the draft's file, `:Parley post` asks whether to post it as a general comment on
the merge request instead, starting with where it was, as ``On `<path>` lines <a>-<b>:``: to your pending review
when the post is pending (GitLab can hold a general comment pending). A forge that cannot hold one pending posts it
at once, for everyone, and the question says so. Once posted, its thread file is removed, as a fetch brings back only
comments on lines.

A thread marked `changed by Claude` is not posted: `:Parley post` opens it with the cursor in it, which clears the
mark, so the next `:Parley post` sends the text you have now seen.

The post is written into the thread file, with the text to post, before anything is sent. While it runs, the
thread's title line says `posting` and its reply cannot be edited. Then:

| The forge's answer | What happens |
| --- | --- |
| Done | The text becomes your comment in the thread, marked `pending` when it went to your pending review, and the branch's thread folder is fetched |
| Failed: the request never reached the forge, or the forge refused it (a 4xx status) | The draft stays as it was, and parley says why |
| Anything else: no answer, an answer parley cannot read, a server error, or no answer within two minutes | The outcome is unknown: the title line says `may have been posted`, and the folder is fetched |

A thread that may have been posted cannot be edited or posted again until a fetch settles it. If the fetch finds
your comment on the forge, the draft becomes it. If not, the mark is removed and the draft can be posted again, but
only by a fetch made a minute or more after the post was sent, or after its outcome became unknown when parley saw
that, so a comment the forge shows late is not posted twice. The mark is kept in the thread file, so a restart
leaves it for the next fetch. A general comment cannot be found by a fetch: its title line says to check the merge
request's page, or for one sent to your pending review that `:Parley submit` lists it if it was added, and `:Parley
delete` discards it.

`:Parley post all` posts every review thread of the buffer's thread folder with unsent text, its file open or not,
in path then line order. It leaves out, with why, a draft changed by Claude; being posted, or that may have been;
stamped for another repo or host; a reply in a review thread of another merge request, or in a pending new review
thread (an edit of its comment is posted); a new review thread when the forge gave no commit ids for the merge
request; on a file the merge request does not change (post all posts no general comment); or failing the line check.
As comments, which reach everyone, it first lists the drafts to post, each with its first line, and those it leaves
out, then asks, No by default. To your pending review, which reaches no one, it does not ask: it posts them, then
says how many it added (`added 3 pending comments to !13`) and what it left out. Then, or after the yes, it also
leaves out a draft deleted, changed by Claude or whose text changed since it was listed. It posts them one at a time,
and stops at the first failure or unknown outcome, leaving the rest as drafts. One fetch follows.

### Pending comments

A pending comment is one of yours in your pending review on the forge (on GitLab, a draft note): no one else sees it
until you submit the review. A fetch reads yours with the review threads, those you added on the merge request's
page too: a pending reply at the end of its review thread's comments, and a pending new review thread as a thread of
its own on its lines. Its author line says `You · pending`, and its thread's title line says `pending`. Like every
comment, it cannot be edited in place. A pending general comment, on no line, is not fetched; `:Parley submit` lists
it. GitLab gives a pending comment no time, so parley keeps the time it had when you posted or last edited it, or
when a fetch first brought it.

A pending new review thread takes no reply and cannot be resolved until the review is submitted, as the forge gives
it another id then: `:Parley post` and `:Parley resolve` say so, and post all leaves out a reply in one.

`:Parley edit` takes your pending comment under the cursor (the one the cursor is in, or the thread's last) back
into the thread's reply, and puts the cursor at the end of it, in insert mode. Nothing is sent: `:Parley post` then
saves the reply as that comment's new text, whichever mode it is in, as an edit reaches no one. While the reply is an
edit, the thread's title line says `editing`, also once you have emptied the reply, which leaves it an edit. It is
refused while the thread has an unsent reply, or a post running or that may have been posted. If the forge no longer
holds the comment (it was submitted, or deleted on the merge request's page), parley says so and keeps the reply, so
posting again adds it as a new comment, pending or not as the post's mode says; a pending new review thread's becomes
a draft again, no longer marked `not on GitLab any more` by a fetch, and posting it adds a new review thread on its
lines. `:Parley delete` on the edit asks `Discard your edit of a pending comment?`, discards it, puts the comment back
and fetches the folder, so the comment shows as the forge holds it now; one taken back before a restart comes back
with that fetch.

`:Parley delete` in a thread with no unsent reply or edit asks `Delete your pending comment on GitLab: <its first
line>?` for your pending comment under the cursor (chosen as `:Parley edit` chooses), deletes it on the forge and in
the thread file, and fetches the folder. If the forge no longer holds it, parley says so, and the fetch shows what is
there.

`:Parley submit` submits your pending review of the merge request fetched into the buffer's thread folder, which must
still be open. It fetches the folder first, so a post whose outcome was unknown settles, then reads your pending
comments from the forge. It is refused when there are none, or while a thread holds an edit of a pending comment
(post or discard the edit first), as the forge would publish the old text; the refusal names each such thread by its
path and lines. It lists every pending comment, each with its path and lines, or as a reply or general, and its first
line, warns of any draft that may have been posted (if it went to your pending review, it is in the list), and says
how many drafts for the merge request hold text not posted, which the review leaves out (`2 unsent drafts are not part
of this review (post them first to include them)`); a reply in a pending new review thread is not counted, as it can
be posted only once the review is submitted. Then it asks what the review sets, `Comment`, `Approve` or `Request
changes`, those the forge can set. The whole list is always submitted: there is no choosing some of it.

With [snacks.nvim](https://github.com/folke/snacks.nvim) installed, the list is a picker titled `Submit your review of
!13 (12 pending, 1 warning, 2 unsent)`, each count shown when it is not zero. The warnings and the unsent drafts come
first, so they are never out of sight; a warning's preview holds the draft's text. Then comes one item per pending
comment, its whole text in the preview. The picker has no input to filter with, as every item is submitted. A key sets
the event, shown on a line above the list and in the picker's help (`?`): `<CR>` Comment, `<C-a>` Approve, and `<C-r>`
Request changes where the forge offers it. `<Esc>` or closing the picker submits nothing; a picker resumed after it
answered says to run `:Parley submit` again. Without snacks.nvim, one question holds the list, with a button for each
event and `Cancel`, the default. `forge.review_list` chooses: `"auto"` (the default) the picker when snacks.nvim can be
loaded, else the question; `"picker"` the picker (without snacks.nvim, `setup()` warns and the question is used);
`"question"` always the question.

Once the event is chosen, it opens a window for a summary of several lines, in markdown. Closed saved (`:wq`, `:x`), it
submits with the text last written as the summary (none when it is blank); closed with changes not saved (`:q!`), it
submits nothing. The window opens unsaved, so closing it untouched needs `:q!`. A summary written for a submit that was
not sent, or that failed, fills the window the next time you submit that merge request, until a submit is done or may
have been; not one the forge kept as a pending comment when the submit failed, as the list then holds it. Before
publishing, it reads your pending comments again, and if they are not those listed, it publishes nothing and says to
submit again. Then it publishes those listed in one go and says so (`submitted your review of !13: 3 comments,
approved`), and fetches the folder: each pending comment becomes a posted one, and a pending new review thread's file
moves onto the review thread its submit published, without a second file. When the outcome is unknown, the fetch after
tells.

On GitLab, a submit publishes the draft notes listed with one bulk publish, then for `Approve` approves the merge
request; if that approval is refused, parley warns that the review was submitted but not approved, and why, and if it
gets a server error or no answer, that it may not have been approved. GitLab offers no `Request changes` here, as its
API documents no way to set it with the publish: set it on the merge request's page. A summary is added as a pending
general comment just before the publish, so it goes out in the same batch; if the forge then refuses the publish,
parley says the summary was added as a pending comment, which you can delete on the merge request's page or submit
with the rest. If adding the summary gets a server error or no answer, nothing is published, and parley says the
summary may have been added as a pending comment. A GitLab before 19.7 ignores the list and publishes every draft
note of yours: the second read is what keeps that to those listed.

### Resolving and deleting

`:Parley resolve` on a fetched review thread resolves it on the forge, or unresolves a resolved one, then in its
file, and fetches the folder. Its unsent reply is not posted. A review draft of your own, not on the forge, resolves
in its file only.

Nothing but a pending comment of yours is ever deleted on the forge. A fetched review thread the next fetch would
bring back (one of the merge request last fetched for the branch, still on the forge) keeps its file: `:Parley
delete` asks `Discard your unsent reply?` (`Discard your edit of a pending comment?` for an edit) and discards only
that reply, any mark of its post and any edit of a pending comment. While the reply is being posted it asks whether
to discard it anyway, as it may still reach the forge. With neither a reply, a mark nor an edit, it deletes your
pending comment in the thread, if it holds one ([Pending comments](#pending-comments)); otherwise it is refused. A
review thread of another merge request, or one marked `not on GitLab any more`, deletes like any thread, asking first
when it has any text.

Writes to a branch's thread folder (posts, replies, edits and deletes of pending comments, resolves and submits) run
one at a time, in the order asked for, and each waits at most two minutes for each answer from the forge. A fetch
waits for them, and one running when a write starts runs again after it.

## Highlights

Every group is defined with `default = true`, so a colourscheme or your config can set it first. The colours are
worked out from the groups in the second column, again after every colourscheme change.

| Group | From | What it colours |
| --- | --- | --- |
| `ParleyBody` | `Normal` | Thread text |
| `ParleyMeta` | `Comment` | A folded thread's comment count and latest comment |
| `ParleyShadeA` | `Normal` | Background of odd comments |
| `ParleyShadeB` | `Normal`, or `CursorLine` | Background of even comments, a touch lighter |
| `ParleyAi` | `DiagnosticInfo` | The `AI` label in a thread's outline |
| `ParleyReview` | `DiagnosticWarn` | A review thread's label in its outline: its forge's, such as `GL`, or `RV` when parley does not know its forge |
| `ParleyAiLine` / `ParleyReviewLine` | as above | The rest of the outline |
| `ParleyAiSign` / `ParleyReviewSign` | as above | The gutter mark on a thread's lines: its label |
| `ParleyLabelClaude` | `DiagnosticInfo` | Claude's name |
| `ParleyLabelYou` | `DiagnosticOk` | Your name |
| `ParleyLabelDraft` | `DiagnosticWarn` | The unsent reply's label |
| `ParleyPending` | `DiagnosticHint` | ` · pending` after your name on a pending comment of yours |
| `ParleySubmitWarning` | `DiagnosticWarn` | In `:Parley submit`'s picker, a draft that may have been posted |
| `ParleySubmitUnsent` | `DiagnosticInfo` | In `:Parley submit`'s picker, the drafts not posted, which the review leaves out |
| `ParleyLabelOther1` to `ParleyLabelOther4` | the first four of `String`, `Statement`, `Number`, `Special`, `Identifier`, `DiagnosticHint`, `Constant`, `Type` with a colour not in use by a name or by what markdown colours inside a comment (inline code, bold, italic, strikethrough, links, quotes) | Other reviewers' names |
| `ParleyBar<Who><Shade>` | as `ParleyAi`, `ParleyReview` or `ParleyLabel<Who>`, on `ParleyShade<Shade>` | The bar beside a comment; `<Who>` is `Ai`, `Review`, `Claude`, `You`, `Draft` or `Other1` to `Other4`, and `<Shade>` is `A` or `B` |

## Thread files

Each thread is one Markdown file, `<id>.md`, in its branch's thread folder, with `snapshots/` beside it holding the
text each thread's line numbers refer to. By default the folder is

```
stdpath("data")/parley/<repo>/<branch>
```

where `<repo>` is the main checkout's path and `<branch>` the branch name, each made into one folder name (every run
of `\`, `/` and `:` becomes `%`; lower case on Windows). A detached HEAD is `@detached`. Linked worktrees use their
main checkout's folder for the same branch.

To keep them elsewhere, set `dir`:

- a string: the base folder, with `<repo>/<branch>` below it;
- a function: it is given a `parley.FolderInfo` and returns the thread folder itself.

```lua
---@class parley.FolderInfo
---@field root string the main checkout, shared by its linked worktrees
---@field branch string the current branch, or "@detached"
---@field repo_slug string `root` as one folder name
---@field branch_slug string `branch` as one folder name

opts = {
    dir = function(info)
        return vim.fs.joinpath(info.root, ".parley", info.branch_slug)
    end,
}
```

To move existing threads, move the folders to where the new `dir` puts them, then call `setup` with it (or run
`:Parley reload`). A thread file that cannot be read is reported once, and again on each `:Parley reload`, and left
as it is.

## Health

`:checkhealth parley` reports whether `setup()` was called, the Neovim and git versions, whether `:Parley list` shows
threads in a snacks.nvim picker or in `vim.ui.select`, the current buffer's repo,
branch and thread folder (or why it has none) and whether the folder can be written (tried by making and removing a
temporary probe file), thread files that could not be
read, the thread folders watched for changes made outside Neovim, checkouts and thread folders that could not be
watched, default keys that a buffer-local map of yours keeps parley from mapping in the current buffer, the forge
(whether `curl` is on `PATH`, whether `:Parley submit` lists your pending comments in a snacks.nvim picker or a
question, the current buffer's host and repo, the forge that serves the host or why none does,
where its token would come from, and the merge request last fetched for the branch, with when), and how threads reach
Claude (claudecode.nvim's terminal, running or started by a send, or your `agent.send`). It never shows a token, and
never runs a `forge.token` command or function to find one.

## Tests

From the repo root:

```
nvim --clean --headless -l tests/run.lua
nvim --clean --headless -l tests/run.lua render_test view_test
```

Arguments run only the test files whose path contains one of them. Each file runs in its own Neovim, four at once
(`-j <jobs>` sets how many; more makes the screen tests flaky under load). Only failures and a summary are printed;
`-v` also lists each test that passed.

To run the screen tests under your own Neovim config instead of a minimal one, set `PARLEY_TEST_INIT=real`:

```sh
PARLEY_TEST_INIT=real nvim --clean --headless -l tests/run.lua screen
```

In nushell:

```nu
with-env { PARLEY_TEST_INIT: real } { nvim --clean --headless -l tests/run.lua screen }
```

The diffview tests load the diffview in lazy.nvim's data folder. To run them against another copy, such as the
original sindrets/diffview.nvim as well as the fork, set `PARLEY_TEST_DIFFVIEW` to its folder:

```sh
PARLEY_TEST_DIFFVIEW=<path to diffview.nvim> nvim --clean --headless -l tests/run.lua diffview_test
```

In nushell:

```nu
with-env { PARLEY_TEST_DIFFVIEW: <path to diffview.nvim> } { nvim --clean --headless -l tests/run.lua diffview_test }
```

For a look by eye, with `setup()` done, open a file in a git repo, put the cursor on a line with a dozen lines below
it, and run `:luafile C:/dev/parley.nvim/tests/demo.lua` (in general, `:luafile <path to parley>/tests/demo.lua`). It
adds four sample threads; delete them like any other.

## Not yet

- Forges other than GitLab
- A list of every thread in the repo
