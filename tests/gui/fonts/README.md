# Vendored fixture fonts

Tiny fonts that pin the GTK window tests to known faces, apart from
`monospace`, which `../fonts.conf` maps to the host's DejaVu Sans Mono: "Nom
Fixture Sans" is a proportional ASCII face for the UI path, and "Nom Fixture
Color" a colour font for the terminal, with glyphs FreeType can draw and glyphs
it can't. `../fonts.conf` rejects every other colour font and any font with
U+1F9D1, so an emoji there comes from the fonts nom carries. The first is a
renamed OFL subset (no Reserved Font Name is declared in the source licence),
with the source's licence text beside it; the second is nom's own.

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

- `nom-fixture-color.ttf`: empty outlines painted red by a COLR table, "A",
  U+26A1 and U+F07B as COLRv1, which FreeType can't draw, U+2705 and U+10FFFD
  as COLRv0, which it can, and U+23FA as a plain outline in the text's colour,
  made with fontTools:

      import sys
      from fontTools.fontBuilder import FontBuilder
      from fontTools.pens.ttGlyphPen import TTGlyphPen
      from fontTools.colorLib.builder import buildCOLR, buildCPAL
      def square():
          p = TTGlyphPen(None)
          p.moveTo((100, 0)); p.lineTo((100, 800)); p.lineTo((900, 800)); p.lineTo((900, 0)); p.closePath()
          return p.glyph()
      empty = lambda: TTGlyphPen(None).glyph()
      order = ['.notdef', 'letter', 'zap', 'check', 'square']
      b = FontBuilder(1000, isTTF=True)
      b.setupGlyphOrder(order)
      b.setupCharacterMap({0x41: 'letter', 0x26a1: 'zap', 0xf07b: 'zap', 0x2705: 'check', 0x10fffd: 'check', 0x23fa: 'square'})
      b.setupGlyf({'.notdef': empty(), 'letter': empty(), 'zap': empty(), 'check': empty(), 'square': square()})
      b.setupHorizontalMetrics({g: (1000, 0) for g in order})
      b.setupHorizontalHeader(ascent=800, descent=-200)
      b.setupNameTable({'familyName': 'Nom Fixture Color', 'styleName': 'Regular', 'psName': 'NomFixtureColor-Regular'})
      b.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
      b.setupPost()
      red = {'Format': 10, 'Glyph': 'square', 'Paint': {'Format': 2, 'PaletteIndex': 0, 'Alpha': 1.0}}
      b.font['COLR'] = buildCOLR({'letter': red, 'zap': red, 'check': [('square', 0)]})
      b.font['CPAL'] = buildCPAL([[(1.0, 0.0, 0.0, 1.0)]])
      b.font['head'].created = b.font['head'].modified = 0
      b.font.recalcTimestamp = False
      b.save(sys.argv[1])

  run as `python3 -I <script> nom-fixture-color.ttf`.

## Licence

The subset is licensed under the SIL Open Font License, Version 1.1, copied
beside it (`OFL-Adwaita.txt`).
