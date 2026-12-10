# parley.nvim

parley.nvim is built on folke's Neovim plugins: its structure follows theirs, not only its style.

- Before planning or changing code, read the parts of `docs/conventions.md` that cover the concern at hand. Never
  read it whole (about 1,400 lines): search it, or read only the lines you need, starting from its "Where to look"
  entry for the concern and the section that entry names.
- For the concern at hand, open the folke plugin files its "Where to look" section names, and follow their
  pattern. The installed folke plugins are in the lazy.nvim data folder (`stdpath("data") .. "/lazy/"`);
  sidekick.nvim is at `https://github.com/folke/sidekick.nvim`.
- In every plan, design and review, name the folke pattern (plugin and file) each structural choice follows, or
  say that folke has none.
- Where the conventions and folke differ, the conventions win: they record Jon's rulings ("Parley's rulings").
