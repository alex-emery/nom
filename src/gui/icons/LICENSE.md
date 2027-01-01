# nom's icons

`nom-insert-text-symbolic.svg` and eleven of the `nom-prompt-*-symbolic.svg` icons are copies of symbolic icons
from adwaita-icon-theme 51.0 (GNOME Project), which is licensed CC-BY-SA-3.0 OR
LGPL-3.0-only.

Their originals, under `/usr/share/icons/Adwaita/symbolic/`:

- `nom-insert-text-symbolic.svg`: `actions/insert-text-symbolic.svg`
- `nom-prompt-document-symbolic.svg`: `mimetypes/text-x-generic-symbolic.svg`
- `nom-prompt-folder-symbolic.svg`: `places/folder-symbolic.svg`
- `nom-prompt-terminal-symbolic.svg`: `legacy/utilities-terminal-symbolic.svg`
- `nom-prompt-server-symbolic.svg`: `places/network-server-symbolic.svg`
- `nom-prompt-package-symbolic.svg`: `mimetypes/package-x-generic-symbolic.svg`
- `nom-prompt-link-symbolic.svg`: `actions/insert-link-symbolic.svg`
- `nom-prompt-person-symbolic.svg`: `status/avatar-default-symbolic.svg`
- `nom-prompt-clock-symbolic.svg`: `legacy/preferences-system-time-symbolic.svg`
- `nom-prompt-star-symbolic.svg`: `status/starred-symbolic.svg`
- `nom-prompt-gear-symbolic.svg`: `legacy/emblem-system-symbolic.svg`
- `nom-prompt-plus-symbolic.svg`: `actions/list-add-symbolic.svg`

The one change, to one of them: the `<svg>` element's height is `16px`, where
`insert-link` says `15.9805px`. GTK draws an icon whose height
is not its width under a fractional scale, so with the height corrected to 16 it
draws on the pixel grid. Nothing else differs: reversing that attribute gives
back the original file, byte for byte.

`nom-prompt-branch-symbolic.svg`, `nom-prompt-code-symbolic.svg`,
`nom-prompt-database-symbolic.svg` and `nom-prompt-tag-symbolic.svg` were
drawn for nom, in Adwaita's symbolic style, for the four prompt icons Adwaita
has no picture for, and so were `nom-split-right-symbolic.svg`,
`nom-split-down-symbolic.svg`, `nom-float-symbolic.svg` and
`nom-zoom-symbolic.svg`, for the pane header's buttons, and
`nom-host-add-symbolic.svg` and `nom-host-laptop-symbolic.svg`, for the
sidebar's Add Remote Host button and the desk's own host, and
`nom-command-symbolic.svg`, `nom-filter-symbolic.svg` and
`nom-new-session-symbolic.svg`, for the sidebar's command mark, host menu and
New Session button, and `nom-host-failed-symbolic.svg` and
`nom-host-cant-connect-symbolic.svg`, drawn for nom on 2026-12-18 on a 16 px
grid: a ring with a bar and a dot, a host row's mark once a dial has failed, and
an outlined triangle with a bar and a dot, the picture on a down host's page.
`nom-key-symbolic.svg`, a question from ssh's picture on the notice and the host's
page, was drawn for nom on 2026-12-23 on the same grid: an outlined key.
`nom-unread-symbolic.svg`, `nom-read-symbolic.svg` and
`nom-move-to-symbolic.svg`, for a tab's menu, were drawn for nom on 2026-12-26 on
the same grid: a dot, the same dot hollow, and an arrow that turns right.
`nom-uploads-symbolic.svg`, an up and a down arrow, a pane header's Uploads
button, and `nom-move-symbolic.svg`, four arrows, the handle on a pane's title,
were drawn for nom on 2026-12-30 on the same grid.
`nom-prompt-globe-symbolic.svg`, the globe prompt picture
and a remote host's icon, was drawn for nom on 2026-12-16 to the program icons'
grid: a ring with a meridian and the equator.

The `nom-program-*-symbolic.svg` icons, one for each row of
`desk/title.zig`'s `icons`, were drawn for nom on 2026-12-15: one flat colour
on a 16 px grid, which GTK recolours. None is copied or traced from an icon
theme or from Rex.app's artwork. `shell`, `editor`, `remote`, `build`,
`files`, `pager` and `agent` are nom's own pictures, for the programs with
no icon of their own. `claude`, `pi`, `codex`, `vim`, `neovim`, `python`,
`node`, `npm`, `go`, `rust`, `ruby`, `zig` and `terraform` are
one-colour renditions of each program's logo, their paths written by hand with
the logo used only as a visual reference. The marks remain their owners':

- `nom-program-claude-symbolic.svg`: Claude's burst mark, Anthropic's.
  Reference: https://commons.wikimedia.org/wiki/Special:FilePath/Claude_AI_symbol.svg
- `nom-program-pi-symbolic.svg`: the pi coding agent's block logo, its
  owner's. Reference: https://pi.dev/logo-auto.svg, the logo in
  https://github.com/badlogic/pi-mono's README.
- `nom-program-codex-symbolic.svg`: the Codex cloud mark, OpenAI's.
  Reference: https://unpkg.com/@lobehub/icons-static-svg@1.107.0/icons/codex-color.svg,
  from LobeHub Icons, a third-party collection of brand marks, not OpenAI's own
  artwork.
- `nom-program-vim-symbolic.svg`: Vim's diamond-and-V logo, the Vim
  project's, drawn by hand for nom as one 16 px path, with no artwork copied.
  Reference: https://commons.wikimedia.org/wiki/Special:FilePath/Vimlogo.svg.
  The same diamond-and-V shape is in https://commons.wikimedia.org/wiki/File:Icon-Vim.svg,
  which its author released into the public domain.
- `nom-program-neovim-symbolic.svg`: Neovim's N mark, the Neovim project's.
  Reference: https://neovim.io/logos/neovim-mark.svg
- `nom-program-python-symbolic.svg`: Python's two-snake mark, the Python
  Software Foundation's. Reference:
  https://s3.dualstack.us-east-2.amazonaws.com/pythondotorg-assets/media/files/python-logo-only.svg,
  linked from https://www.python.org/community/logos/
- `nom-program-node-symbolic.svg`: Node.js's hexagon, the OpenJS
  Foundation's. Reference: https://nodejs.org/static/logos/nodejsHex.svg
- `nom-program-npm-symbolic.svg`: npm's n mark, npm, Inc.'s. Reference:
  https://raw.githubusercontent.com/npm/logos/master/npm%20square/n.svg
- `nom-program-go-symbolic.svg`: the Go logo, Google's. Reference:
  https://go.dev/images/go-logo-blue.svg, from https://go.dev/brand
- `nom-program-rust-symbolic.svg`: Rust's gear-and-R logo, the Rust
  Foundation's. Reference: https://www.rust-lang.org/static/images/rust-logo-blk.svg
- `nom-program-ruby-symbolic.svg`: Ruby's gem logo, Yukihiro Matsumoto's,
  licensed CC BY-SA 2.5. Reference:
  https://www.ruby-lang.org/images/header-ruby-logo.svg
- `nom-program-zig-symbolic.svg`: Zig's Z mark, the Zig Software
  Foundation's. Reference:
  https://raw.githubusercontent.com/ziglang/logo/master/zig-mark.svg
- `nom-program-terraform-symbolic.svg`: Terraform's mark, HashiCorp's.
  Reference: https://raw.githubusercontent.com/hashicorp/design-system/main/packages/flight-icons/svg/terraform-color-24.svg,
  from HashiCorp's own design-system repository

They are named `nom-*` so they never shadow a theme's own icon of the old name.
`nom_icons.zig` embeds them and adds them to each display's icon theme.
