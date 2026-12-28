# Bundled terminal themes

These colour-only Ghostty files use the same parser as user themes in the
configuration directory. The GUI embeds them; no network access is required.
Each theme below names its upstream file at the commit it was taken from, and
keeps that upstream's licence beside it, copied whole from the same commit.
A theme is light or dark by its background (Theme.isLight).

- **Catppuccin Frappe** comes from the official
  [Catppuccin Ghostty theme](https://github.com/catppuccin/ghostty/blob/92b40c1137b647bdc21f999c098d19d3f59a0227/themes/catppuccin-frappe.conf)
  at commit 92b40c1137b647bdc21f999c098d19d3f59a0227. Its MIT license (Copyright 2021 Catppuccin) is retained in
  `CATPPUCCIN-LICENSE`. Only `split-divider-color` is omitted: it is not a
  terminal-colour setting, and nom's resize gutter shows the layout background.
- **Catppuccin Latte** comes from the official
  [Catppuccin Ghostty theme](https://github.com/catppuccin/ghostty/blob/92b40c1137b647bdc21f999c098d19d3f59a0227/themes/catppuccin-latte.conf)
  at commit 92b40c1137b647bdc21f999c098d19d3f59a0227, under the same MIT license in `CATPPUCCIN-LICENSE`, with
  `split-divider-color` omitted for the same reason. It is the default of the
  Light theme slot.
- **Catppuccin Macchiato** comes from the official
  [Catppuccin Ghostty theme](https://github.com/catppuccin/ghostty/blob/92b40c1137b647bdc21f999c098d19d3f59a0227/themes/catppuccin-macchiato.conf)
  at commit 92b40c1137b647bdc21f999c098d19d3f59a0227, under the same MIT license in `CATPPUCCIN-LICENSE`, with
  `split-divider-color` omitted.
- **Catppuccin Mocha** comes from the official
  [Catppuccin Ghostty theme](https://github.com/catppuccin/ghostty/blob/92b40c1137b647bdc21f999c098d19d3f59a0227/themes/catppuccin-mocha.conf)
  at commit 92b40c1137b647bdc21f999c098d19d3f59a0227, under the same MIT license in `CATPPUCCIN-LICENSE`, with
  `split-divider-color` omitted. It is the default of the Dark theme slot.
- **Nord** is converted by hand from Nord's Alacritty port,
  [src/nord.yaml](https://github.com/nordtheme/alacritty/blob/9949642f3903e8fcb62bfc03f09410e3d78440c2/src/nord.yaml)
  at commit 9949642f3903e8fcb62bfc03f09410e3d78440c2 (Nord has no Ghostty port): `colors.normal` and
  `colors.bright` are palette 0-7 and 8-15, and the selection's
  `CellForeground` text is `cell-foreground`. Its MIT license (Copyright
  2016-present Sven Greb) is retained in `NORD-LICENSE`.
- **Rose Pine** comes from the official
  [Rosé Pine Ghostty theme](https://github.com/rose-pine/ghostty/blob/d8b4ec06e0cde80fb2bfbf59021ff0a332c77388/dist/rose-pine)
  at commit d8b4ec06e0cde80fb2bfbf59021ff0a332c77388, unchanged. Its MIT license (Copyright Rosé Pine) is
  retained in `ROSE-PINE-LICENSE`.
- **Rose Pine Dawn** comes from the same
  [Rosé Pine Ghostty theme](https://github.com/rose-pine/ghostty/blob/d8b4ec06e0cde80fb2bfbf59021ff0a332c77388/dist/rose-pine-dawn)
  at commit d8b4ec06e0cde80fb2bfbf59021ff0a332c77388, unchanged, under the same MIT license in `ROSE-PINE-LICENSE`.
- **Solarized Dark** is written from Solarized's own colour table,
  [README.md lines 352-367](https://github.com/altercation/solarized/blob/62f656a02f93c5190a8753159e34b385588d5ff3/README.md)
  at commit 62f656a02f93c5190a8753159e34b385588d5ff3: each colour at its terminal number there. Each role is
  the colour the upstream `iterm2-colors-solarized/Solarized Dark.itermcolors`
  gives it, by the Ansi entry it equals; the file's comments name each. The
  presets themselves are not taken: they carry no colour space, and their
  components read as sRGB are not the table's colours. Its MIT license
  (Copyright 2011 Ethan Schoonover) is retained in `SOLARIZED-LICENSE`.
- **Solarized Light** is written the same way from the same table, at
  commit 62f656a02f93c5190a8753159e34b385588d5ff3, its roles from `Solarized Light.itermcolors`, under the same MIT
  license in `SOLARIZED-LICENSE`.
- **Tokyo Night** comes from tokyonight.nvim's
  [Ghostty extra](https://github.com/folke/tokyonight.nvim/blob/cdc07ac78467a233fd62c493de29a17e0cf2b2b6/extras/ghostty/tokyonight_night)
  at commit cdc07ac78467a233fd62c493de29a17e0cf2b2b6, unchanged. Its Apache License 2.0 is retained whole in
  `TOKYONIGHT-LICENSE`; the upstream repository has no NOTICE file, and its
  license names no copyright holder beyond the repository, folke/tokyonight.nvim.
- **Tokyo Night Day** comes from the same
  [Ghostty extra](https://github.com/folke/tokyonight.nvim/blob/cdc07ac78467a233fd62c493de29a17e0cf2b2b6/extras/ghostty/tokyonight_day)
  at commit cdc07ac78467a233fd62c493de29a17e0cf2b2b6, unchanged, under the same license in `TOKYONIGHT-LICENSE`.
