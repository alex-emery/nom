# nom

![nom: splitting panes beside a coding agent, answering another agent that is waiting for permission, then opening a release running on a second host](assets/demo.webp)

This is nom itself, driven by a script. The project and the programs' output,
the agents' included, are made up.

nom is rex's Linux client: a GTK desk for your rex hosts. It shows and drives
the sessions on them, as rex's Mac app does on the Mac, and tells you when a
terminal needs you.

## Status

Pre-release. Versions are 0.0.x, and behaviour can change from one release to
the next.

## Requirements

- Linux on x86-64. Any x86-64 CPU will do.
- glibc 2.36 or newer, and GTK 4, libadwaita, GStreamer, Pango, HarfBuzz,
  FreeType, fontconfig and libepoxy from your system. Each release is built on
  Ubuntu 26.04 LTS against GTK 4.22 and libadwaita 1.9, so Ubuntu 26.04 or
  newer works. It has also run on GTK 4.24 with libadwaita 1.10. On Ubuntu:

  ```sh
  sudo apt install libgtk-4-1 libadwaita-1-0 libepoxy0 libfontconfig1 libfreetype6 libharfbuzz0b libpango-1.0-0 libpangoft2-1.0-0 libgstreamer1.0-0 gstreamer1.0-plugins-base gstreamer1.0-plugins-good
  ```

  The two `gstreamer1.0-plugins` packages are only needed for sound.
- A rex server that speaks rex's API revision 27 or later, on this machine or
  on a host you can reach.
- A monospaced font for the terminal. Icon and emoji fonts are optional:
  nom-gui carries Symbols Nerd Font, Noto Color Emoji and Noto Emoji
  ([src/gui/fonts](src/gui/fonts/README.md)), and a fallback font you choose
  comes before them.
- `rex` on your PATH, for `ssh://` hosts, Forward Port…, localhost and sign-in
  links from another host, Start Rex Server and Settings › Integrations.

## Install

Download `nom-gui-<version>-linux-x86_64` from the newest release on the
[Releases](https://github.com/alex-emery/nom/releases/latest) page, check it
against the `.sha256` file beside it, make it executable and put it on your
PATH:

```sh
sha256sum -c nom-gui-<version>-linux-x86_64.sha256
install -m 755 nom-gui-<version>-linux-x86_64 ~/.local/bin/nom-gui
```

## Update

When a newer release is out, nom says so. Update downloads it, checks its
signature and puts it in the running nom's place, and Relaunch starts it.

nom offers only View Release, a link to the release page, where it can't write
to the folder it is in, and in a build without `-Dupdate-key`, the public key
releases are signed for. v0.0.15 and older have no Update either. There,
download the new binary the same way and replace the old one; a nom that is
already running keeps going until you restart it.

## Connections

nom dials only the rex hosts you add. A release build also asks this
repository's newest release page which release is newest, at launch and once a
day, sending only your IP address and the user agent `nom/<version>`; a
development build, such as one you build yourself without `-Dversion`, never
does. Update downloads that release's file and its signature from GitHub, and
only when you press it.

## Uninstall

```sh
rm ~/.local/bin/nom-gui
```

Your settings and nom's state stay in `~/.config/nom` and `~/.local/state/nom`;
remove them too for a clean slate.

## Run

Start nom from a shell:

- `nom-gui` dials the rex server on this machine.
- `nom-gui --rex HOST` dials a rex host by name; `--rex` also takes
  `https://HOST`, `http://HOST:PORT` and `unix:///PATH`.

On sway, two lines in `~/.config/sway/config` make a key show and hide nom,
starting it if it isn't running:

```
for_window [app_id="dev.nom.Terminal"] move scratchpad, scratchpad show, resize set 80 ppt 60 ppt, move position 10 ppt 0
bindsym $mod+grave exec swaymsg '[app_id="dev.nom.Terminal"] scratchpad show' || nom-gui
```

nom then floats instead of tiling, and showing it over a fullscreen app ends
that app's fullscreen.

## Files

- Settings: `~/.config/nom/config.toml` (`$XDG_CONFIG_HOME/nom`), applied as
  you edit it.
- The sidebar, Activity and the place a relaunch shows:
  `~/.local/state/nom/prefs.json` (`$XDG_STATE_HOME/nom`).
- The log: `~/.local/state/nom/nom.log`. It holds ids, counts, times and
  reasons, never terminal content.

## Building from source

You need:

- [mise](https://mise.jdx.dev), which installs Zig 0.17.0 (`mise.toml`).
- GTK 4.14 or later, libadwaita 1.6 or later, GLib 2.86 or later, GStreamer 1.28
  or later, epoxy 1.5.8 or later, fontconfig, FreeType, HarfBuzz and Pango, with
  their development files, found through pkg-config.
- Python 3, which the build runs to generate the C bindings.

```sh
mise install
mise run build    # zig-out/bin/nom-gui
```

`zig-out/bin/nom-gui` dials `$XDG_RUNTIME_DIR/rex/server.sock` unless `--rex`
names another server.

## Tests

```sh
mise run test        # the layering check and the unit tests
mise run test-gui    # the GTK window tests on a private headless compositor
mise run fmt         # check formatting
```

`mise run test-gui` also needs `rex` on your PATH, sway (run headless, never on
your display), openssl, wayland-scanner, a C compiler (`cc`) and the DejaVu
Sans Mono font. It starts its own throwaway rex servers.

[GLOSSARY.md](GLOSSARY.md) has the words the code uses.

## Reporting a problem

Open an issue at https://github.com/alex-emery/nom/issues. Say what you did,
what you expected and what happened instead, and paste nom's and rex's versions:
**Copy Version Info**, in the command palette (Ctrl+Shift+P), puts them on the
clipboard. The lines of `nom.log` from around the time it happened help too;
read them over before you attach them.

## Licence

nom is under the MIT licence, in [LICENSE](LICENSE). Its third-party parts keep
their own licences, listed with their notices in
[THIRD-PARTY.md](THIRD-PARTY.md).
