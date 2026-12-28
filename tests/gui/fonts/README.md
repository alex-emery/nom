# Vendored fixture fonts

One tiny subset that pins the GTK window tests to a known UI face, apart from
`monospace`, which `../fonts.conf` maps to the host's DejaVu Sans Mono: "Nom
Fixture Sans" is a proportional ASCII face for the UI path. It is a renamed
OFL subset (no Reserved Font Name is declared in the source licence), with the
source's licence text beside it.

- `nom-fixture-sans-regular.ttf`: from
  `/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf`
  (licence: `OFL-Adwaita.txt`), cut with:

      pyftsubset /usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf --unicodes="U+0020-007E" --name-IDs='*' --output-file=nom-fixture-sans-regular.ttf

  and pinned to its default instance (the source is a variable font; the
  static instance keeps fontconfig from seeing one file as nine faces):

      python3 -m fontTools.varLib.instancer nom-fixture-sans-regular.ttf wght=400 opsz=14

  then renamed (name table IDs 1, 4, 6, 16, 17 and, where present, the WWS
  family ID 21) to "Nom Fixture Sans" with fontTools, keeping every other name
  record.

## Licence

The subset is licensed under the SIL Open Font License, Version 1.1, copied
beside it (`OFL-Adwaita.txt`).
