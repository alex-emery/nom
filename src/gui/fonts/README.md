# Bundled terminal fonts

nom-gui embeds three fonts, unchanged, so what they draw needs none installed.
None is in this repository: `build.zig.zon` pins the packages they come from.

- Symbols Nerd Font 3.4.0 from
  [Nerd Fonts](https://github.com/ryanoasis/nerd-fonts), in the package Ghostty
  pins: prompt icons and Powerline separators.
- Noto Color Emoji 2.051 from
  [Noto Emoji](https://github.com/googlefonts/noto-emoji), in Ghostty's own
  package: emoji, through Emoji 17.0.
- Noto Emoji 3.005, beside it: characters wanted as text that no installed font
  has.

A release is nom-gui alone, so both notices are attached to every release
beside it:

- `SYMBOLS-NERD-FONT-NOTICES.txt`: each icon set in Symbols Nerd Font, with its
  copyright line and licence, and those licences' texts.
- `NOTO-EMOJI-LICENSE.txt`: both Noto fonts' copyright lines and the SIL Open
  Font License 1.1.

Every set's licence allows bundling. The sets are those Nerd Fonts 3.4.0's
patcher gathers. Their licences are from its
[license-audit.md](https://github.com/ryanoasis/nerd-fonts/blob/v3.4.0/license-audit.md),
checked against each set's own licence file; for the 18 icons from the older
Devicons, against the licence its
[package.json](https://github.com/vorillaz/devicons/blob/ba75593fdf/package.json)
names. Codicons, Material Design Icons, Weather Icons and the older Devicons give
no copyright line, so the notices name their authors. Material Design Icons says
some icons keep licences of their own and doesn't say which. A new version of the
font needs this check again.
