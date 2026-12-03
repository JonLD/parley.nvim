# parley.nvim

parley.nvim is built on folke's Neovim plugins: its structure follows theirs, not only its style.

- Before planning or changing code, read `docs/conventions.md`.
- For the concern at hand, open the folke plugin files its "Where to look" section names, and follow their
  pattern. The installed folke plugins are in the lazy.nvim data folder (`stdpath("data") .. "/lazy/"`);
  sidekick.nvim is at `https://github.com/folke/sidekick.nvim`.
- In every plan, design and review, name the folke pattern (plugin and file) each structural choice follows, or
  say that folke has none.
- Where the conventions and folke differ, the conventions win: they record Jon's rulings ("Parley's rulings").
