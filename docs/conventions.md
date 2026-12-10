# parley.nvim plugin conventions, drawn from folke's plugins

This is the house style for parley.nvim. It is drawn from reading the source of folke's Neovim plugins:
sidekick.nvim (folke's newest, and about parley's size, so weighted most), persistence.nvim, ts-comments.nvim,
flash.nvim and todo-comments.nvim (small, close to parley's size), lazydev.nvim, trouble.nvim and which-key.nvim
(middle-sized), and snacks.nvim (folke's newest large one), lazy.nvim and noice.nvim (used to check that a pattern
holds across the set). tokyonight.nvim was checked for the shared tool configuration only.

Use it as a checklist when writing or reviewing a module, and as the map of which folke plugin to read for a
concern ("Where to look", below). Each section gives the convention, why it exists, and a short real example with
its file path. Where folke's plugins disagree, the section says which do which. Statements marked *(inference)* are
my reading of intent; everything else was seen in source.

Where parley departs from folke on purpose, the section says so under **Parley's ruling**, and "Parley's rulings"
near the end lists every one. A ruling wins over what folke does.

Paths are relative to each plugin's repository. The installed plugins are under the lazy.nvim data folder
(`stdpath("data") .. "/lazy/"`); sidekick.nvim is read from `https://github.com/folke/sidekick.nvim`.

## Principles

folke's design principles, as parley applies them:

1. **`setup(opts)` is the only entry point that changes Neovim.** Requiring a module defines functions, tables
   and namespaces; calling `setup()` creates autocommands, highlights and keys. `plugin/parley.lua` only defines
   `:Parley`, whose body requires parley when run. Lazy loading is the plugin manager's job, not the plugin's. A
   module used before `setup` sets itself up on first use (`Config`, `ThreadBuf`), as flash and trouble do.
2. **Options are read when used.** `Config.x` is read at the moment a module needs it, never captured at require
   time, so a second `setup` takes effect everywhere. Defaults are one documented Lua table, every option commented,
   and the README's configuration block is that table, copied verbatim. Wrong options are reported and replaced by
   their defaults.
3. **One owner per piece of state.** Each table of state is written by one module. Other modules read it, or
   change it through the owner's functions or methods; only plain records, such as a thread, are written by their
   users (section 15).
4. **Classes for things with a lifetime.** Anything with several live instances, each with its own data,
   resources and lifetime (a code window's threads, a thread's buffer), is a class with a registry. A single store
   or service for the whole of Neovim (the threads, the watches) is a module; parley keeps its state in local
   tables.
5. **Groups per module or object.** Each module that makes autocommands owns one augroup, `parley.<module path>`,
   created with `clear = true` where its autocommands are made, so calling its `setup` again replaces them.
6. **Hacks are quarantined.** Code that works around Neovim's gaps lives in one module named for it
   (`flash/hacks.lua`, `noice/util/hacks.lua`); in parley, `lua/parley/view/workarounds.lua`, and nowhere else.
7. **User mistakes notify.** A wrong option, a bad command or a failure in the environment (no git, an unreadable
   file) is a notification through `lua/parley/util.lua`, never a Lua traceback. `error()` is for bugs.
8. **The user owns global keys.** A plugin maps keys only inside its own surfaces (its windows and buffers, and
   for parley the attached code buffers), from a `keys` table where `false` turns one off. Global keys are
   suggested in the README as a lazy.nvim `keys` spec.
9. **Respect the colourscheme.** Highlight groups are `<Name><Thing>`, defined with `default = true`, usually as
   links, and re-derived on `ColorScheme` when computed.
10. **One formatter configuration, everywhere.** folke's `stylua.toml`, `selene.toml`, `vim.yml` and
    `.editorconfig` are identical across all twelve plugins checked; parley keeps its own `stylua.toml` (4 spaces,
    a ruling).

## Where to look

Before designing a part of parley, open the folke file named here for its concern and follow its pattern. Name
the pattern a structural choice follows, or say that folke has none.

- **Overall shape of a plugin of parley's size:** sidekick, `lua/sidekick/init.lua`, `lua/sidekick/config.lua`,
  `lua/sidekick/util.lua`, `lua/sidekick/health.lua`.
- **Options (defaults, the metatable, `setup`):** sidekick `lua/sidekick/config.lua`, flash `lua/flash/config.lua`,
  lazydev `lua/lazydev/config.lua` (section 2).
- **Checking options:** sidekick `lua/sidekick/config.lua` (`M.validate`), which-key `lua/which-key/config.lua`
  (`M.issues`, `M.validate`) (section 2).
- **Thin `init.lua` forwarding to an API module:** flash `lua/flash/init.lua`, trouble `lua/trouble/init.lua`
  (section 3).
- **Objects with a lifetime (a class, its registry, its `close`):** sidekick `lua/sidekick/cli/terminal.lua`,
  snacks `lua/snacks/scroll.lua` (`State`) (section 15).
- **Several views of one model:** trouble `lua/trouble/view/init.lua`, `lua/trouble/view/window.lua`,
  `lua/trouble/sources/init.lua`.
- **State read by a view:** flash `lua/flash/state.lua`, `lua/flash/highlight.lua`.
- **A single store or service as a module:** sidekick `lua/sidekick/nes/init.lua`, `lua/sidekick/cli/watch.lua`
  (state on `M`); sidekick `lua/sidekick/status.lua` (state in module locals, `local status`, `local cli_sessions`)
  (section 15).
- **Enable and disable, a group per feature:** snacks `lua/snacks/indent.lua`, `lua/snacks/words.lua` (section 8).
- **Lazy self-setup guarded by `did_setup`:** trouble `lua/trouble/view/treesitter.lua` (section 8).
- **Workarounds for Neovim gaps:** flash `lua/flash/hacks.lua`, noice `lua/noice/util/hacks.lua`.
- **A `:Name` command with subcommands:** lazydev `lua/lazydev/cmd.lua` (section 6).
- **Notifications:** lazydev `lua/lazydev/util.lua`, sidekick `lua/sidekick/util.lua` (section 9).
- **Highlights:** which-key `lua/which-key/colors.lua` (section 7).
- **`:checkhealth`:** which-key `lua/which-key/health.lua` (section 13).
- **The smallest complete plugin:** persistence `lua/persistence/init.lua`, `lua/persistence/config.lua`.
- **Driving a CLI tool:** sidekick `lua/sidekick/cli/tool.lua` (a tool's config, `M.get(name)`),
  `lua/sidekick/cli/session/init.lua` (sessions, with `session/tmux.lua` and `session/zellij.lua` as backends
  registered by name), `lua/sidekick/cli/state.lua` (each tool with its session and terminal, found by a filter)
  and `lua/sidekick/cli/terminal.lua` (the terminal a tool runs in). parley's sender is one replaceable function
  (`agent.send`), as its spec decided, not sidekick's named backends with `is_running`. With a custom sender, "with
  Claude" clears only on an answer or a `Stop`.
- **Starting a CLI tool and sending once it is ready:** sidekick `lua/sidekick/cli/terminal.lua` (`M:start`'s
  `ready` timer, polling every 100 ms with a deadline, and `send_queue`, drained by `M:on_ready`). parley's default
  sender starts claudecode.nvim's terminal and waits the same way, in `agent.lua`'s module-local `starting`, taking
  claudecode's connection, held for a settle delay, as the sign that Claude is ready, where sidekick waits for the
  terminal's output to stop changing. Only that send loads claudecode, with `pcall(require, ...)`, as sidekick's
  `lua/sidekick/cli/picker/init.lua` finds an installed picker; everything else reads `package.loaded`.
- **Context sent to a CLI tool:** sidekick `lua/sidekick/cli/context/` (`selection.lua`, `location.lua`,
  `diagnostics.lua`, gathered by `context/init.lua`).
- **Processes:** sidekick `lua/sidekick/cli/procs.lua` (a process's parent, children, folder and environment), and
  `Util.exec` in `lua/sidekick/util.lua`, which runs a command with `vim.system` and reports a failure. The same
  file has `Util.curl`, which runs `curl` through `Util.exec` with its headers and body on the command line.
  parley's `lua/parley/forge/http.lua` also runs `curl` with `vim.system`, but takes an exit callback where
  `Util.exec` waits, gives a failure back to its caller where `Util.exec` notifies, and passes the whole request on
  standard input.
- **A backend registered by name:** sidekick `lua/sidekick/cli/session/init.lua`, with `session/tmux.lua` and
  `session/zellij.lua` registered by name, and trouble `lua/trouble/sources/init.lua` (sources by name, loaded when
  used). parley's forges are kept as trouble keeps sources: `Forge.register(name, provider)` in
  `lua/parley/forge/init.lua` stores a provider under its name in `Forge.forges`, as trouble's `M.register` does, and
  `Forge.get(name)` registers a built-in forge from its module (`parley.forge.<name>`, the names in the module-local
  `builtin` list) when first asked for, as trouble's `M.get` does. `Forge.of(host)` chooses one per host.
- **A forge:** snacks `lua/snacks/gh/api.lua` (a pull request's review threads, the current branch's pull request,
  who the user is), `lua/snacks/gh/actions.lua` (a reply to a review comment, a comment on a diff line, a pending
  review started and submitted, and the refresh after each write; nothing resolves a review thread, and nothing edits
  or deletes a review comment) and `lua/snacks/gh/types.lua`. Read them for what a second forge needs; parley's
  departures are rulings.
- **Writing to a forge:** snacks `lua/snacks/gh/actions.lua`: `gh_reply_to_comment` (a reply to a review comment: its
  endpoint and `in_reply_to`, offered only where `enabled` says), `gh_diff_comment` (a comment on a diff line or range:
  path, side, line, start line, commit) and `M._run` (asks with its `confirm`, makes the request, then `Api.refresh`). A
  provider's `reply` and `post` are those two actions; `post` takes a forge-neutral `parley.ForgeDraft` (both paths, the
  side, each end's line numbers and kind) from which GitHub's path, side, line and start line can be made as well as
  GitLab's position. `lua/parley/forge/post.lua` keeps `M._run`'s order: ask where a write needs asking (post all as
  comments; the post key asks only whether to post a draft off the diff as a general comment, with `flow:select`),
  write, then fetch the folder (`Write.fetch_after`, through `Fetch.dir`), as `Api.refresh` does. post all as comments
  asks with `Util.ask`, a blocking yes or no whose question holds the list, No by default, where snacks opens
  `Snacks.picker.util.confirm`; to the pending review it does not ask, as nothing it posts reaches anyone. A post goes
  to the pending review as `gh_diff_comment` sends a comment into one (`addPullRequestReviewThread` with the pending
  review's id), but chosen by `forge.post` or the command, where snacks posts pending only once a review was started (a
  ruling). Resolving has no folke pattern (snacks resolves nothing); `lua/parley/forge/resolve.lua` is a write flow
  shaped like a post's, after atlas's `set_thread_resolved` and gitlab.nvim's REST resolve. Editing and deleting a
  pending comment have none either (snacks edits and deletes no review comment): an edit is the thread's reply taken
  back by `:Parley edit` (`actions.edit`, `Threads.take_back`) and posted by `post.lua` as `edit_pending`; a delete is a
  write flow in `lua/parley/forge/pending.lua`, after `Util.ask` (a ruling); a provider's `edit_pending` and
  `delete_pending` follow atlas's `edit_comment` and `delete_comment`. Submitting is `gh_submit_review`
  (`lua/parley/forge/submit.lua`): snacks asks the event with a picker, then the summary (`edit = "body-file"`), then
  posts the review's event. parley first fetches the folder (`Fetch.dir`, whose `done` starts the submit's write flow),
  so a post of unknown outcome settles, then reads the forge's `pending` list, and asks the event with the whole list
  in view (a ruling): when `forge.review_list` gives the picker (`"auto"`, the default, when snacks can be required;
  `"picker"`), in a snacks picker, `lua/parley/forge/review_list.lua`, a picker over the forge's items with its confirm
  replaced, as snacks' `gh` pickers are (`lua/snacks/picker/source/gh.lua`): first a warning item per draft of unknown
  outcome and the unsent drafts, counted in its title with the pending comments, so no notice sits below the fold; then
  one item per pending comment, each item carrying its preview text as snacks' `vim.lua` sources do
  (`lua/snacks/picker/source/vim.lua`, shown by `Snacks.picker.preview.preview` in `picker/preview.lua`). Its input is
  hidden and its keys that open, select or filter are off, as every item is submitted; a key per event of the forge's
  `events` (`<CR>` Comment, `<C-a>` Approve, `<C-r>` Request changes) is shown on the list window's 'winbar', which
  every layout shows (a box's footer needs a bottom border, which a layout may lack or a preview cover), in snacks'
  footer key groups as `footer_keys` shows keys in `lua/snacks/win.lua`, and in its help; it is answered once as
  `Snacks.picker.select` answers (`lua/snacks/picker/select.lua`), closing it being no answer, a key in it resumed after
  it answered saying so, and waited for with `flow:ask`, the question behind `flow:select`; else in one `confirm()`
  question that holds the whole list, with the forge's `events` as buttons (`Util.choose`, beside post all's
  `Util.ask`). The whole list is submitted, never a subset chosen in the picker. That
  module requires snacks only when the list is shown, as `lua/parley/list.lua` does ("A list of threads"), as sidekick
  keeps a picker's calls in a module of their own (`lua/sidekick/cli/picker/snacks.lua`) chosen by an option and by
  what loads (`M.get` in `lua/sidekick/cli/picker/init.lua`), so parley runs without snacks; whether snacks and its
  picker can be required is `Util.has_snacks`. Then the summary as snacks takes the body
  (`edit = "body-file"`): in a scratch window of several lines, markdown, asked with `flow:edit` (`Util.edit` through
  the flow, as `flow:select` wraps `vim.ui.select`). snacks opens `Snacks.scratch` in a float over the foot of the
  current window, or of a picker's preview, and submits its text on `<c-s>`; the summary needs nothing but Neovim, so
  `Util.edit` opens a float of its own, across the foot of the editor, as the list has closed by then. Its buffer
  opens as changed, so `:x` and `ZZ` always write it; closed saved, it gives the text last written, and closed with
  changes unsaved, nothing, and the submit stops. snacks closes its scratch window
  and deletes its body only once the request succeeded (`M._run`'s callback); parley's window ends when it closes, so
  `submit.lua` keeps the lines last written, by thread folder and request, and fills the next summary window with them,
  until a submit is done or of unknown outcome, or failed with the summary left pending on the forge (the provider's
  `summary_left`), as the next list holds it. It then reads `pending` again, refusing a set of ids other than the one
  listed, before it calls `submit`. snacks keeps `M._run` beside its actions, in its one module of writes; parley's
  writes are in several modules, so the steps they share (`Write.target` and `Write.unfetched`, where a write goes or
  why it cannot; `Write.request` and `Write.open_request`; `Write.outcome` and `Write.reached`; `Write.fetch_after`;
  `Write.foreign` and `Write.still_pending`, the threads a write refuses) take one of their own,
  `lua/parley/forge/write.lua`. A write that fetches even when its write call failed fetches through `Fetch.dir` itself,
  beside `Write.fetch_after`: a delete the forge answers with a 404 (the comment was submitted or deleted), and a submit
  that sent a summary, which the forge may hold as a pending comment however the submit ended.
- **A list of threads:** `:Parley list [ai|review]` (`actions.list`, `lua/parley/list.lua`) lists every thread of a
  kind, or of both, in the current buffer's thread folder (`Threads.all`, as `send_all` finds it), by path, then line,
  then id. Not under `forge/`, as AI threads are listed too. Each item is the thread's label, `path:line` (the line an
  attached buffer of its file places it on, else as saved), its header's words (`Render.title`) and its first message's
  first line after its author, and carries the whole thread as its preview text (each message under its name as
  `Render.author` draws it, the unsent reply under `Render.DRAFT`), as snacks' `vim.lua` sources do
  (`lua/snacks/picker/source/vim.lua`). In a snacks picker when `Util.has_snacks` says so, its input kept so typing
  filters and the keys that would open an item's file turned off, else in `vim.ui.select`, one line an item; no option
  chooses, as sidekick's `M.get` (`lua/sidekick/cli/picker/init.lua`) takes whichever picker loads. Each item also has
  `file`, `cwd` and `pos`, as snacks' file items do, so "file:line" typed filters by the file. Its confirm closes the
  picker and answers on the next turn of the loop, as `Snacks.picker.select` does (`lua/snacks/picker/select.lua`).
  Going to the thread is `actions`' `go_to`, in the code window taken when the list opened, as trouble's `self:main()`
  and snacks' `picker.main` are (the current window once that one is closed). A window of any tab page that already
  shows the thread is gone to, the current tab's first, as snacks' `jump` action finds one for `drop`
  (`lua/snacks/picker/actions.lua`); parley always reuses one, where snacks does only for `drop` or `reuse_win`.
  Otherwise its file is opened after trouble's `M:jump` (`lua/trouble/view/init.lua`: `bufadd`, `bufload`,
  `buflisted`, `nvim_win_set_buf`), except in a diff's pane or a window whose buffer is fixed ('winfixbuf'), where it
  opens in a new tab page, so the diff keeps its layout (a ruling: folke has no diff layout to keep). Every pick first
  sets `m'` in the window it lands in, as trouble and snacks do, then lands as `jump` does (`zv`, `View.show_block`,
  `View.refresh`), from a thread float after `View.leave`. A thread with no line to go to is listed with why. Chosen,
  one whose file is missing ("file missing"), or that is on the old side of a diff ("old side") and shown in no
  window, is only warned of; one whose commit is missing ("commit not in this repo", known once an attached buffer of
  its file could not place it) opens its file on the line it was saved on, with a warning.
- **A deadline on a wait:** sidekick `lua/sidekick/cli/terminal.lua` (`M:start`'s `ready` timer, with a deadline). A
  write flow's `flow:call` waits for each forge answer under a timer of its own ("A sequence of asynchronous calls").
- **A sequence of asynchronous calls:** folke has no single way. snacks waits in a coroutine only inside a picker's
  finder (`lua/snacks/picker/source/gh.lua`, on `picker/util/async.lua`); a buffer's render and every write are
  callbacks (`gh/buf.lua`, `M._run` in `gh/actions.lua`); sidekick has no coroutine. For a background flow of several
  calls that ends by writing files, folke has none. parley's forge flows run as coroutines through `parley.ForgeFlow`
  (`lua/parley/forge/flow.lua`), shaped on snacks' `picker/util/async.lua` (a class around a coroutine: `Async.new(fn)`,
  `suspend` and `resume`, `abort`, `running`) without its executor and time budget: a flow is resumed straight from each
  callback, on the main loop, as it does nothing between calls that needs a budget. `flow:await(fn, ...)` calls
  `fn(..., cb)` and returns what `cb` is given; only the first call of `cb` counts, and none once the flow has ended.
  `flow:call(name, ...)` calls the connected forge's `name` through `await`; in a write flow it waits at most two
  minutes for each answer (`Flow._write_limit_ms`, private, for tests), as sidekick's `ready` timer waits with a
  deadline, then returns an error with no status and nothing unsent; a late answer is ignored. For the write call itself
  (`post`, `reply`, `comment`, `resolve`, `edit_pending`, `delete_pending`, `submit`) `Write.outcome` reads that as an
  outcome unknown; a `request`, `diff` or `pending` call that times out fails the write, nothing sent (a post's mark is
  removed). Either way the flow ends and the folder's next write runs. The limit is per call, not per flow, so a long
  post all is not cut off while every answer comes; a fetch has none, as an explicit fetch replaces a stuck one.
  `flow:select(items, opts)` asks with `vim.ui.select`, and its answer belongs to the flow, not the run: a run dropped
  while the picker is open (a fetch a write dropped) leaves it open, and the re-run, given the same items, takes the
  answer instead of asking again; an answer given once the flow has ended is ignored. `flow:edit(opts)` asks for text of
  several lines in a scratch window (`Util.edit`) the same way, its answer kept for a re-run given the same `opts`. Both
  ask through `flow:ask(asked, open)`, which a question of another kind, submit's snacks picker, calls itself. A
  flow's body notifies nothing itself but a failed write of a thread file, said where it happens (a post's mark that
  cannot be removed, `unmark` in `forge/post.lua`): it returns its messages as `parley.FlowNote`s (`{ msg, level? }`,
  INFO when no level), or ends through `flow:refuse` (a warning, silent in a quiet fetch), `flow:stop` (said at the
  level given, else not at all) or `flow:fail` (an error), and the flow says them as it ends, before calling `done`.
  `done` runs on every ending, whichever way the body ended, so it may say only what must be said then: post all's
  summary, which counts the drafts posted however post all stopped, and the error of a post whose mark could not be
  removed after a failed write. A failure before the flow starts (nothing to post, no request fetched) is said by the
  function that would have started it.
- **Keys inside a plugin window:** trouble `lua/trouble/view/init.lua` (the loop over `self.opts.keys`) (section 5).

Where folke has no pattern, parley has its own, and a plan says so rather than inventing a folke source:

- **Per-window namespaces.** No folke plugin scopes extmarks to one window. parley takes a namespace per code
  window from a free list and binds it with `nvim__ns_set` (section 15).
- **The test runner.** folke's tests run busted-style specs in the Neovim under test (section 12). parley's
  `tests/run.lua` runs its own tests, and its screen tests drive a second Neovim over RPC (`tests/harness.lua`).
- **Timers per key.** folke's `Util.debounce` (sidekick `lua/sidekick/util.lua`) keeps one timer per function;
  parley debounces each thread's save and each checkout's and each thread folder's watch separately, with timers it
  makes itself.
- **What the workarounds do.** The module is folke's pattern; floats laid over reserved virtual lines are
  parley's own.
- **One-time subscriptions.** No folke plugin guards a subscription. A parley module that adds itself to another's
  listener list in its `setup` guards that with a module-local `did_subscribe`, so a second `setup` does not add
  it twice (section 8).
- **The merge.** No folke plugin merges a file changed outside Neovim into state it holds. `lua/parley/merge.lua`
  is a module of pure functions, as `carry` and `format` are: comments merge as a union, every other field takes
  the side that changed it, and Neovim's side wins when both did. Anything both Neovim and the tool compute about a
  thread (where it is, what its base text is, the record's defaults) lives in a pure module both load, not in
  `threads` or `cli`.
- **Two writers of one file.** No folke plugin shares a file with another process. Neovim and the tool both change
  a thread file through `Store.update`: read it, build the new text from what was read, write a temporary file named
  for the process, and rename it into place only while the file still holds the text that was read (or is still
  missing); otherwise read and change it again, a few times at most. There is no lock file. So `Store.update` may
  call its `change` several times, and each call must be safe to repeat: it acts only on what changed since the
  previous call. A writer that holds no live thread (the tool, a GitLab fetch) keeps `change` pure and acts once
  after `update` returns.
- **The command-line tool.** No folke plugin ships one. `lua/parley/cli.lua` is a module of commands
  (`M.commands`, a name to function table, as lazydev's `cmd.lua` has for `:LazyDev`), writing through
  `Store.update` as Neovim does. Its entry script, `claude/skills/parley/parley.lua`, finds parley.nvim's Lua code
  (its own checkout, `$PARLEY_NVIM`, the Neovim at `$NVIM`, lazy.nvim's folder) and sets up `package.path` and the
  runtimepath before requiring it, as folke's `tests/minit.lua` does for `nvim -l`; it prints `parley: <message>`
  on stderr and exits 1 where Neovim would notify, and silences `vim.notify`, so a failure is printed once.
- **Forges.** folke has forge code and HTTP code, of another kind: snacks `lua/snacks/gh/` reads and writes GitHub
  pull requests by running GitHub's own `gh` program, which holds the sign-in, and sidekick's `Util.curl` is a
  blocking `curl` for a tool on localhost. For a forge reached over HTTP with a token of the plugin's own, and for
  more than one forge, folke has none. parley's forge code started from atlas.nvim (MIT; its notice is kept in
  `lua/parley/forge/ATLAS-LICENSE`, and each adapted file names its source). `parley.Forge`, declared in
  `lua/parley/forge/init.lua`, is the whole of what a provider must give: its title, noun and `ref` for messages;
  its `label` and `words` (`{ thread, draft }`) for a review thread's header and gutter sign, read through
  `Forge.display`, which gives the neutral `RV`, "review thread" and "review draft, not posted" for a thread naming
  no forge parley knows (as trouble's sources each carry their own display config, `lua/trouble/sources/*.lua`);
  `serves` and `env_token` for a host; `pending_general`, whether the forge can hold a general comment pending, and
  `events`, what its `submit` can set (`"comment"`, `"approve"`, `"request_changes"`), the only ones a submit offers,
  as a trouble source carries its own config; the read calls `user`, `open_requests`, `request` and `threads`, the
  last giving each inline review thread as a `parley.ForgeThread`, the user's pending comments among its comments
  (`pending = true`), whose comments carry their time as the forge wrote it (`apply` reads it, keeps one it cannot
  read as it is, and for a missing one takes the time the thread file holds for the comment's forge id, else now, so
  a pending comment the forge gives no time keeps its time over fetches, and no provider can make it throw); `pending`,
  every pending comment of the user's on a request, inline and general, as `parley.ForgePending`, the list a submit
  shows and the set it checks before publishing; `diff`, each file a request changes as a `parley.ForgeFileDiff`, its
  unified diff text nil when the forge left it out (too large, collapsed) and `""` when it shows no line: a file only
  renamed, or a new or deleted file with no text to show, which is refused as one left out; and the write calls
  `post` (a new review thread at a `parley.ForgeDraft`), `reply` (a comment in a review thread), `comment` (a general
  comment on the request), each taking `opts = { pending? }` before its callback, `pending` holding it in the user's
  pending review; `resolve` (resolving or reopening a review thread); `edit_pending` and `delete_pending` (new text
  for a pending comment, and deleting one, by its forge id, each giving status 404 when the forge no longer holds the
  comment); and `submit` (publishing the pending comments a `parley.ForgeReview` lists, by id, with its event and
  summary, its result's `unknown` telling an approval that may have been made from one refused). A pending new review
  thread, every comment of it pending, has the forge's id for it where the forge gives one; where it gives none until
  the review is submitted, the provider makes a stand-in that never equals a review thread's id and sets
  `forge.pending` on the thread's ref, so `apply` knows the id changes on submit, and no reply or resolve is written to
  it (`Write.still_pending`), only an edit or a delete of its comment. `lua/parley/forge/post.lua` holds the only calls
  of `post`, `reply`, `comment` and `edit_pending`, `lua/parley/forge/resolve.lua` the only call of `resolve`,
  `lua/parley/forge/pending.lua` of `delete_pending`, and `lua/parley/forge/submit.lua` of `pending` and `submit`. A
  write call's callback also gives `unsent`, true when the request certainly never reached the forge (from
  `parley.HttpResult.unsent`), and `Write.outcome` (`lua/parley/forge/write.lua`) reads its answer:

  | Answer | Outcome |
  | --- | --- |
  | a result | done |
  | an error with `unsent`, or with a status from 400 to 499 | failed: nothing reached the forge, or it refused |
  | any other error: no status (an answer the provider cannot read, no answer within the write limit), a 5xx | unknown |

  A 5xx is unknown because a proxy can answer one after the forge has acted. The failed row's rule is `Http.refused`
  (`lua/parley/forge/http.lua`), which `Write.outcome` calls, as does a provider whose write call reads the failure of
  one of its own requests. A provider does not name itself: `Forge.register(name, provider)` sets its `name`, the key
  in `Forge.forges` and in thread files, and the built-in forges are the names in `init.lua`'s `builtin` list, each
  registered from `parley.forge.<name>` when first asked for.
  Adding a forge, GitHub say, takes a folder `lua/parley/forge/github/` whose `init.lua` returns a `parley.Forge`
  (`serves` taking `github.com`, `env_token` reading the forge's own environment variable, its `label` and `words`, its
  `pending_general` and `events`, the read and write calls made through `Http.request` with the forge's own
  authorisation header and paging, a stand-in id for a pending new review thread only where the forge has no id for it,
  its own mapping of review comments to `parley.ForgeThread`, writing the user's comments as `You` and no reviewer as
  `You` or `Claude` (`Format.OWN_AUTHORS`, `Format.is_own`), since `apply` settles a post by its `You` comment and the
  tool prints those two authors' comments as they are where it quotes a reviewer's, and of a `parley.ForgeDraft` to its
  payload), its name in `builtin`, and a paragraph of the README. Nothing in `threads`, `store`, `format`, `carry`, the
  view, the tool, `apply`, `diff`, `post`, `resolve`, `pending`, `submit`, the flow or the fetch changes. GitLab's own
  `line_code` (a range end's `sha1(path)_<old>_<new>`) is in `lua/parley/forge/gitlab/line_code.lua`, a pure-Lua SHA-1
  on LuaJIT's `bit` adapted from atlas's; folke has none. `Http.request` takes any of `GET`, `POST`, `PUT`, `PATCH` and
  `DELETE`, and a table `body`, sent as JSON in the config text on standard input as `data-raw` (never `data`, which
  would read a leading `@` as a file name), with a `Content-Type: application/json` header unless the request sets one.
  A 2xx answer with an empty body is no data, not an error. A result's `unsent` is set only when the request certainly
  never reached the forge (`curl` could not start, or never connected or never got past the TLS handshake); any other
  failure leaves the outcome unknown. Its error text drops every line that holds a header's value or the token part of
  one (`<token>` in `Bearer <token>`), so no provider's header style can leak. Only `lua/parley/forge/gitlab/` names
  GitLab, its URLs, headers, fields, environment variables, its words for a request (`MR`, "merge request") or its short
  name (`GL`); `tests/unit/config_test.lua` reads every file under `lua/` and `claude/` and fails on them anywhere else,
  but for the comments of the `forge` defaults and the `builtin` line; the review thread header has no exception.
  Everything else names a forge through the provider's `title`, `noun`, `ref`, `label` and `words`. The token reaches
  `curl` on its standard input only (`--config -`), never a command line, a file, a message or `:checkhealth`, which
  tells where a token would come from with `Token.source` and runs nothing. Every token source is tied to a host:
  `forge.token` is a function given the host, a command holding `{host}`, or a table of hosts, never a bare token or a
  command for no host in particular. An option that may hold a token is checked so that an issue tells only the value's
  type. A fetch holds no live thread, so it keeps `Store.update`'s `change` pure and tells `threads` once after
  (`Threads.sync_dir`), as "Two writers of one file" says.
- **Claiming a thread folder.** No folke plugin guards a refresh against a write in flight: snacks renders refreshes in
  the order they arrive and deletes nothing. A fetch deletes the thread files of review threads gone from the forge, so
  `lua/parley/forge/flow.lua` keeps one rule per thread folder: a list of review threads is applied only if no write to
  the folder was in flight at any moment since the list was asked for. Writes (a post, a reply, an edit or a delete of
  a pending comment, a resolve, a submit) queue, one at a time in the order started, and are never dropped, as a
  cut-off write's outcome is unknown. So that a write whose forge call never answers cannot hold the queue, each forge
  call of a write waits at most two minutes (`flow:call`): the write call itself then ends the write as outcome
  unknown, and a `request`, `diff` or `pending` call as failed, nothing sent; either way the next write runs. A write
  drops a running fetch: its late answers are ignored and its `curl` is left to finish, and it runs again from the
  start once the folder's writes are done, its `done` called once, when that run ends. A fetch started while writes are
  queued waits for them. An explicit fetch replaces a running or waiting one, which ends silently with "replaced by
  another fetch"; a quiet fetch gives way to any other, ending silently with "already fetching". A fetch checks
  `flow:fresh()` (no write started since its run began) before it applies a list, so the rule is written where it is
  enforced. A write that may have reached the forge (done, or outcome unknown: `Write.reached`) fetches the folder from
  its `done` (`Write.fetch_after`, which runs `Fetch.dir(dir, { after_write = true })`), so the claim orders that fetch
  after it. A delete of a pending comment the forge answered with a 404, and a submit that sent a summary, run
  `Fetch.dir` from their `done` themselves, as they fetch even when the write call failed. A submit also fetches before
  its write: it starts its write flow from the `done` of a `Fetch.dir`, whatever that fetch's result, so a post of
  unknown outcome settles before the pending comments are listed, and the claim's rules hold for that fetch as for any
  other.
- **Reading a diff.** folke has none: snacks' `gh/render` draws diffs, it does not pair lines.
  `lua/parley/forge/diff.lua` is a module of pure functions, as `carry` and `format` are, after gitsigns'
  `lua/gitsigns/hunks.lua` (`parse_diff_line`) and gitlab.nvim's `lua/gitlab/hunks.lua`: `Diff.hunks` reads a
  unified diff's hunks, `Diff.file` finds the changed file a draft is on by its path on its side, and `Diff.pair`
  gives a line of one side its number on the other: an added line only its new number, a removed one only its old,
  an unmodified one, inside a hunk or outside every hunk, both, the other found from the hunks before it. An empty
  diff pairs every line as unmodified at the same number for a file neither new nor deleted (one only renamed); for
  a new or deleted file it is refused, as a diff the forge left out is, since it shows none of the file's lines. The
  diff is the forge's own, from the provider's `diff`, never a local `git diff`, so the pairing matches the forge's.
  Before pairing, `Post.locate` refuses a draft saved as outdated ("lines removed", "position unsure"), first, so it
  is never offered as a general comment; then carries the draft's lines from its own base to the file at the
  request's head (new side) or base (old side) commit with `Carry.place`, and refuses a range outdated, unsure or
  changed there, one that grew or shrank there (lines added or removed between its ends, which `Carry` does not
  count as a change), and a commit not in the repo.
- **A post whose outcome is unknown.** folke has none, nor has any other plugin looked at. A post must never be
  posted twice nor lost, so the draft's file is marked before anything is sent: `posting` (`parley.Posting`,
  `{ lines, at, number?, paths?, general?, pending?, comment_id? }`: the exact lines to post, when, the request, for
  a new review thread the paths it is sent at, whether it went as a general comment, whether it went to the pending
  review, and for an edit of a pending comment that comment's forge id), written through `Store.update` when the key
  is pressed; if it cannot be written, nothing is sent. While it is set the reply is not modifiable, the post
  commands refuse the draft and the tool's `draft` refuses it, so what is posted is the text at the key press. The
  header says `posting` while the write runs in this Neovim (`rt.post_running`), else `may have been posted`; the
  header, the post commands and delete read that state from `Format.post_state`, and the tool, which cannot know
  whether a post runs, says both in one flag. Every post rewrites `at` just before its send, as it may wait behind
  another write. A failed write removes the mark; an unknown one keeps it, and rewrites `at` to the moment the
  outcome became unknown, as a write call can end a minute or more after it was made. A pending post is marked and
  settled as a live one is, as what it adds is a `You` comment with the posted text.

  An edit of a pending comment is the thread's reply: `:Parley edit` (`Threads.take_back`) makes the comment's text
  the reply, saves `thread.editing = { comment_id }`, and takes the comment out of the file's comments, so the file
  holds no copy of it while it is edited; a fetch leaves it out too, as its text is in the reply. The header says
  `editing` after the posting state while `editing` is set, so an edit whose reply was emptied, still an edit, shows.
  The comment taken back is kept in memory (`rt.taken_back`), so discarding the edit puts it back; the discard of an
  edit then fetches the folder (`Pending.discard`), so the copy put back is checked against the forge at once, and
  one taken back before a restart comes back with that fetch. Posting the edit calls `edit_pending` in either mode,
  as an edit reaches no one, and done, `Threads.posted` adds the comment back with the new text and clears the reply,
  mark and `editing`. A 404 on it (the comment was submitted, or deleted on the forge) keeps the reply as an edit of
  none (`Threads.set_editing(thread, nil)`), so posting again adds a new comment; when the comment was a pending new
  review thread's, the file is made a draft again (`Threads.make_draft`: its forge ref back to the forge, host and
  repo, `editing` cleared, and the word a fetch marked it gone with, `Apply.gone_mark`, cleared, as `Post.locate`
  refuses a draft marked outdated), so posting again adds a new review thread on its lines. What posting again does
  is said only once the draft was changed so; a draft whose mark was discarded during the post is left as it is.

  The next fetch settles a post of unknown outcome, in `Apply.apply` (its local `settle`), before files are matched,
  for each file of the request's forge, host and repo whose mark is set: a reply is found as a comment of `You`'s
  with the mark's lines that the file does not hold yet (one with a forge id the file lacks, or one more such comment
  than the file holds), and its reply is cleared; an edit is found when a comment with the mark's `comment_id` holds
  the mark's lines (a published comment may share the id), and its reply, mark and `editing` are cleared; a new review
  thread is found, only for the request its mark names (a mark naming none is never settled as a new review thread),
  as a review thread no file holds whose first comment is `You`'s with the mark's lines, on one of its paths, a draft
  on that review thread's side and lines taking it first, and the draft's file takes its `thread_id`. Side and lines
  are not otherwise compared, as a provider reads a position back its own way. Lines compare without trailing blank
  lines and with `\r\n` as `\n`. A miss removes the mark only from a fetch that started at least a minute after `at`
  (a proxy's 502 can come while the forge is still acting), and a general comment's mark is never settled, as a fetch
  does not see general comments; delete discards it. The mark is in the file, so it survives a restart.

  Before `settle`, `Apply.apply`'s local `carry_submitted` carries each pending new review thread over the submit of
  its review, where the forge then gives it another id: a file whose review thread is a pending one (`forge.pending`)
  that is no longer given takes the first review thread given that no file holds whose first comment is `You`'s with
  the text of the file's first comment, on the file's path, one on the file's side and lines first, as `settle` takes a
  draft's. Files are carried in id order, those on a review thread's side and lines before the rest, each put under
  the id of the review thread it takes, so no two files take one; nothing is carried when an entry given names no
  review thread, as the pending one may then be among them. Not found, the file is gone as any other is.
- **Which processes may block.** Local `git` is run and waited for (`run_git` in `lua/parley/store.lua`,
  `Remote.of` in `lua/parley/forge/remote.lua`), as sidekick's `Util.exec` (`lua/sidekick/util.lua`) and snacks'
  `lua/snacks/gitbrowse.lua` wait on local commands, without a time limit. A request to a forge (`Http.request`)
  and a `forge.token` command (`lua/parley/forge/token.lua`, stopped after `Token.timeout_ms` with every process it
  started: `taskkill /T`, run from System32, on Windows, its process group elsewhere; once the command has ended its
  pid may be another process's, so then nothing is killed on Windows, and only its group elsewhere) never block:
  each is run with `vim.system` and an exit callback, and answers on the main loop.
- **The two forms of a base.** A thread's `base` is a snapshot of the text (`{ snapshot }`) or a commit and path
  (`{ commit, path }`), the form a fetched review thread has. The text a base names is read only through
  `Store.base_text` (a fetch first reads the commit texts it needs with one git process, `Store.prime`, into what
  `base_text` keeps), and `Carry.place` is the one function that finds a thread's lines from it; `Carry.outdated` is
  the one rule for the outdated word a thread shows. A commit's text is read in the checkout `Store.locate` last
  found for the thread folder, so there is none for a folder never located. This is parley's own, as a thread knows
  only its folder; folke passes the repo to each git function (lazy `lua/lazy/manage/git.lua`).
- **The Claude Code plugin.** sidekick drives agents through terminals and has no hooks or skills. `claude/` is a
  Claude Code plugin (`.claude-plugin/plugin.json`, the `parley` skill, a `Stop` hook running the tool's `stop`),
  and `.claude-plugin/marketplace.json` at the repo root makes the repo its marketplace. Claude Code may run
  the plugin from a copy in its plugin cache, so the entry script can find parley's code from outside the checkout.
  Any change under `claude/` raises the `version` in `claude/.claude-plugin/plugin.json`, as a cached copy keeps the
  old skill and hook until the version changes.

## 1. Repository layout

Convention:

```
<name>.nvim/
  lua/<name>/init.lua        setup() and public API
  lua/<name>/config.lua      defaults, setup, options
  lua/<name>/util.lua        notify wrappers and small helpers
  lua/<name>/health.lua      :checkhealth <name> (bigger plugins only)
  lua/<name>/<feature>.lua   one file per concern; subfolders (view/, sources/) once there are several
  plugin/<name>.lua          optional, tiny
  doc/<name>.nvim.txt        vimdoc, generated from README.md
  tests/minit.lua            test bootstrap
  tests/*_spec.lua           specs
  scripts/test               one-line wrapper to run the tests
  .github/workflows/ci.yml   calls a shared workflow
  stylua.toml selene.toml vim.yml .editorconfig LICENSE README.md CHANGELOG.md
```

What each plugin actually has:

| Plugin | `plugin/` | `tests/` | `scripts/` | `health.lua` | `util.lua` |
| --- | --- | --- | --- | --- | --- |
| sidekick | no | yes | test, docs | yes | yes |
| persistence | no | no | no | no | no (2 files: init, config) |
| ts-comments | no | yes | test | no | no (3 files) |
| flash | no | yes | test, docs | no | yes, plus `hacks.lua` |
| todo-comments | `todo.vim` | no | no | no | yes |
| lazydev | no | no | no | no | yes |
| trouble | no | yes | test, docs | no | yes |
| which-key | `which-key.lua` | yes | test, docs | yes | yes |
| snacks | `snacks.lua` | yes | test, docs | yes | `util/` |
| noice | no | yes | test | yes | `util/` |

Why: the split mirrors responsibilities, so a reader can guess the file before searching. Small plugins skip what
they do not need; persistence.nvim is two files and is still a complete folke plugin.

parley: `init.lua` (`setup`, forwarding to `actions.lua`), `config.lua`, `util.lua`, `health.lua`, `attach.lua`
(the autocommands that attach code buffers to their threads), one module per store or service (`threads`, `pane`,
`store`, `watch`, `carry`, `format`, `merge`, `agent`), `list.lua` (the list of a thread folder's threads `:Parley
list` shows, in a snacks picker or `vim.ui.select`), `cli.lua` (the command-line tool's commands), `keys.lua`,
`command.lua` (`:Parley`), and `view/` for drawing: `view/init.lua` (the autocommands that keep threads drawn),
`view/code_win.lua` and `view/thread_buf.lua` (the classes of section 15), `view/layout.lua`, `view/render.lua`,
`view/highlights.lua` and `view/workarounds.lua`, and `forge/` for reading and writing a forge's review threads:
`forge/init.lua` (the provider types, the registry of forges, a draft's forge stamp, a review thread's header words,
and `apply`, `refetched`, `fetch` and `setup` forwarding to their modules), `forge/apply.lua` (fetched review threads
written into thread files, the posts whose outcome was unknown settled, and the fetch's counts), `forge/flow.lua`
(`parley.ForgeFlow`, a flow on a forge run as a coroutine, the claim on each thread folder, and the way from a thread
folder to a forge), `forge/fetch.lua` (the fetch, by thread folder or by buffer, and the fetch when a branch's first
file is opened), `forge/write.lua` (the steps every write flow shares), `forge/post.lua` (posting a draft, a reply or
a general comment, to the pending review or as a comment, an edit of a pending comment, and post all),
`forge/pending.lua` (deleting a pending comment on its forge, and discarding a reply, which for an edit of a pending
comment may fetch the comment back; taking one back to edit is in `actions` and `threads`), `forge/submit.lua`
(submitting the pending review), `forge/review_list.lua` (the list a submit shows in a snacks picker; it and `list.lua`
are the only modules that require snacks, each only when its list is shown), `forge/resolve.lua` (resolving a review
thread on its forge), `forge/diff.lua` (a forge's unified diff read to pair a line's old and new numbers),
`forge/http.lua` (a request through `curl`),
`forge/remote.lua` (a checkout's host and repo), `forge/token.lua` (where a host's token comes from),
`forge/ATLAS-LICENSE`, and a folder per provider, `forge/gitlab/` (`init.lua`, the provider and its write payloads;
`api.lua`, its requests and paging; `map.lua`, its review threads as thread fields; `line_code.lua`, GitLab's code for a
line of a diff). A module outside `forge/` reaches a forge feature by requiring `parley.forge.<module>` inside the
function that uses it, as flash `commands.lua` returns `require("flash.plugins.treesitter").jump(opts)`: `actions` so
requires `parley.forge.post`, `parley.forge.pending`, `parley.forge.submit` and `parley.forge.resolve`, `health`
`parley.forge.remote`, `parley.forge.token` and `parley.forge.review_list`. `actions` requires `parley.list` the same
way, though it is not a forge module.
`forge/init.lua` keeps four forwards: `fetch`, for `:Parley fetch`; `setup`, called by parley's `setup`; `refetched`,
which `actions` asks before deleting a review thread; and `apply`, which only tests call. The steps every write flow
shares (where it writes, asking for the request and refusing one not open, reading a write call's answer and whether
it may have reached the forge, the fetch after a write, refusing a thread of another repo or a pending new review
thread) live in `forge/write.lua`, which `forge/post.lua`, `forge/pending.lua`, `forge/submit.lua` and
`forge/resolve.lua` use; a range of lines in words is `Format.span`. Outside `lua/`, `claude/` is the Claude Code
plugin (its `.claude-plugin/plugin.json`, `hooks/hooks.json`, and the `parley` skill with the tool's entry script,
`skills/parley/parley.lua`), and `.claude-plugin/marketplace.json` makes the repo a marketplace for it.

No folke plugin has a `.luarc.json`. flash, ts-comments and todo-comments carry a `.neoconf.json` (an older
mechanism); the newer approach is that lazydev.nvim supplies the workspace libraries *(inference from the absence
of `.luarc` files and from lazydev being folke's own tool for this)*.

`.gitignore` (flash.nvim, identical elsewhere) ignores `/.tests`, `/doc/tags`, `*.log`, `/.repro`, `/debug`.

## 2. `config.lua` and `setup(opts)`

Convention:

- `local defaults = { ... }` is private to `config.lua`, annotated with `---@class <name>.Config`, and every
  option carries a comment on the same line or the line above.
- `setup(opts)` deep-merges: `vim.tbl_deep_extend("force", {}, defaults, opts or {})`. The leading `{}` makes the
  result a fresh table so `defaults` is never mutated. sidekick merges `vim.deepcopy(defaults)`, so no table of the
  defaults is shared with the result either.
- The merged table is read as `Config.dir` through a metatable on the module. This is the dominant style: flash,
  lazydev, trouble, which-key and sidekick.
  - flash, lazydev and trouble keep a private `local options`, and `__index` calls `setup()` on first access, so
    the plugin works when the user never called it. which-key does the same with `M.options`.
  - sidekick starts from a copy of the defaults (`local config = vim.deepcopy(defaults)`), so reading needs no
    setup.
  - The older style is a `M.options` field read as `Config.options.dir`: persistence, todo-comments, ts-comments.
- The module is annotated as a class extending the options (sidekick `---@class sidekick.config: sidekick.Config`,
  lazydev `---@class lazydev.Config.mod: lazydev.Config`), so `Config.x` is typed.
- `init.lua`'s `setup` just calls `require("<name>.config").setup(opts)`, then starts the plugin.

Example, persistence.nvim `lua/persistence/config.lua` (the whole file):

```lua
local M = {}

---@class Persistence.Config
local defaults = {
  dir = vim.fn.stdpath("state") .. "/sessions/", -- directory where session files are saved
  -- minimum number of file buffers that need to be open to save
  -- Set to 0 to always save
  need = 1,
  branch = true, -- use git branch to save session
}

---@type Persistence.Config
M.options = {}

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", {}, defaults, opts or {})
  vim.fn.mkdir(M.options.dir, "p")
end

return M
```

Metatable variant, lazydev.nvim `lua/lazydev/config.lua`:

```lua
---@class lazydev.Config.mod: lazydev.Config
local M = {}
...
return setmetatable(M, {
  __index = function(_, key)
    options = options or M.setup()
    return options[key]
  end,
})
```

parley follows lazydev and adds a `__newindex`, as snacks' `Snacks.config` has, so `:Parley bars` can set
`Config.bars`. `lua/parley/config.lua`:

```lua
---@class parley.config: parley.Config
local M = {}
...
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
```

Every module reads `Config.x` when it runs; nothing reads `Config.options`, and nothing keeps an option in a local
at require time. `local defaults = { ... }` stays a table literal ending in `}` on a line of its own, as the README
and vimdoc tests extract it with `\nlocal defaults = ({.-\n})\n` (flash's `docs.lua` pattern, section 14).

### Checking options

No folke plugin uses `vim.validate` on options. Two check them by hand after merging:

- sidekick's `Config.validate(key, allowed)` checks one option against a type or a list of values and reports a
  wrong one with `Util.error`, leaving the value as it is. `setup` calls it for four options, at the end of the
  part it schedules. `lua/sidekick/config.lua`:

  ```lua
  if type(t) == "table" then
    if not vim.tbl_contains(t, value) then
      err = ("Invalid value for option `opts.%s`\n- found: `%s`\n- expected: `%s`"):format(
  ```

- which-key collects what it finds in `Config.issues`, a list of `{ opt, msg }`, warns once that there are
  issues, and lists them in `:checkhealth which-key` as `` `opts.<opt>`: <msg> ``. `lua/which-key/config.lua`:

  ```lua
  ---@type {opt:string, msg:string}[]
  M.issues = {}
  ```

parley combines the two. A private `check()` in `config.lua` runs on every `setup`, after the merge. Each wrong
value is replaced by its default, so parley keeps working and no later Lua error follows, and is recorded in
`Config.issues` (a list of `{ key, msg }`, emptied by each `setup`). `setup` reports them in one `Util.error`
notification, each as `opts.<key>: expected ..., got ...`, and `:checkhealth parley` lists them as warnings
(`lua/parley/health.lua`). Unknown keys are not reported. A right value that cannot be followed is kept, not an
issue: `forge.review_list = "picker"` when snacks cannot be required is a `Util.warn` of its own from `setup`, the
question is used, and `:checkhealth parley` warns of it.

Idempotence: every plugin studied lets `setup()` run again and simply re-applies. persistence re-creates its
augroup with `clear = true`; todo-comments' `highlight.start()` calls `stop()` first; trouble re-creates its
command. The one exception is snacks.nvim, which refuses a second call:

```lua
-- snacks.nvim lua/snacks/init.lua
if M.did_setup then
  return vim.notify("snacks.nvim is already setup", vim.log.levels.ERROR, { title = "snacks.nvim" })
end
M.did_setup = true
```

parley re-applies: a second `setup` replaces its settings, keys and autocommands, and reloads the threads when
`dir` changed. `require("parley").did_setup` only records that the user called `setup`, for `:checkhealth`; the
metatable's own setup on first access does not count.

Neovim version check: trouble, lazydev and snacks check `vim.fn.has("nvim-0.x")` at the top of `setup` and
report with `vim.notify_once(..., ERROR, { title = ... })` followed by `error(msg)`. parley notifies the same way
and returns, without `error(msg)`, so the user sees no traceback.

Deferring work to after startup: todo-comments, which-key and noice check `vim.v.vim_did_enter` and run the heavy
part on `VimEnter` (or `vim.schedule`) if startup is not finished. lazydev schedules its buffer setup with
`vim.schedule`, and sidekick schedules most of its `setup` after the merge, creating only `:Sidekick` at once.

Checklist:
- [ ] Defaults private, one table literal, `---@class <name>.Config`, every option commented.
- [ ] `vim.tbl_deep_extend("force", {}, vim.deepcopy(defaults), opts or {})`.
- [ ] Options read as `Config.x` through the metatable, when used, everywhere.
- [ ] Every option checked in `check()`; a wrong value is replaced by its default and recorded in `Config.issues`.
- [ ] `setup()` safe to call twice.
- [ ] Minimum Neovim version checked once, in `setup`.

## 3. `init.lua`

Convention: thin. Either it holds the whole public API itself (persistence) or it holds `setup` and forwards every
other key to an API module through a metatable, so `require("<name>").foo()` loads the API on first use.

flash.nvim `lua/flash/init.lua` (the whole file):

```lua
---@type Flash.Commands
local M = {}

---@param opts? Flash.Config
function M.setup(opts)
  require("flash.config").setup(opts)
end

return setmetatable(M, {
  __index = function(_, k)
    return require("flash.commands")[k]
  end,
})
```

trouble.nvim `lua/trouble/init.lua` is the same shape, forwarding to `trouble.api`. ts-comments' `init.lua` is only
`setup`. sidekick's `init.lua` holds `setup` and a few API functions that call into their modules.

parley's `lua/parley/init.lua` is flash's shape: `did_setup`, `setup`, and a metatable forwarding every other key
to `parley.actions`. `setup` checks the Neovim version, calls `Config.setup`, then each module's `setup` in a fixed
order, and attaches the buffers already loaded (`Attach.all()`) last. The autocommands that attach code buffers
live in `lua/parley/attach.lua` (`Attach.setup`), not in `init.lua`.

## 4. `plugin/` and lazy loading

Convention: most folke plugins have **no `plugin/` directory at all** (persistence, flash, ts-comments, lazydev,
trouble, noice). Loading is left to lazy.nvim: the README spec gives `event`, `cmd` or `keys`, and lazy.nvim calls
`setup(opts)`. Where a `plugin/` file exists it is tiny and requires modules lazily:

- todo-comments `plugin/todo.vim` defines commands whose bodies call `lua require(...)` only when run:

  ```vim
  command! -nargs=* TodoQuickFix lua require("todo-comments.search").setqflist(<q-args>)
  ```

- which-key `plugin/which-key.lua` calls `setup()` 500 ms after startup if the user never did.
- snacks `plugin/snacks.lua` is the single line `require("snacks")`.

No folke plugin uses a `vim.g.loaded_<name>` guard. A plugin file runs once per startup, and `setup()` is
idempotent, so there is nothing to guard. Disabling at runtime is done with an option or a `vim.g` flag that is
read when needed (lazydev: `vim.g.lazydev_enabled`).

Deferred requires: modules require their siblings at the top (`local Config = require("flash.config")`), but
reach for heavier or cyclic modules inside the function that needs them:

```lua
-- flash.nvim lua/flash/commands.lua
function M.treesitter(opts)
  return require("flash.plugins.treesitter").jump(opts)
end
```

parley: `view/code_win.lua` requires `view/workarounds.lua` at the top, so `workarounds.lua` requires
`parley.view.code_win` inside each function that uses it (`local CodeWin = require("parley.view.code_win")`).

Checklist:
- [ ] `plugin/<name>.lua` (if any) defines commands only; no top-level `require` of the plugin's modules.
- [ ] No `vim.g.loaded_<name>` guard needed.
- [ ] Heavy or cyclic modules required inside functions.

## 5. Keymaps

Convention:

- **Global keys are the user's.** None of the plugins sets a global `<leader>` map. The README shows the suggested
  keys as a lazy.nvim `keys` spec with a `desc` for each. persistence's README suggests plain `vim.keymap.set`
  lines instead.
- **Keys inside the plugin's own windows are defaults in config**, as a `keys` table, and `false` turns one off.
  trouble.nvim `lua/trouble/view/init.lua`:

  ```lua
  for k, v in pairs(self.opts.keys) do
    if v ~= false then
      self:map(k, v)
    end
  end
  ```

  Those maps are buffer-local with `nowait = true` (trouble `view/window.lua`: `buffer = self.buf, nowait = true`).
- **The one exception maps global keys and is careful about it.** flash maps `f F t T ; ,` by default (config
  `modes.char.keys`), skips any key equal to `mapleader`/`maplocalleader`, and does not override `;` or `,` if the
  user already mapped them:

  ```lua
  -- flash.nvim lua/flash/plugins/char.lua
  for _, key in ipairs({ ";", "," }) do
    local mapping = vim.fn.maparg(key, "n", false, false)
    if keys[key] == key and mapping ~= "" then
      keys[key] = nil
    end
  end
  ```

- `desc` style: in README key specs, either the action name ("Flash", "Flash Treesitter") or the action with the
  plugin in parentheses ("Diagnostics (Trouble)", "Symbols (Trouble)"). In-window keys take their `desc` from the
  action name (trouble).

Checklist:
- [ ] Default keys come from `config.keys`; `false` disables one.
- [ ] Buffer-local where possible; never clobber a mapping the user already has (check `maparg`).
- [ ] Every map has a `desc`.

## 6. User commands

Convention: one command named after the plugin in PascalCase (`:Trouble`, `:LazyDev`, `:Lazy`, `:Noice`,
`:WhichKey`), with subcommands as the first argument, `nargs = "*"` (noice: `"?"`), a `complete` function, and a
`desc`. Both the body and completion `require` the command module lazily. Created in `setup` by trouble, lazydev,
which-key and noice; created in `plugin/` by todo-comments (whose commands are separate, `:TodoQuickFix` and so
on, the older style).

lazydev.nvim `lua/lazydev/config.lua` and `lua/lazydev/cmd.lua`:

```lua
vim.api.nvim_create_user_command("LazyDev", function(...)
  require("lazydev.cmd").execute(...)
end, {
  nargs = "*",
  complete = function(...)
    return require("lazydev.cmd").complete(...)
  end,
  desc = "lazydev.nvim",
})
```

```lua
---@type table<string, fun(args: string[])>
M.commands = {
  debug = function() ... end,
  lsp = function() ... end,
}

function M.execute(input)
  local prefix, args = M.parse(input.args)
  prefix = prefix and prefix ~= "" and prefix or "debug"
  if not M.commands[prefix or ""] then
    return Util.error("Invalid command")
  end
  M.commands[prefix](args)
end

function M.complete(_, line)
  local prefix, args = M.parse(line)
  if #args > 0 then
    return {}
  end
  return vim.tbl_filter(function(key)
    return key:find(prefix, 1, true) == 1
  end, vim.tbl_keys(M.commands))
end
```

With no subcommand, the command does something sensible: lazydev runs `debug`, trouble opens a `vim.ui.select`
of its modes, `:Lazy` opens its UI. An unknown subcommand is reported with `Util.error`, not thrown.

Checklist:
- [ ] One `:<Name>` command; subcommands in a `name -> function` table.
- [ ] Completion derived from that table, filtered by prefix.
- [ ] Unknown subcommand: error notification. No subcommand: a useful default.

## 7. Highlights

Convention:

- Names are the plugin name in PascalCase plus PascalCase parts: `FlashBackdrop`, `FlashPromptIcon`,
  `TroubleIconArray`, `WhichKeyIconAzure`, `TodoFgTODO` (todo-comments keeps the keyword verbatim).
- Defined with `default = true`, so a colourscheme or the user can define them first and win.
- Usually as links to standard groups, held in a table that doubles as documentation.
- Computed colours (blends, contrast) are re-derived on `ColorScheme`.

which-key.nvim `lua/which-key/colors.lua`:

```lua
M.colors = {
  [""] = "Function", -- the key
  Separator = "Comment", -- the separator between the key and its description
  Group = "Keyword", -- group name
  ...
}

function M.setup()
  for k, v in pairs(M.colors) do
    vim.api.nvim_set_hl(0, "WhichKey" .. k, { link = v, default = true })
  end
  M.fix_colors()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("wk-colors", { clear = true }),
    callback = M.fix_colors,
  })
end
```

Computed colours, todo-comments `lua/todo-comments/config.lua` and `highlight.lua`:

```lua
vim.cmd("hi def TodoBg" .. kw .. " guibg=" .. hex .. " guifg=" .. fg .. " gui=" .. bg_gui)
...
vim.api.nvim_create_autocmd("ColorScheme", {
  group = group,
  callback = function(ev)
    vim.defer_fn(require("todo-comments.config").colors, 10)
  end,
})
```

How they handle `ColorScheme` differs:
- flash sets its links once, at module load (`M.setup()` at the bottom of `flash/highlight.lua`), with no
  `ColorScheme` autocommand. *(inference: default links survive `:hi clear`, so plain links need no refresh)*
- which-key and trouble set links once and use `ColorScheme` only for derived state.
- todo-comments re-computes its colours on `ColorScheme`.
- snacks keeps every group it set and re-applies all of them on `ColorScheme` (`Snacks.util.set_hl`).

The README documents every group in a table (flash: "Highlights"; trouble: "Colors", generated between
`<!-- colors:start -->` markers).

Checklist:
- [ ] `<Name>` + PascalCase parts.
- [ ] `default = true` on every `nvim_set_hl`.
- [ ] Links where a standard group fits; computed groups re-derived on `ColorScheme`.
- [ ] Every group listed in the README.

## 8. Autocommands

Convention: create the group with `{ clear = true }` at the point the autocommands are (re)made, so a second call
replaces rather than duplicates. Delete it on disable with `pcall(vim.api.nvim_del_augroup_by_name, name)`.

persistence.nvim `lua/persistence/init.lua`:

```lua
function M.start()
  M._active = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("persistence", { clear = true }),
    callback = function() ... end,
  })
end

function M.stop()
  M._active = false
  pcall(vim.api.nvim_del_augroup_by_name, "persistence")
end
```

Group names are not consistent across the plugins:
- lower-case plugin name: `persistence`, `flash`, `lazydev`, `wk`
- plugin name plus purpose: `flash_char`, `lazydev-integrations`, `wk-colors`, `noice_lsp_progress`
- dotted: `trouble.main`, `trouble.colorscheme`, `noice.message`
- PascalCase: `Todo`, `NoiceRouter`

Of the 29 `nvim_create_augroup` calls in persistence, todo-comments, flash, lazydev, trouble, which-key, noice and
lazy, 27 pass `clear = true`; the other two (trouble `view/window.lua`, lazy `view/float.lua`) take `clear` as a
parameter for per-window groups. sidekick's three all pass `clear = true`. Splitting by concern (one group per
module) is what makes clearing safe.

**One group per module or per object.** A module owns the group its autocommands go in (snacks `indent.lua` has
`snacks_indent`, `words.lua` has `snacks_words`, sidekick `cli/watch.lua` has `sidekick.watch`). An object with a
lifetime owns a group named with its id, made when it is made and deleted when it closes (sidekick
`cli/terminal.lua`, `"sidekick_cli_" .. self.id`; trouble `view/window.lua`, `"trouble.window." .. self.id`).

**A module that sets itself up lazily guards with `did_setup`**, so a second use does not set it up again. trouble
`lua/trouble/view/treesitter.lua`:

```lua
M.did_setup = false
function M.setup()
  if M.did_setup then
    return
  end
  M.did_setup = true
```

parley:

- Each module that makes autocommands creates its own group with `clear = true` in its `setup`, every time `setup`
  runs, named `parley.<module path>` (the dotted style of trouble and sidekick):

  | module | group |
  | --- | --- |
  | `lua/parley/agent.lua` | `parley.agent` |
  | `lua/parley/attach.lua` | `parley.attach` |
  | `lua/parley/view/init.lua` | `parley.view` |
  | `lua/parley/view/highlights.lua` | `parley.view.highlights` |
  | `lua/parley/view/thread_buf.lua` | `parley.view.thread_buf` |

- Order matters where two groups handle one event: autocommands run in the order they were made. The thread
  buffers' handlers run before the view's, so `View.setup` calls `ThreadBuf.setup` before making its own.
- `ThreadBuf` also sets itself up on first use (`ThreadBuf.ensure`), guarded by a module-local `did_setup`, so
  making a thread buffer never makes its handlers again after the view's.
- A subscription that must happen once (`Threads.on_change`, `ThreadBuf.on_redraw`,
  `Workarounds.on_textoff_change`) is guarded by a module-local `did_subscribe`, as in `watch.lua` and
  `forge/fetch.lua`, which make no autocommands of their own. This guard is parley's own: no
  folke plugin has one ("Where folke has no pattern").
- `desc` on every autocommand says whose it is (`"parley: view"`); nothing searches by it.
- The scratch window `Util.edit` opens is an object with a lifetime: its buffer-local autocommands go in a group of
  its own, `parley.edit.<buffer>`, made when the window opens and deleted when it closes, as trouble's
  `"trouble.window." .. self.id`.
- parley has no disable, so no module's group is ever deleted.

**Parley's ruling:** `setup` re-creates its groups with `clear = true` on every call, as persistence's `start()`
does, rather than returning early behind a run-once guard as snacks' `enable()` (`if M.enabled then return end`)
and sidekick's `nes` `setup()` (`if M.did_setup then return end`) do. Calling `setup` again replaces parley's
autocommands, and brings back a group a user cleared. `did_setup` is only for a module that sets itself up on
first use.

Plugin events for users: persistence fires `User` autocommands named `Persistence<Event>`:

```lua
function M.fire(event)
  vim.api.nvim_exec_autocmds("User", {
    pattern = "Persistence" .. event,
  })
end
```

and lists them in the README ("Events": `PersistenceLoadPre`, `PersistenceSavePost`, ...). sidekick does the same
through `Util.emit(event, data)` in `lua/sidekick/util.lua` (`SidekickCliAttach`, `SidekickNesDone`, ...).

**Parley's ruling:** parley's modules tell each other about changes through listener lists, not `User` events:
`Threads.on_change(fn)` and `ThreadBuf.on_redraw(fn)` add `fn` to a list, and `Workarounds.on_textoff_change(fn)`
takes the one callback the view gives it. No user needs a parley event yet; when one does, it is a `User` event
named `Parley<Event>`, listed in the README.

Checklist:
- [ ] One group per module (or per object), `parley.<module path>`, made with `clear = true` in `setup`.
- [ ] A module that sets itself up on first use guards that with `did_setup`; `setup` itself has no run-once guard.
- [ ] Groups that handle the same event are made in the order their handlers must run.
- [ ] Disable/stop (if any) deletes the group with `pcall`.
- [ ] Any `User` events are `<Name><Event>` and listed in the README.

## 9. Errors and notifications

Convention: a `util.lua` with `notify`, `info`, `warn`, `error`, each passing a `title` equal to the plugin name.
Messages carry no "plugin:" prefix, because the title says it. Messages may be a list of lines (joined with
`\n`), and some plugins render them as markdown in the notification window.

lazydev.nvim `lua/lazydev/util.lua` (which-key and trouble have the same function):

```lua
---@alias NotifyOpts {level?: number, title?: string, once?: boolean}

---@param msg string|string[]
---@param opts? NotifyOpts
function M.notify(msg, opts)
  opts = opts or {}
  msg = type(msg) == "table" and table.concat(msg, "\n") or msg
  msg = vim.trim(msg)
  return vim[opts.once and "notify_once" or "notify"](msg, opts.level, {
    title = opts.title or "lazydev.nvim",
    ...
  })
end

function M.warn(msg, opts)
  M.notify(msg, vim.tbl_extend("keep", { level = vim.log.levels.WARN }, opts or {}))
end
```

Title text varies: `"lazydev.nvim"`, `"which-key.nvim"`, `"snacks.nvim"`, `"Trouble"`, `"TodoComments"`.

`error()` is for programmer errors and hard stops (`"Todo: no color for " .. kw`, the version checks).
User-facing conditions (no results, bad command, bad config) are notifications. Deprecations use
`vim.notify_once` (flash: `"flash: \`opts.highlight.label\` is deprecated, use \`opts.label\` instead"`; note the
prefix there, as flash has no title wrapper).

**Parley's ruling:** parley's messages start with `parley: ` as well as carrying the title `parley.nvim`, as plain
`vim.notify` drops the title and only a notifier plugin draws it. `lua/parley/util.lua` has `notify`, `warn`, `error`
and `error_once`, `choose`, a blocking question with buttons, and `ask`, a yes or no asked with `choose`; every
user-facing message goes through it. `choose` calls `confirm()` with its buttons inside `pcall`, as snacks'
`lua/snacks/bufdelete.lua` does, since <C-c> makes `confirm()` raise; that, like <Esc>, is no answer. It also has
`edit`, which asks for text of several lines in a scratch window, a markdown float, opened as changed, and gives the
lines last written when it closes saved, or nil when it closes with changes unsaved ("Writing to a forge").

Checklist:
- [ ] One notify helper; `title` is the plugin name.
- [ ] Users see notifications, never a Lua traceback, for anything they can cause.

## 10. Types and annotations

Convention: LuaLS annotations, applied where they help rather than on every function.

- `---@class <name>.Config` on the defaults table, with `---@field` only for fields not visible in the table.
  Inline `---@type` beside an option documents a union: `pos = "start", ---@type "start" | "end" | "range"`
  (flash config).
- `---@alias` for shapes used in several places: `---@alias TSCommentsSpec string|string[]|table<string,string|string[]>`.
- `---@param opts? <name>.Config` on `setup`.
- `---@private` or a leading underscore (`M._active`, `M._setup`, `M._options`) for internals that must be on `M`.
- `---@cast` and `---@diagnostic disable-next-line` where LuaLS needs help.

Class naming differs by age *(inference: from which plugins are newer)*:
- older: `TodoOptions`, `TSCommentsOptions`, `NoiceConfig`
- PascalCase namespace: `Persistence.Config`, `Flash.Config`, `Flash.State`
- lower-case namespace (newest): `lazydev.Config`, `trouble.Config`, `snacks.win.Config`, `wk.Opts`,
  `sidekick.cli.Terminal`

parley uses the newest: `parley.Config` on the defaults, `parley.Opts` for what `setup` takes, `parley.config` on
the module, and `parley.CodeWin`, `parley.ThreadBuf`, `parley.Thread` for its classes and records.

Checklist:
- [ ] `<name>.Config` on defaults; `<name>.<Thing>` for each data shape, declared once where it is owned.
- [ ] `---@param`/`---@return` on public functions whose types are not obvious.

## 11. Code style

Every folke plugin studied has the same `stylua.toml`:

```toml
indent_type = "Spaces"
indent_width = 2
column_width = 120
[sort_requires]
enabled = true
```

the same `selene.toml` (`std="vim"`, `mixed_table="allow"`), the same `vim.yml` (selene globals: `vim`, `jit`,
`Snacks`, and busted's `describe`, `it`, `assert`, `before_each`), and the same `.editorconfig`:

```ini
root = true

[*]
insert_final_newline = true
indent_style = space
indent_size = 2
charset = utf-8
```

*(inference: identical files are synced from a shared template repo; the `update.yml` workflow in each repo
points that way)*

Other habits seen throughout:
- Double quotes for strings (stylua's default).
- `local M = {}` ... `return M`.
- Requires at the top, sorted (stylua sorts them), bound to PascalCase locals: `local Config = require(...)`,
  `local Util`, `local Repeat`, `local Workspace`. The newer plugins are near uniform: of the locals bound to one of
  the plugin's own modules, trouble has about 75 PascalCase and none lower-case, which-key about 46 to 2 (both
  `local wk = require("which-key")`), and sidekick about 67 to 1. A require inside a function follows the same rule
  (sidekick `local Nes = require("sidekick.nes")`). Older code mixes the two (todo-comments' `init.lua` has
  `local config = require("todo-comments.config")`); it is not a model.
- Private helpers are `local function name()`; constants are rare and lower-case tables, upper-case only for true
  constants (flash `Util.ESC`).
- Short aliases at the top for repeated namespaces: `local uv = vim.uv or vim.loop`, `local e = vim.fn.fnameescape`
  (persistence). Most code writes `vim.api.` in full.
- `-- stylua: ignore` above hand-aligned tables (trouble highlight table, flash suggested keys).

parley:

- Every required parley module is bound to a PascalCase local named for the module: `Config`, `Util`, `Threads`,
  `Pane`, `Store`, `Carry`, `Format`, `Watch`, `Keys`, `View`, `Layout`, `Render`, `Highlights`, `CodeWin`,
  `ThreadBuf`, `Workarounds`. Tests follow the same rule. A local holding one function or value from a module is
  named for that value (`local carry = require("parley.carry").carry`, `local info = require("parley.pane").of(buf)`).
- Aliases of Neovim's own namespaces stay lower-case: `local api = vim.api`, `local fn = vim.fn`.
- Inside a class's own file the class table has a short upper-case name (`CW` in `code_win.lua`, `TB` in
  `thread_buf.lua`). `code_win.lua` returns `CW`, which other files bind as `CodeWin`; `thread_buf.lua` keeps `TB`
  private and returns its module `M`, which other files bind as `ThreadBuf` (section 15).

**Parley's ruling:** 4-space indent, 120 columns (`stylua.toml` in the repo), where folke uses 2 spaces.

Checklist:
- [ ] `stylua --check` passes with the repo's `stylua.toml`.
- [ ] Requires sorted, module locals PascalCase, Neovim aliases lower-case.

## 12. Tests

Convention: tests run headless with Neovim's own Lua (`nvim -l`), bootstrapped by `tests/minit.lua`, which uses
`lazy.minit` to install the plugin under test plus its test dependencies into `.tests/`. The specs are busted
style (`describe`, `it`, `before_each`, `assert.same`) run by mini.test's busted emulation (`--minitest`) or busted
(`--busted`). They run in the same Neovim process as the code under test.

flash.nvim `tests/minit.lua`:

```lua
#!/usr/bin/env -S nvim -l

vim.env.LAZY_STDPATH = ".tests"
...
require("lazy.minit").setup({
  spec = {
    {
      dir = vim.uv.cwd(),
      opts = {},
    },
  },
})
```

`scripts/test`:

```bash
nvim -l tests/minit.lua --minitest "$@"
```

A spec, flash.nvim `tests/config_spec.lua`:

```lua
describe("config", function()
  before_each(function()
    Config.setup()
  end)

  it("processes modes", function()
    Config.setup({ modes = { foo = { bar = true } } })
    assert.is_true(Config.modes.foo.bar)
  end)
end)
```

Tests also guard conventions: ts-comments' `config_spec.lua` asserts the language table in `config.lua` is sorted.

CI: `.github/workflows/ci.yml` is a few lines that call a shared workflow:

```yaml
jobs:
  ci:
    uses: folke/github/.github/workflows/ci.yml@main
    secrets: inherit
    with:
      plugin: flash.nvim
      repo: folke/flash.nvim
```

*(inference: that shared workflow runs the tests, checks formatting and generates the vimdoc; it is not
installed locally to confirm)*

parley's tests have no folke pattern. `tests/run.lua` runs every `tests/unit/*_test.lua` and
`tests/screen/*_test.lua` file (or those whose path contains one of its arguments), each file in its own
`nvim --clean --headless -l`, several at once. Screen
tests start a second Neovim and drive it over RPC (`tests/harness.lua`), so they see what a user sees. Tests guard
conventions too: `tests/unit/config_test.lua` fails if a known Neovim workaround appears outside
`lua/parley/view/workarounds.lua`.

## 13. Health checks

Convention: the bigger plugins have one (which-key, noice, snacks, lazy), and so does sidekick. It exposes
`M.check()` and reports through `vim.health.start/ok/warn/error/info`, falling back to the old `report_*` names:

```lua
-- which-key.nvim lua/which-key/health.lua
local start = vim.health.start or vim.health.report_start
local ok = vim.health.ok or vim.health.report_ok
local warn = vim.health.warn or vim.health.report_warn
```

What they report:
- whether `setup()` was called, and whether it was called too late (snacks: `"setup called *after* VimEnter"`)
- problems found while reading the user's config (which-key `Config.issues`, listed as `opts.<field>: <msg>`)
- optional dependencies and external tools, with versions (lazy `M.have(cmd)`, snacks `have_tool`)
- conflicts, such as overlapping keymaps (which-key)

noice runs its health checks at `setup` too, routed to notifications instead of the health buffer, and refuses to
start if they fail.

parley's `lua/parley/health.lua` follows which-key: it first says whether `setup()` was called and lists each of
`Config.issues` as a warning, `opts.<key>: <msg>`, then reports the Neovim and git versions, what parley sees of
the buffer `:checkhealth` was run from, its thread files, the watches of git folders and thread folders, and the
forge: whether `curl` is on `PATH` (as sidekick's `lua/sidekick/health.lua` checks executables), the buffer's host
and repo, the forge that serves it, where its token would come from, and the request last fetched.

## 14. README and vimdoc

Section order (flash, trouble, todo-comments, persistence; headings carry an emoji in every README):

1. `# <emoji> <name>` and a one-line description, then screenshots
2. `## Features`
3. `## Requirements` (Neovim version, external tools)
4. `## Installation`, with a lazy.nvim spec
5. `## Configuration`: "comes with the following defaults", then the defaults table
6. `## Usage`: commands, then API
7. `## Highlights` (or `Colors`): a table of group, default link, description
8. Optional: `Examples`, `Events`, `Alternatives`/`Related`

Install snippet, persistence.nvim:

```lua
{
  "folke/persistence.nvim",
  event = "BufReadPre", -- this will only start session saving when an actual file was opened
  opts = {
    -- add any custom options here
  }
}
```

The configuration block is extracted from `config.lua` by a docs script and pasted between
`<!-- config:start -->` and `<!-- config:end -->` (flash, ts-comments, trouble). flash's `lua/flash/docs.lua`:

```lua
local config = Docs.extract("lua/flash/config.lua", "\nlocal defaults = ({.-\n})")
Docs.save({
  config = config,
  setup = Docs.extract("lua/flash/docs.lua", "function M%.suggested%(%)\n%s*return (.-)\nend"),
})
```

So the README can never drift from the defaults.

`doc/<name>.nvim.txt` is generated from README.md by panvimdoc (its footer reads "Generated by panvimdoc"). It is
committed; `doc/tags` is git-ignored.

## 15. State: classes and stores

Convention: anything with several live instances, each with its own data, resources and lifetime, is a class. A
single store or service for the whole of Neovim is a module.

**A class** is a table that is its own `__index`, with a registry of the live objects in the module, functions on
the class to find or make one, methods (`:`) for everything done to one, and a `close` that frees what it holds
and removes it from the registry. sidekick `lua/sidekick/cli/terminal.lua` (one terminal per session):

```lua
local M = {}
M.__index = M
...
M.terminals = {} ---@type table<string, sidekick.cli.Terminal>
...
function M:close()
  if self.closed then
    return self
  end
  self.closed = true

  M.terminals[self.id] = nil
```

snacks `lua/snacks/scroll.lua` keeps a `State` per window in a private registry, and `State.get(win)` makes one,
or makes a new one when the old one is no longer valid for the window:

```lua
local State = {}
State.__index = State
...
local states = {} ---@type table<number, snacks.scroll.State>
...
  local ret = states[win]
  if not (ret and ret:valid()) then
    if ret then
      ret:stop()
    end
    ret = setmetatable({}, State)
```

trouble's views (`lua/trouble/view/init.lua`, `M._views`) and windows (`lua/trouble/view/window.lua`) and flash's
`State` (`lua/flash/state.lua`, `M._states`) have the same shape.

Which of the two shapes a new class takes depends on how other modules reach it:

- **Other modules look it up or make it directly:** the class is the module. The file's class table is its
  module (`M.__index = M` in sidekick, `CW.__index = CW` in parley) and the file returns it; other files bind it by
  the class's name. sidekick `lua/sidekick/cli/terminal.lua`, bound as
  `local Terminal = require("sidekick.cli.terminal")` in `lua/sidekick/cli/state.lua`; parley's `CodeWin`
  (`lua/parley/view/code_win.lua` returns `CW`).
- **Other modules reach it only through the module, by something else (a thread, a buffer, a window):** the class
  stays private. The file keeps the class table in a local and returns a module `M` whose functions take that
  other thing. snacks `lua/snacks/scroll.lua` (`local State`; `M.check(win)` finds the window's `State`); parley's
  `ThreadBuf`.

**A store** is a module with functions to read and change its state. folke keeps that state in one of two places:

- on `M`: sidekick `lua/sidekick/nes/init.lua` (`M._edits`, `M._requests`) and `lua/sidekick/cli/watch.lua`
  (`M.watches`, `M.changes`);
- in module locals: sidekick `lua/sidekick/status.lua` (`local status`, each language server's status by client
  id, and `local cli_sessions`) and snacks `lua/snacks/git.lua` (`local git_cache`, whether a folder holds `.git`).

parley keeps a store's state in module locals, as sidekick's `status.lua` does (`local folders`, `local pending` in
`threads.lua`; `local watched` in `watch.lua`), and puts on `M` only what another module reads directly
(`Watch.failures`, read by `:checkhealth`).

parley:

- `parley.CodeWin` (`lua/parley/view/code_win.lua`) is the threads shown in one code window: its namespace, the
  floats over the rows reserved for them, their last config, where each sits, and the extmarks that reserve the
  rows. The class table is `CW`; the registry is the module-local `wins`, keyed by window. `CW.get(win)` finds
  one, `CW.ensure(win)` makes one or resets it when the window shows another buffer (snacks' `State.get`),
  `CW.all()` lists them, `CW.of_float(float)` finds the one a float belongs to, `CW.sweep()` closes those whose
  window is gone, and `:close()` closes its floats, clears its extmarks, gives back its namespace and leaves the
  registry. A second `:close()` does nothing, as sidekick's `Terminal:close` returns once `self.closed` is set.
- `parley.ThreadBuf` (`lua/parley/view/thread_buf.lua`) is one thread's buffer: the extmark where the reply
  starts, who wrote each line, and the reply when it last matched the thread's. The class table is `TB`, private
  to the module; the registry is keyed by `dir .. "/" .. id` and by buffer. The module's interface (`ensure`,
  `thread_of`, `sync`, `wipe`, ...) works on threads and buffers, and its autocommand handlers call the object's
  methods.
- `threads`, `pane`, `store`, `watch`, `carry`, `format`, `merge` and `agent` are modules, each one store or
  service for the whole of Neovim. `agent` keeps its state in module locals (the Claude terminal last sent to, and
  the start that waits for Claude to be ready), as sidekick's `status.lua` does. `cli` is a module of the tool's
  commands, run by `claude/skills/parley/parley.lua` outside the editor; `claude/` holds no Lua module.
- `forge` (`lua/parley/forge/`) is modules too, one service for all of Neovim. The registry of forges is on `M`
  (`Forge.forges` in `forge/init.lua`), as trouble keeps `M.sources`; the rest of the state is in module locals, as
  sidekick's `status.lua` keeps it: `forge/flow.lua` holds each thread folder's claim (the fetch running, the fetch
  waiting, the writes queued and the count of writes started) and who the user is on each host, and `forge/fetch.lua`
  the thread folders looked at for a first-open fetch this session, whatever the answer, with when a failed one ended,
  so it is tried again after five minutes. `forge/write.lua`, `forge/post.lua`, `forge/pending.lua` and
  `forge/resolve.lua` keep no state of their own, and `forge/submit.lua` only the summary last written for each thread
  folder's request whose submit was not sent, or failed with the summary not left pending on the forge, so the next
  summary window opens holding it (module-local `kept`, gone with Neovim): each write's job (`parley.PostJob`,
  `parley.DeleteJob`, `parley.SubmitJob`, `parley.ResolveJob`, each a `parley.WriteJob`) lives in its flow's `run` and
  `done`, and what must outlast Neovim, the posting mark and the edit of a pending comment (`editing`), is in the thread
  file.
- `parley.ForgeFlow` (`lua/parley/forge/flow.lua`) is one flow on a forge, a fetch or a write: its coroutine, its
  connection, the folder's count of writes started when its run began, the timer of the write call it waits for
  (the write limit), and the last question it asked with `flow:select` or `flow:edit` (`parley.FlowQuestion`), whose
  answer outlives a dropped run, so the re-run takes it. Its lifetime is kept by thread folder, in the folder's claim,
  and other modules make it only through the module, by that folder (`Flow.start(dir, opts)`; the body is handed the
  flow), so it takes the second shape, as snacks' `scroll.lua` `State`: the class table `Flow` is private and the file
  returns `M`. Its ending, once only, does what `close` does: it leaves the claim and ignores every late callback.

Who may change what:

- **Reads are free; writes go through the methods.** Any module may read a `CodeWin`'s fields; only `code_win.lua`
  writes them. Other modules change an object through its methods (`code_win:configure(id, float, cfg)`,
  `code_win:set_textoff(n)`).
- **A store tells the view; it never asks it.** A store or service may tell the view that something changed (as
  sidekick's `nes/init.lua` calls `require("sidekick.nes.ui").update()`); it never asks the view for state to decide
  its own data. `threads` marks every answer unread, and the view, which knows where the cursor is, clears the mark
  with `Threads.read` when the answer's thread has the cursor. A service may also tell the view to hand each thread
  what is typed in its buffer (`ThreadBuf.push_all()`) before it reads or writes threads; nothing comes back to the
  caller.
- **Plain records are writable by their users.** A thread is a plain record that `threads` owns, not a class
  instance, and its users set its fields: `actions` and `threads` write `thread.rt.collapsed`. folke does the same
  with records (flash's `lua/flash/labeler.lua` sets `m.label = label` on a match, which-key's
  `lua/which-key/view.lua` sets `state.filter.expand = true`). A live thread's saved fields, those written to its
  file, are set by `threads.lua`'s setters (`Threads.set_reply`, `Threads.set_posting`, ...), which write the file;
  the view and every other module set only `rt`. A draft's forge stamp is no exception: `forge/post.lua` hands it to
  `Threads.set_posting`, which writes it with the posting mark and puts both back when that write fails. A fetch and
  the tool change a thread read from its file inside `Store.update`'s `change`, never a live one.

Per-window namespaces have no folke pattern: folke's plugins use one namespace per plugin or feature, shown in
every window. A `CodeWin` needs extmarks shown in its own window only, so one buffer in two windows of different
widths can reserve different rows. `Workarounds.take_namespace(win)` takes one from a free list (or makes
`parley_win_<n>`) and binds it to the window with `nvim__ns_set`; `Workarounds.give_namespace(ns)` puts it back
from `CodeWin:close()`, as Neovim cannot free a namespace. It lives in `workarounds.lua` because scoping extmarks
to a window works around a Neovim gap.

Checklist:
- [ ] Several live things of one kind, each with its own resources and lifetime: a class with a registry, find or
  make functions, methods, and a `close` that frees everything and leaves the registry.
- [ ] One store for all of Neovim: a module, its state in module locals, on `M` only what others read.
- [ ] Fields of a class instance are written only in its own file; other modules call its methods.
- [ ] Each piece of state has one owner.

## Parley's rulings

Where parley departs from folke on purpose. Each is also stated where it applies; these win over what folke does.

- **4-space indent, 120 columns** (section 11), where folke uses 2 spaces.
- **`setup` re-creates each module's group with `clear = true` on every call**, with no run-once guard (section 8).
  folke's `enable()` functions and sidekick's `nes` `setup()` return early when already done.
- **Listener lists, not `User` events,** between parley's own modules (section 8), until a user needs an event.
- **One workarounds module.** Every workaround for a Neovim gap is in `lua/parley/view/workarounds.lua` and nowhere
  else, guarded by `tests/unit/config_test.lua`. folke names the module `hacks.lua` and has no test that keeps
  hacks out of other modules.
- **Nothing but namespaces is created at require time.** sidekick creates its augroup when `config.lua` is
  required; parley creates groups only in `setup`.
- **The `parley: ` prefix** on messages, besides the title (section 9).
- **The version check notifies and returns**, without `error()` (section 2).
- **Hand-made timers per key** for saving each thread and watching each checkout and thread folder, where folke's
  `Util.debounce` keeps one timer per function ("Where to look").
- **parley's own test runner** (section 12).
- **`curl` and a token of parley's own for a forge**, tied to a host, where snacks.gh runs the forge's own program
  and leaves the sign-in to it ("Forges"). parley needs no program but `git` and `curl`.
- **A provider interface for forges** (`parley.Forge`), with nothing outside a provider's folder naming its forge,
  where snacks.gh is GitHub only ("Forges").
- **Forge flows are coroutines run by `parley.ForgeFlow`** (`lua/parley/forge/flow.lua`), where folke has no single
  way: snacks waits in a coroutine only inside a picker's finder, and sidekick has no coroutine ("A sequence of
  asynchronous calls").
- **A blocking yes or no (`Util.ask`) before post all as comments and before deleting a pending comment on the
  forge**, No by default, where snacks' `M._run` opens `Snacks.picker.util.confirm` ("Writing to a forge"): post all's
  question holds its list, and the delete's names the forge and the comment's first line (snacks deletes no review
  comment, so it has no question of its own for one). Post all to the pending review does not ask, as nothing it posts
  reaches anyone.
- **Posting is pending by default, chosen by `forge.post`** (`"pending"` or `"comment"`, and once by the command),
  where snacks' `gh_diff_comment` posts pending only once a review was started with `gh_start_review`: a forge's
  pending review may have no start, its pending comments being the review ("Writing to a forge").
- **Submit lists the pending comments in a snacks picker when snacks is there, the question otherwise**: chosen by
  `forge.review_list` (`"auto"`, the default, `"picker"` or `"question"`), the picker holds the notices first, then one
  item per pending comment, its whole text in the preview, with a key per event, where snacks' `gh_submit_review` asks
  the event alone in `Snacks.picker.select`; without snacks, a `confirm()` question holds the whole list with the
  forge's events as buttons (`Util.choose`), as post all asks with `Util.ask`. Either way the whole list is submitted,
  never a subset, as a forge may publish every pending comment whatever ids it is given ("Writing to a forge").
- **A transport notifies nothing; the flow decides what the user hears.** `Http.request` and `Token.get` give a
  failure back to their caller, where snacks' `lua/snacks/gh/api.lua` and sidekick's `Util.exec` notify ("Forges").
- **`Forge.register` replaces a forge registered before under the name**, where trouble's `M.register`
  (`lua/trouble/sources/init.lua`) errors on a second registration ("A backend registered by name").

## Review checklist

- [ ] Each structural choice names the folke pattern it follows ("Where to look"), or says folke has none.
- [ ] Module does one thing; name says what.
- [ ] Requires sorted at the top, bound to PascalCase locals; heavy or cyclic ones inside functions.
- [ ] Options read as `Config.x` when used, never captured at require time.
- [ ] A new option has a default with a comment, and a rule in `check()`.
- [ ] Nothing changes Neovim state at require time (no autocommands, maps, commands; namespaces only).
- [ ] Autocommands in the module's own group, `parley.<module path>`, created with `clear = true` in `setup`.
- [ ] Lazy self-setup guarded by `did_setup`; one-time subscriptions by `did_subscribe`.
- [ ] Several live things with a lifetime: a class with a registry and `close`; one store: a module.
- [ ] A class instance's fields written only in its own file; others call its methods.
- [ ] Keys from `config.keys`, `false` skips, buffer-local, `desc` set, existing user maps respected.
- [ ] Highlights `Parley<PascalCase>`, `default = true`, re-derived on `ColorScheme` when computed.
- [ ] User-facing problems are notifications through `lua/parley/util.lua`; `error()` only for bugs.
- [ ] Data shapes declared once as `---@class parley.<Thing>`.
- [ ] `stylua --check` clean.
- [ ] Neovim API gaps handled only in `lua/parley/view/workarounds.lua`.
- [ ] Any departure from folke is one of "Parley's rulings", or Jon has ruled on it and it is added there.
