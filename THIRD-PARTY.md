# Third-party notices

`nom-gui`, built from this source and published in this repository's releases,
contains the third-party works below, and the source tree carries copies of some
of them and a few more. Each is used under the licence named here, and its
notice follows or is in the file linked there. nom's own licence, in
[LICENSE](LICENSE), does not cover them, and nothing in it limits the rights
their licences give you.

## Code compiled into nom-gui

### Ghostty's terminal library

nom keeps each terminal's state with `ghostty-vt`, the terminal library of
[Ghostty](https://github.com/ghostty-org/ghostty), at commit
`44d45fd828674ec65077366c9aa725a7e4741c71`, with one line of its
`terminal/search/sliding_window.zig` corrected as `build.zig` builds it. It
sizes and places icons and emoji with more of Ghostty's source, compiled in
unchanged from the same commit: `font/Glyph.zig`, `font/Metrics.zig`,
`font/nerd_font_attributes.zig`, `font/nerd_font_tables.zig`, `unicode/lut.zig`
and `unicode/symbols_table.zig`. MIT License:

```text
MIT License

Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

nom's own source also carries one function taken from Ghostty, `decodePng` in
`src/term/terminal.zig`, under the same licence, and draws a curly underline to
the measurements of Ghostty's.

Ghostty generates `font/nerd_font_tables.zig` from the glyph rules in Nerd
Fonts' font patcher, which is under the MIT License, Copyright (c) 2014 Ryan L
McIntyre (see [Symbols Nerd Font](#symbols-nerd-font)).

Ghostty's terminal code in turn contains a UTF-8 decoder based on Bjoern
Hoehrmann's (see [Bjoern Hoehrmann's UTF-8 decoder](#bjoern-hoehrmanns-utf-8-decoder)),
the X11 colour names (see [X11 colour names](#x11-colour-names)), and code
taken from Zig's standard library (see [Zig](#zig)).

### uucode

Unicode properties and grapheme handling, from
[uucode](https://github.com/jacobsandlund/uucode) at commit
`1fb73433bba5d93366c57f23ff2e9d7939746500`. MIT License:

```text
MIT License

Copyright (c) 2026 Jacob Sandlund

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies
of the Software, and to permit persons to whom the Software is furnished to do
so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### Unicode Character Database

nom-gui's Unicode tables are generated from the Unicode Character Database
files that uucode ships. Unicode License V3:

```text
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2025 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

### Bjoern Hoehrmann's UTF-8 decoder

Ghostty's and uucode's UTF-8 decoders are based on Bjoern Hoehrmann's DFA
decoder (https://bjoern.hoehrmann.de/utf-8/decoder/dfa/). MIT License:

```text
Copyright (c) 2008-2009 Bjoern Hoehrmann <bjoern@hoehrmann.de>

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

### X11 colour names

Ghostty embeds `rgb.txt`, the X11 colour names, from X.Org's
[rgb](https://gitlab.freedesktop.org/xorg/app/rgb) package. That package's
COPYING, whole:

```text
Copyright 1985, 1989, 1998  The Open Group

Permission to use, copy, modify, distribute, and sell this software and its
documentation for any purpose is hereby granted without fee, provided that
the above copyright notice appear in all copies and that both that
copyright notice and this permission notice appear in supporting
documentation.

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
IN NO EVENT SHALL THE OPEN GROUP BE LIABLE FOR ANY CLAIM, DAMAGES OR
OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
OTHER DEALINGS IN THE SOFTWARE.

Except as contained in this notice, the name of The Open Group shall
not be used in advertising or otherwise to promote the sale, use or
other dealings in this Software without prior written authorization
from The Open Group.

Copyright (c) 1994, 2008, Oracle and/or its affiliates.

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the "Software"),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice (including the next
paragraph) shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### Wuffs

nom decodes PNG images with [Wuffs](https://github.com/google/wuffs)
0.4.0-alpha.10 (`release/c/wuffs-v0.4.c`, commit
`7411f488fe2e2c205c3d3b3d28638b7356522930`; the file reads "Copyright 2017
The Wuffs Authors."). Wuffs is licensed under the Apache License 2.0 or the MIT
License, at the user's option; nom uses it under the MIT License:

```text
Copyright 2023 The Wuffs Authors

Permission is hereby granted, free of charge, to any
person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the
Software without restriction, including without
limitation the rights to use, copy, modify, merge,
publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software
is furnished to do so, subject to the following
conditions:

The above copyright notice and this permission notice
shall be included in all copies or substantial portions
of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF
ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED
TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A
PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT
SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR
IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
DEALINGS IN THE SOFTWARE.
```

### Zig

Every Zig program contains parts of Zig's standard library and its compiler
runtime (compiler_rt); nom-gui is built with Zig 0.17.0. Its bindings to the
system libraries also use the helper modules of
[translate-c](https://github.com/ziglang/translate-c). Both are MIT License:

```text
The MIT License (Expat)

Copyright (c) Zig contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### GNU C Library start-up files

`_start`, `_init` and `_fini` come from the GNU C Library's start-up files,
which are linked into every program that uses the system's C library. They are
licensed under the GNU Lesser General Public License 2.1 or later with
this exception: "the Free Software Foundation gives you unlimited permission to
link the compiled version of this file with other programs, and to distribute
those programs without any restriction coming from the use of this file."

## Assets embedded in nom-gui

### Symbols Nerd Font

`SymbolsNerdFont-Regular.ttf` 3.4.0, unchanged, from
[Nerd Fonts](https://github.com/ryanoasis/nerd-fonts), in the package Ghostty
pins. The font gathers icons from the sets listed in
[SYMBOLS-NERD-FONT-NOTICES.txt](src/gui/fonts/SYMBOLS-NERD-FONT-NOTICES.txt),
which gives each set's copyright line, or its authors where the set has none,
its licence, and those licences' texts, Nerd Fonts' own included. Every set's
licence allows bundling. Material Design Icons, under the Apache License 2.0,
says some of its icons keep licences of their own and doesn't say which.

### Noto Color Emoji and Noto Emoji

`NotoColorEmoji.ttf` 2.051 (Copyright 2022 Google Inc.) and
`NotoEmoji-Regular.ttf` 3.005 (Copyright 2013 Google LLC), unchanged, from
[Noto Emoji](https://github.com/googlefonts/noto-emoji), in Ghostty's package.
Both are under the SIL Open Font License 1.1, in
[NOTO-EMOJI-LICENSE.txt](src/gui/fonts/NOTO-EMOJI-LICENSE.txt). Noto is a
trademark of Google Inc.

### Terminal colour themes

- **Catppuccin Frappe, Latte, Macchiato and Mocha**: from
  [catppuccin/ghostty](https://github.com/catppuccin/ghostty) at commit
  `92b40c1137b647bdc21f999c098d19d3f59a0227`, without `split-divider-color`.
- **Nord**: converted to Ghostty's theme format from
  [nordtheme/alacritty](https://github.com/nordtheme/alacritty)'s
  `src/nord.yaml` at commit `9949642f3903e8fcb62bfc03f09410e3d78440c2`.
- **Rose Pine and Rose Pine Dawn**: from
  [rose-pine/ghostty](https://github.com/rose-pine/ghostty) at commit
  `d8b4ec06e0cde80fb2bfbf59021ff0a332c77388`, unchanged.
- **Solarized Dark and Solarized Light**: written from the colour table in
  [altercation/solarized](https://github.com/altercation/solarized)'s README at
  commit `62f656a02f93c5190a8753159e34b385588d5ff3`.
- **Tokyo Night and Tokyo Night Day**: from
  [folke/tokyonight.nvim](https://github.com/folke/tokyonight.nvim)'s Ghostty
  extras at commit `cdc07ac78467a233fd62c493de29a17e0cf2b2b6`, unchanged.
  Apache License 2.0, whose full text is at the [end of this file](#apache-license-20).
  The project has no NOTICE file.

Catppuccin, MIT License:

```text
MIT License

Copyright (c) 2021 Catppuccin

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Nord, MIT License:

```text
MIT License (MIT)

Copyright (c) 2016-present Sven Greb <development@svengreb.de> (https://www.svengreb.de)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Rosé Pine, MIT License:

```text
MIT License

Copyright (c) Rosé Pine

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

Solarized, MIT License:

```text
Copyright (c) 2011 Ethan Schoonover

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```

### Icons from Adwaita

Twelve of nom's icons are copies of symbolic icons from adwaita-icon-theme 51.0
by the GNOME Project (https://www.gnome.org). adwaita-icon-theme is licensed
under the GNU LGPL v3 or the Creative Commons Attribution-Share Alike 3.0 United
States License; nom uses these icons under the latter
(https://creativecommons.org/licenses/by-sa/3.0/us/), and the copies nom ships
are under the same licence.

| nom's icon | Adwaita's original, under `Adwaita/symbolic/` |
| --- | --- |
| `nom-insert-text-symbolic.svg` | `actions/insert-text-symbolic.svg` |
| `nom-prompt-document-symbolic.svg` | `mimetypes/text-x-generic-symbolic.svg` |
| `nom-prompt-folder-symbolic.svg` | `places/folder-symbolic.svg` |
| `nom-prompt-terminal-symbolic.svg` | `legacy/utilities-terminal-symbolic.svg` |
| `nom-prompt-server-symbolic.svg` | `places/network-server-symbolic.svg` |
| `nom-prompt-package-symbolic.svg` | `mimetypes/package-x-generic-symbolic.svg` |
| `nom-prompt-link-symbolic.svg` | `actions/insert-link-symbolic.svg` |
| `nom-prompt-person-symbolic.svg` | `status/avatar-default-symbolic.svg` |
| `nom-prompt-clock-symbolic.svg` | `legacy/preferences-system-time-symbolic.svg` |
| `nom-prompt-star-symbolic.svg` | `status/starred-symbolic.svg` |
| `nom-prompt-gear-symbolic.svg` | `legacy/emblem-system-symbolic.svg` |
| `nom-prompt-plus-symbolic.svg` | `actions/list-add-symbolic.svg` |

Changes: each file is renamed, and in `nom-prompt-link-symbolic.svg` the
`<svg>` element's height is `16px` where the original reads `15.9805px`.
Nothing else differs.

### Program logos

nom shows a small icon for the program running in a terminal. For the programs
below, that icon is a one-colour rendition of the program's logo, drawn by hand
for nom with the logo as a visual reference. The logos and names are their
owners' trademarks. nom uses them only to identify the program running, and
that use implies no affiliation with or endorsement by their owners. Where the
reference artwork is published under a licence, its credit and licence are
given.

| nom's icon | Mark | Reference |
| --- | --- | --- |
| `nom-program-claude-symbolic.svg` | Claude's mark, Anthropic's | [Claude_AI_symbol.svg](https://commons.wikimedia.org/wiki/File:Claude_AI_symbol.svg), CC0 1.0 on Wikimedia Commons |
| `nom-program-pi-symbolic.svg` | the pi coding agent's logo, its owner's | https://pi.dev/logo-auto.svg |
| `nom-program-codex-symbolic.svg` | Codex's mark, OpenAI's | `codex-color.svg` from [LobeHub Icons](https://github.com/lobehub/lobe-icons) 1.107.0, MIT License, Copyright (c) 2023 LobeHub |
| `nom-program-vim-symbolic.svg` | Vim's logo, the Vim project's | drawn by hand as one path, no artwork copied; reference [Vimlogo.svg](https://commons.wikimedia.org/wiki/File:Vimlogo.svg); the same diamond-and-V shape is in the public-domain [Icon-Vim.svg](https://commons.wikimedia.org/wiki/File:Icon-Vim.svg) |
| `nom-program-neovim-symbolic.svg` | Neovim's mark, the Neovim project's | https://neovim.io/logos/neovim-mark.svg; Neovim logo by Jason Long, CC BY 3.0 (https://creativecommons.org/licenses/by/3.0/) |
| `nom-program-python-symbolic.svg` | the Python logo, the Python Software Foundation's | `python-logo-only.svg`, from https://www.python.org/community/logos/ |
| `nom-program-node-symbolic.svg` | the Node.js logo, the OpenJS Foundation's | https://nodejs.org/static/logos/nodejsHex.svg |
| `nom-program-npm-symbolic.svg` | npm's logo, npm, Inc.'s | `npm square/n.svg` from https://github.com/npm/logos |
| `nom-program-go-symbolic.svg` | the Go logo, Google's | https://go.dev/images/go-logo-blue.svg, from https://go.dev/brand |
| `nom-program-rust-symbolic.svg` | the Rust logo, the Rust Foundation's | https://www.rust-lang.org/static/images/rust-logo-blk.svg; the Rust logo is licensed CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/) |
| `nom-program-ruby-symbolic.svg` | the Ruby logo | https://www.ruby-lang.org/images/header-ruby-logo.svg; the Ruby logo is Copyright © 2006, Yukihiro Matsumoto, licensed CC BY-SA 2.5 (https://creativecommons.org/licenses/by-sa/2.5/) |
| `nom-program-zig-symbolic.svg` | Zig's mark, the Zig Software Foundation's | `zig-mark.svg` from https://github.com/ziglang/logo; the Zig logo is licensed CC BY-SA 4.0 (https://creativecommons.org/licenses/by-sa/4.0/) |
| `nom-program-terraform-symbolic.svg` | Terraform's mark, HashiCorp's | `terraform-color-24.svg` from HashiCorp's [Flight icons](https://github.com/hashicorp/design-system/tree/main/packages/flight-icons), Mozilla Public License 2.0, Copyright (c) 2021 HashiCorp, Inc. |

The change from each reference: redrawn as a single flat colour on a 16-pixel
grid. nom's other icons are nom's own drawings.

## Files in the source tree only

These are used to build or test nom and are not part of `nom-gui`.

- `tests/gui/fonts/nom-fixture-sans-regular.ttf`: a renamed subset of Adwaita
  Sans, for the window tests, under the SIL Open Font License 1.1. Its notice is
  beside it in [OFL-Adwaita.txt](tests/gui/fonts/OFL-Adwaita.txt).
- `tests/gui/virtual-keyboard.xml` and `tests/gui/virtual-pointer.xml`: the
  Wayland `virtual_keyboard_unstable_v1` and `wlr_virtual_pointer_unstable_v1`
  protocol descriptions. Each file holds its own copyright and MIT-style
  licence notice.

## Libraries used from your system

nom-gui links at run time to libraries already on your system, and contains
none of their code apart from the GNU C Library's start-up files above: GTK 4,
libadwaita, GLib (with GObject and GIO), Pango, GStreamer and the GNU C Library
(GNU LGPL 2.1 or later; Pango 2.0 or later), cairo (GNU LGPL 2.1 or Mozilla
Public License 1.1), Graphene, HarfBuzz and libepoxy (MIT), FreeType (FreeType
License or GNU GPL 2.0 or later) and fontconfig (an MIT-style licence). Their
licences come with your distribution's packages of them.

## Apache License 2.0

The full text, as Tokyo Night ships it:

```text
                                 Apache License
                           Version 2.0, January 2004
                        http://www.apache.org/licenses/

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION

   1. Definitions.

      "License" shall mean the terms and conditions for use, reproduction,
      and distribution as defined by Sections 1 through 9 of this document.

      "Licensor" shall mean the copyright owner or entity authorized by
      the copyright owner that is granting the License.

      "Legal Entity" shall mean the union of the acting entity and all
      other entities that control, are controlled by, or are under common
      control with that entity. For the purposes of this definition,
      "control" means (i) the power, direct or indirect, to cause the
      direction or management of such entity, whether by contract or
      otherwise, or (ii) ownership of fifty percent (50%) or more of the
      outstanding shares, or (iii) beneficial ownership of such entity.

      "You" (or "Your") shall mean an individual or Legal Entity
      exercising permissions granted by this License.

      "Source" form shall mean the preferred form for making modifications,
      including but not limited to software source code, documentation
      source, and configuration files.

      "Object" form shall mean any form resulting from mechanical
      transformation or translation of a Source form, including but
      not limited to compiled object code, generated documentation,
      and conversions to other media types.

      "Work" shall mean the work of authorship, whether in Source or
      Object form, made available under the License, as indicated by a
      copyright notice that is included in or attached to the work
      (an example is provided in the Appendix below).

      "Derivative Works" shall mean any work, whether in Source or Object
      form, that is based on (or derived from) the Work and for which the
      editorial revisions, annotations, elaborations, or other modifications
      represent, as a whole, an original work of authorship. For the purposes
      of this License, Derivative Works shall not include works that remain
      separable from, or merely link (or bind by name) to the interfaces of,
      the Work and Derivative Works thereof.

      "Contribution" shall mean any work of authorship, including
      the original version of the Work and any modifications or additions
      to that Work or Derivative Works thereof, that is intentionally
      submitted to Licensor for inclusion in the Work by the copyright owner
      or by an individual or Legal Entity authorized to submit on behalf of
      the copyright owner. For the purposes of this definition, "submitted"
      means any form of electronic, verbal, or written communication sent
      to the Licensor or its representatives, including but not limited to
      communication on electronic mailing lists, source code control systems,
      and issue tracking systems that are managed by, or on behalf of, the
      Licensor for the purpose of discussing and improving the Work, but
      excluding communication that is conspicuously marked or otherwise
      designated in writing by the copyright owner as "Not a Contribution."

      "Contributor" shall mean Licensor and any individual or Legal Entity
      on behalf of whom a Contribution has been received by Licensor and
      subsequently incorporated within the Work.

   2. Grant of Copyright License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      copyright license to reproduce, prepare Derivative Works of,
      publicly display, publicly perform, sublicense, and distribute the
      Work and such Derivative Works in Source or Object form.

   3. Grant of Patent License. Subject to the terms and conditions of
      this License, each Contributor hereby grants to You a perpetual,
      worldwide, non-exclusive, no-charge, royalty-free, irrevocable
      (except as stated in this section) patent license to make, have made,
      use, offer to sell, sell, import, and otherwise transfer the Work,
      where such license applies only to those patent claims licensable
      by such Contributor that are necessarily infringed by their
      Contribution(s) alone or by combination of their Contribution(s)
      with the Work to which such Contribution(s) was submitted. If You
      institute patent litigation against any entity (including a
      cross-claim or counterclaim in a lawsuit) alleging that the Work
      or a Contribution incorporated within the Work constitutes direct
      or contributory patent infringement, then any patent licenses
      granted to You under this License for that Work shall terminate
      as of the date such litigation is filed.

   4. Redistribution. You may reproduce and distribute copies of the
      Work or Derivative Works thereof in any medium, with or without
      modifications, and in Source or Object form, provided that You
      meet the following conditions:

      (a) You must give any other recipients of the Work or
          Derivative Works a copy of this License; and

      (b) You must cause any modified files to carry prominent notices
          stating that You changed the files; and

      (c) You must retain, in the Source form of any Derivative Works
          that You distribute, all copyright, patent, trademark, and
          attribution notices from the Source form of the Work,
          excluding those notices that do not pertain to any part of
          the Derivative Works; and

      (d) If the Work includes a "NOTICE" text file as part of its
          distribution, then any Derivative Works that You distribute must
          include a readable copy of the attribution notices contained
          within such NOTICE file, excluding those notices that do not
          pertain to any part of the Derivative Works, in at least one
          of the following places: within a NOTICE text file distributed
          as part of the Derivative Works; within the Source form or
          documentation, if provided along with the Derivative Works; or,
          within a display generated by the Derivative Works, if and
          wherever such third-party notices normally appear. The contents
          of the NOTICE file are for informational purposes only and
          do not modify the License. You may add Your own attribution
          notices within Derivative Works that You distribute, alongside
          or as an addendum to the NOTICE text from the Work, provided
          that such additional attribution notices cannot be construed
          as modifying the License.

      You may add Your own copyright statement to Your modifications and
      may provide additional or different license terms and conditions
      for use, reproduction, or distribution of Your modifications, or
      for any such Derivative Works as a whole, provided Your use,
      reproduction, and distribution of the Work otherwise complies with
      the conditions stated in this License.

   5. Submission of Contributions. Unless You explicitly state otherwise,
      any Contribution intentionally submitted for inclusion in the Work
      by You to the Licensor shall be under the terms and conditions of
      this License, without any additional terms or conditions.
      Notwithstanding the above, nothing herein shall supersede or modify
      the terms of any separate license agreement you may have executed
      with Licensor regarding such Contributions.

   6. Trademarks. This License does not grant permission to use the trade
      names, trademarks, service marks, or product names of the Licensor,
      except as required for reasonable and customary use in describing the
      origin of the Work and reproducing the content of the NOTICE file.

   7. Disclaimer of Warranty. Unless required by applicable law or
      agreed to in writing, Licensor provides the Work (and each
      Contributor provides its Contributions) on an "AS IS" BASIS,
      WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
      implied, including, without limitation, any warranties or conditions
      of TITLE, NON-INFRINGEMENT, MERCHANTABILITY, or FITNESS FOR A
      PARTICULAR PURPOSE. You are solely responsible for determining the
      appropriateness of using or redistributing the Work and assume any
      risks associated with Your exercise of permissions under this License.

   8. Limitation of Liability. In no event and under no legal theory,
      whether in tort (including negligence), contract, or otherwise,
      unless required by applicable law (such as deliberate and grossly
      negligent acts) or agreed to in writing, shall any Contributor be
      liable to You for damages, including any direct, indirect, special,
      incidental, or consequential damages of any character arising as a
      result of this License or out of the use or inability to use the
      Work (including but not limited to damages for loss of goodwill,
      work stoppage, computer failure or malfunction, or any and all
      other commercial damages or losses), even if such Contributor
      has been advised of the possibility of such damages.

   9. Accepting Warranty or Additional Liability. While redistributing
      the Work or Derivative Works thereof, You may choose to offer,
      and charge a fee for, acceptance of support, warranty, indemnity,
      or other liability obligations and/or rights consistent with this
      License. However, in accepting such obligations, You may act only
      on Your own behalf and on Your sole responsibility, not on behalf
      of any other Contributor, and only if You agree to indemnify,
      defend, and hold each Contributor harmless for any liability
      incurred by, or claims asserted against, such Contributor by reason
      of your accepting any such warranty or additional liability.

   END OF TERMS AND CONDITIONS

   APPENDIX: How to apply the Apache License to your work.

      To apply the Apache License to your work, attach the following
      boilerplate notice, with the fields enclosed by brackets "[]"
      replaced with your own identifying information. (Don't include
      the brackets!)  The text should be enclosed in the appropriate
      comment syntax for the file format. We also recommend that a
      file or class name and description of purpose be included on the
      same "printed page" as the copyright notice for easier
      identification within third-party archives.

   Copyright [yyyy] [name of copyright owner]

   Licensed under the Apache License, Version 2.0 (the "License");
   you may not use this file except in compliance with the License.
   You may obtain a copy of the License at

       http://www.apache.org/licenses/LICENSE-2.0

   Unless required by applicable law or agreed to in writing, software
   distributed under the License is distributed on an "AS IS" BASIS,
   WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
   See the License for the specific language governing permissions and
   limitations under the License.
```
