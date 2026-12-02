# parley.nvim plugin conventions, drawn from folke's plugins

This is the house style for parley.nvim. It is drawn from reading the source of folke's Neovim plugins:
persistence.nvim, ts-comments.nvim, flash.nvim and todo-comments.nvim (weighted most, as they are closest to
parley's size), lazydev.nvim, trouble.nvim and which-key.nvim (middle-sized), and snacks.nvim, lazy.nvim and
noice.nvim (used only to check that a pattern holds across the set). tokyonight.nvim was checked for the shared
tool configuration only.

Use it as a checklist when writing or reviewing a module. Each section gives the convention, why it exists, and a
short real example with its file path. Where folke's plugins disagree, the section says which do which. Statements
marked *(inference)* are my reading of intent; everything else was seen in source.

## Principles

1. **`setup(opts)` is the only entry point that changes Neovim.** Requiring a module defines functions and
   tables; calling `setup()` creates autocommands, commands and highlights. Lazy loading is the plugin manager's
   job, not the plugin's.
2. **Defaults are one documented Lua table.** Every option is in it, with a comment beside it. The README's
   configuration block is that table, copied verbatim.
3. **Small modules, thin `init.lua`.** `init.lua` holds `setup` and the public API (or forwards to it).
   `config.lua` owns options. Everything else is a feature module that requires `config` and reads options when
   it runs.
4. **The user owns global keys.** A plugin maps keys only inside its own surfaces (its windows and buffers),
   from a `keys` table where `false` turns one off. Global keys are suggested in the README as a lazy.nvim `keys`
   spec.
5. **Respect the colourscheme.** Highlight groups are `<Name><Thing>`, defined with `default = true`, usually as
   links, and re-derived on `ColorScheme` when computed.
6. **One formatter configuration, everywhere.** The same `stylua.toml`, `selene.toml`, `vim.yml` and
   `.editorconfig` are identical across all eleven plugins checked.
7. **Hacks are quarantined.** Code that works around Neovim internals lives in a module named for it
   (`flash/hacks.lua`, `noice/util/hacks.lua`), not scattered through features.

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

No folke plugin has a `.luarc.json`. flash, ts-comments and todo-comments carry a `.neoconf.json` (an older
mechanism); the newer approach is that lazydev.nvim supplies the workspace libraries *(inference from the absence
of `.luarc` files and from lazydev being folke's own tool for this)*.

`.gitignore` (flash.nvim, identical elsewhere) ignores `/.tests`, `/doc/tags`, `*.log`, `/.repro`, `/debug`.

## 2. `config.lua` and `setup(opts)`

Convention:

- `local defaults = { ... }` is private to `config.lua`, annotated with `---@class <name>.Config`, and every
  option carries a comment on the same line or the line above.
- `setup(opts)` deep-merges: `vim.tbl_deep_extend("force", {}, defaults, opts or {})`. The leading `{}` makes the
  result a fresh table so `defaults` is never mutated.
- The merged table is stored and read in one of two ways (the plugins disagree):
  - `M.options` field, read as `Config.options.dir`: persistence, todo-comments, ts-comments, which-key.
  - Private `local options` plus a metatable `__index`, read as `Config.dir`: flash, lazydev, trouble. The
    metatable also calls `setup()` on first access, so the plugin works when the user never called it.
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

Neovim version check: trouble, lazydev and snacks check `vim.fn.has("nvim-0.x")` at the top of `setup` and
report with `vim.notify_once(..., ERROR, { title = ... })` followed by `error(msg)`.

Deferring work to after startup: todo-comments, which-key and noice check `vim.v.vim_did_enter` and run the heavy
part on `VimEnter` (or `vim.schedule`) if startup is not finished. lazydev schedules its buffer setup with
`vim.schedule`.

Checklist:
- [ ] Defaults private, one table, `---@class <name>.Config`, every option commented.
- [ ] `vim.tbl_deep_extend("force", {}, defaults, opts or {})`.
- [ ] One way to read options, used everywhere.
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
`setup`.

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
parameter for per-window groups. Splitting by concern (one group per module) is what makes clearing safe.

Plugin events for users: persistence fires `User` autocommands named `Persistence<Event>`:

```lua
function M.fire(event)
  vim.api.nvim_exec_autocmds("User", { pattern = "Persistence" .. event })
end
```

and lists them in the README ("Events": `PersistenceLoadPre`, `PersistenceSavePost`, ...).

Checklist:
- [ ] `clear = true` where the group is made; one group per concern if several modules add autocommands.
- [ ] Disable/stop deletes the group with `pcall`.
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
- lower-case namespace (newest): `lazydev.Config`, `trouble.Config`, `snacks.win.Config`, `wk.Opts`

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
  `local Util`, `local Repeat`, `local Workspace`. todo-comments' `init.lua` is the exception
  (`local config = require("todo-comments.config")`).
- Private helpers are `local function name()`; constants are rare and lower-case tables, upper-case only for true
  constants (flash `Util.ESC`).
- Short aliases at the top for repeated namespaces: `local uv = vim.uv or vim.loop`, `local e = vim.fn.fnameescape`
  (persistence). Most code writes `vim.api.` in full.
- `-- stylua: ignore` above hand-aligned tables (trouble highlight table, flash suggested keys).

Checklist:
- [ ] `stylua --check` passes with the repo's `stylua.toml`.
- [ ] Requires sorted, module locals PascalCase.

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

## 13. Health checks

Convention: only the bigger plugins have one (which-key, noice, snacks, lazy). It exposes `M.check()` and reports
through `vim.health.start/ok/warn/error/info`, falling back to the old `report_*` names:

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

## Review checklist

- [ ] Module does one thing; name says what.
- [ ] Requires sorted at the top; heavy or cyclic ones inside functions.
- [ ] Options read from `config`, never captured at require time.
- [ ] Nothing changes Neovim state at require time (no autocommands, maps, commands).
- [ ] Autocommands in a group created with `clear = true`.
- [ ] Keys from `config.keys`, `false` skips, buffer-local, `desc` set, existing user maps respected.
- [ ] Highlights `Parley<PascalCase>`, `default = true`, re-derived on `ColorScheme` when computed.
- [ ] User-facing problems are notifications with a title; `error()` only for bugs.
- [ ] Data shapes declared once as `---@class parley.<Thing>`.
- [ ] `stylua --check` clean.
- [ ] Neovim API gaps handled only in the workarounds module.
