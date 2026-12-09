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
  while you work. Claude can also review code into new threads.
- Fetches the review threads of a branch's GitLab merge request and shows them inline, when a file of the branch is
  first opened and on `:Parley fetch`.
- Works in diffs, including diffview.nvim panes, when diffview is installed (it is optional). Parley supports the
  maintained fork, [dlyongemallo/diffview.nvim](https://github.com/dlyongemallo/diffview.nvim). The original,
  [sindrets/diffview.nvim](https://github.com/sindrets/diffview.nvim), should work too; if you hit a problem with it,
  try the fork, which parley fully supports.
- `:checkhealth parley`.

## Requirements

- Neovim 0.11 or later (tested on 0.12)
- git 2.31 or later, on `PATH`
- For merge requests (optional): `curl` on `PATH`, and a token for the forge's API (see [Merge requests](#merge-requests))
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
    { "<leader>if", "<Cmd>Parley fetch<CR>", desc = "Fetch merge request (Parley)" },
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
| `:Parley resolve` | Resolve the thread under the cursor, or unresolve a resolved one; not a fetched review thread |
| `:Parley delete` | Delete the thread under the cursor, asking first when it has any text; not a fetched review thread the next fetch would bring back |
| `:Parley fetch [<number>]` | Fetch the review threads of the current branch's merge request, or of merge request `<number>` |
| `:Parley post` | Post the review thread under the cursor: a fetched one's reply, or a draft as a new review thread on its lines, or as a general comment when the merge request does not change its file |
| `:Parley post all` | Post every review draft in this buffer's thread folder, its file open or not, after listing them, and those left out with why, and asking; the first failure stops it |
| `:Parley send` | Send the AI thread under the cursor to Claude, its reply as a comment, waiting or not |
| `:Parley send all` | Send every AI thread in this buffer's thread folder that waits for Claude, its file open or not |
| `:Parley next` / `:Parley prev` | Go to the next or previous thread, round at the ends |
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
parley.fetch(number) -- the current branch's merge request, or merge request `number`
parley.post() -- the review thread under the cursor, to its forge
parley.post_all() -- every review draft of this buffer's thread folder, after asking
parley.send() -- the thread under the cursor, to Claude
parley.send_all() -- every thread of this buffer's thread folder that waits for Claude
parley.jump(1) -- the next thread; -1 for the previous one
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
| `unread` | Claude wrote in it since the cursor was last in it | The cursor goes into it |
| `changed by Claude` | A GitLab thread whose unsent text Claude changed since the cursor was last in it | The cursor goes into it |
| `ready to resolve` | Claude's last comment says the thread needs no more discussion; resolving is still yours | Anyone comments after it; hidden while the thread is resolved |

`with Claude`, `unread` and `changed by Claude` live in memory only: a restart or `:Parley reload` clears them.
`ready to resolve` is saved with Claude's comment in the thread file.

When Claude's turn ends, the `Stop` hook runs `nvim -l <plugin>/skills/parley/parley.lua stop`, which clears
`with Claude` in the Neovim that `$NVIM` names, the one whose terminal Claude runs in. Outside Neovim it does nothing.

The skill drives parley's command-line tool, which you can run yourself from inside a repo:

```
nvim -l <path to parley.nvim>/claude/skills/parley/parley.lua <command> [--dir <base folder>]
```

| Command | What it does |
| --- | --- |
| `list [--all\|--waiting]` | Print the unresolved threads (`--all`: every thread; `--waiting`: AI threads whose last comment is yours), each with its thread file |
| `show <id> [<id> ...]` | Print each thread: where it is now, its code lines, its comments and its unsent reply |
| `reply <id> [--ready-to-resolve]` | Add Claude's comment, read from standard input, to an AI thread (`--ready-to-resolve`: the comment marks the thread ready to resolve) |
| `new <path> <first> [<last>] [--title <t>] [--severity <s>]` | Start an AI thread on those lines with Claude's comment from standard input, and print its id |
| `draft <id>` | Replace a GitLab thread's unsent text with standard input |
| `stop` | Clear `with Claude` in the Neovim that `$NVIM` names (the `Stop` hook) |

The tool cannot resolve, delete or post. It finds the thread folder as `dir` does: the default, or the base folder
given by `--dir` or `$PARLEY_DIR`. A `dir` function cannot reach the tool, so with one Claude cannot find the
threads. Claude Code may ask before running `nvim -l`; allow it, or add a permission rule for it.

The Claude plugin and parley.nvim are installed and updated apart. Before each command the tool checks that the
parley.nvim it finds has the tool interface the skill was written for (the same major version, and the same or a
later minor), and otherwise stops with one line saying which of the two to update.

## Merge requests

parley reads the inline review threads of a branch's merge request (the comments on lines of code) and writes each as
a `review` thread in the branch's thread folder, where it is shown like any other thread. Comments that are not on a
line of code are not fetched.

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

The token needs only to read the API (GitLab's `read_api` scope). A token is always tied to a host, so it is never
sent to a host it was not issued for. `forge.token` can be:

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

The suggested `keys` spec above maps `<leader>if` to `:Parley fetch`.

Nothing is posted to the forge yet. A fetched review thread cannot be resolved from parley; a review draft of your
own, which is not on the forge, can. Nor can a fetched review thread be deleted while the next fetch would bring it
back: one of the merge request last fetched for the branch that is still on the forge. A review thread of another
merge request, or one marked `not on GitLab any more`, deletes like any thread, asking first when it has any text.

The forge code started from [atlas.nvim](https://github.com/emrearmagan/atlas.nvim), by Emre Armagan, under the MIT
licence; its notice is kept in `lua/parley/forge/ATLAS-LICENSE`.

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
| `ParleyReview` | `DiagnosticWarn` | The `GL` label in a thread's outline |
| `ParleyAiLine` / `ParleyReviewLine` | as above | The rest of the outline |
| `ParleyAiSign` / `ParleyReviewSign` | as above | The gutter mark on a thread's lines |
| `ParleyLabelClaude` | `DiagnosticInfo` | Claude's name |
| `ParleyLabelYou` | `DiagnosticOk` | Your name |
| `ParleyLabelDraft` | `DiagnosticWarn` | The unsent reply's label |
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

`:checkhealth parley` reports whether `setup()` was called, the Neovim and git versions, the current buffer's repo,
branch and thread folder (or why it has none) and whether the folder can be written (tried by making and removing a
temporary probe file), thread files that could not be
read, the thread folders watched for changes made outside Neovim, checkouts and thread folders that could not be
watched, default keys that a buffer-local map of yours keeps parley from mapping in the current buffer, the forge
(whether `curl` is on `PATH`, the current buffer's host and repo, the forge that serves the host or why none does,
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

- Posting drafts and replies to the forge, and resolving review threads there
- Forges other than GitLab
- A list of every thread in the repo
