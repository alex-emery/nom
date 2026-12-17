# nom

nom is rex's Linux client: a GTK desk for your rex hosts. It shows and drives
the sessions on them, as rex's Mac app does on the Mac, and tells you when a
terminal needs you.

nom is published here as a binary: this repository holds its releases, its
licence and its third-party notices.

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
  sudo apt install libgtk-4-1 libadwaita-1-0 libepoxy0 libfontconfig1 libfreetype6 libharfbuzz0b libpango-1.0-0 libpangoft2-1.0-0 libgstreamer1.0-0 gstreamer1.0-plugins-base
  ```

  `gstreamer1.0-plugins-base` is only needed for sounds.
- A rex server that speaks rex's API revision 27 or later, on this machine or
  on a host you can reach.
- `rex` on your PATH, for Forward Port….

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

When a newer release is out, nom says so and links its release page. Download
the new binary the same way and replace the old one; a nom that is already
running keeps going until you restart it.

## Connections

nom dials only the rex hosts you add. It also asks this repository's newest
release page which release is newest, at launch and once a day, sending only
your IP address and the user agent `nom/<version>`.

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

## Files

- Settings: `~/.config/nom/config.toml` (`$XDG_CONFIG_HOME/nom`), applied as
  you edit it.
- The sidebar, Activity and the place a relaunch shows:
  `~/.local/state/nom/prefs.json` (`$XDG_STATE_HOME/nom`).
- The log: `~/.local/state/nom/nom.log`. It holds ids, counts, times and
  reasons, never terminal content.

## Reporting a problem

Open an issue at https://github.com/alex-emery/nom/issues. Say what you did,
what you expected and what happened instead, and paste nom's and rex's versions:
**Copy Version Info**, in the command palette (Ctrl+Shift+P), puts them on the
clipboard. The lines of `nom.log` from around the time it happened help too;
read them over before you attach them.

## Licence

nom is free to download and use, under the terms in [LICENSE](LICENSE). Its
source is not published. It contains third-party components under their own
licences, listed with their notices in [THIRD-PARTY.md](THIRD-PARTY.md).
