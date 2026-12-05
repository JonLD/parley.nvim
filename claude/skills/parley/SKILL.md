---
name: parley
description: Parley review threads in Neovim (parley.nvim). Use when asked to answer parley threads, or to review code into parley threads.
---

# parley

parley.nvim keeps review threads on lines of code, one file per thread. The user writes in them in Neovim, as
`You`; you read and write them with parley's tool, `parley.lua` in this skill's base directory, run by Neovim:

```sh
nvim -l "<base directory>/parley.lua" list
```

Keep the quotes around the path: on Windows the base directory has backslashes, which Git Bash drops from an
unquoted word.

Run it from inside the checkout the thread's code is in: it finds the thread folder from the working directory. A
linked worktree on another branch has a thread folder of its own, so for a thread there, run the tool from that
worktree; `--dir` names the base folder of all thread folders, not a checkout.

Every command that takes text reads it from standard input; pass it with a quoted heredoc, so the shell leaves `$`
and backticks alone:

```sh
nvim -l "<base directory>/parley.lua" reply 20261203T101500Z-3f9c <<'EOF'
Your answer, in Markdown.
EOF
```

A failure is one `parley: ` line on stderr and exit code 1. If the tool finds no threads where the user says there
are some, and you are in the checkout their code is in, theirs live under another base folder: ask for it and pass
`--dir <folder>`. If the failure says to update parley.nvim or the parley Claude plugin, the two are out of step:
stop, and pass that line on to the user.

## Commands

- `list` prints the unresolved threads, `list --waiting` the AI threads whose last comment is the user's,
  `list --all` every thread. Each thread is two lines,
  `<id> <kind> <path>:<lines>  <flags>  <title or first words>` and then `  file: <thread file>`. `kind` is `ai`
  (a thread between the user and you) or `review` (a review thread fetched from a forge).
- `show <id> [<id> ...]` prints each thread: where it is now, its code lines, its comments, and any unsent draft,
  with a line of dashes between threads. Give it every id you were sent in one call.
- `reply <id> [--ready-to-resolve]` adds your comment to an AI thread. `--ready-to-resolve` marks the thread ready
  to resolve with that comment.
- `draft <id>` replaces the whole unsent text of a review thread.
- `new <path> <first> [<last>] [--title <t>] [--severity <s>]` starts an AI thread on those lines of a file, with
  your comment as its first, and prints its id.

The flags in `list` and `show` are `waiting`, `draft` (it has unsent text), `ready to resolve`, `resolved`,
`lines removed`, `position unsure`, `outdated` (a `review` thread's lines were rewritten since it was written),
`commit not in this repo` (the commit its lines refer to is not in the local repo, so its code lines are not
available), `not on <forge> any more`, with the forge's name for `<forge>` (a fetched `review` thread deleted on
the forge; it is kept only because it holds the user's unsent draft) and `file missing`. The thread files are
Markdown at the paths the tool prints; read them directly when that is quicker. Write to them only through the tool.

## Answering threads

You are given thread ids, or asked to answer what is waiting (`list --waiting`). For each thread:

1. Read it with `show`, then read the code it is about, enough of the file to answer from the code as it is.
2. If the thread asks for a change, make it in the code.
3. Answer with `reply`: the answer, and what you changed, file by file.
4. When you are unsure what the user means, or a change needs their call, ask in the thread with `reply` and
   leave the code as it is.
5. When your reply settles the thread, so that in your judgement nothing is left to discuss, send it with
   `reply <id> --ready-to-resolve`. Give your final reasoning in that reply: the user reads it to decide whether
   to resolve. Leave the flag off whenever you ask something or expect an answer.

"My draft" in an AI thread means the review thread on the same lines, whose unsent text is the user's draft
comment. Find it with `list` (kind `review`, same path and lines), change it with `draft` when asked, and say in your
`reply` what you changed.

You are done when each id you were given has your reply. Marking a thread ready to resolve does not resolve it.
Resolving, deleting and posting to the forge are the user's; the tool has no way to do them.

## Reviewing code into threads

Each finding becomes its own thread on the lines it is about:

```sh
nvim -l "<base directory>/parley.lua" new src/store.lua 120 134 --title "Reads the file twice" --severity minor <<'EOF'
What is wrong, why it matters, and what you suggest.
EOF
```

Give every finding a short `--title` and a `--severity` (one word, such as `major`, `minor` or `nit`). A path is
relative to the working directory, and the lines are the file's lines as it is now. Report the ids `new` printed
when you are done.
