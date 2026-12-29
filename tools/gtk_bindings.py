#!/usr/bin/env python3
"""Generate Zig bindings for the host's GTK, font and OS headers."""
import argparse
import shlex
import subprocess
import tempfile
from pathlib import Path


_BINDING_SOURCE = r'''#include <gtk/gtk.h>
#include <adwaita.h>
#include <epoxy/gl.h>
#include <gst/gst.h>
#include <glib-unix.h>
'''

_FONT_SOURCE = r'''#include <fontconfig/fontconfig.h>
#include <freetype2/freetype/ftbbox.h>
#include <freetype2/freetype/ftoutln.h>
#include <freetype2/freetype/ftsynth.h>
#include <harfbuzz/hb-ft.h>
'''


def _translate(translator: str, zig_lib: str, aro_resource_dir: str,
               header: Path, output: Path, include_flags: list[str]) -> None:
    subprocess.run([
        translator,
        f'--zig-lib={zig_lib}',
        '-lc',
        '-fmodule-libs',
        f'-o={output}',
        '--',
        '-resource-dir', aro_resource_dir,
        '-w',
        *include_flags,
        str(header),
    ], check=True)


def generate(root: Path, translator: str, zig_lib: str, aro_resource_dir: str,
             include_flags: list[str], outputs: dict[str, Path]) -> None:
    with tempfile.TemporaryDirectory(prefix='nom-gtk-bindings-') as temporary:
        wrappers = Path(temporary)
        sources = {
            'gtk_c': wrappers / 'gtk_bindings.c',
            'font_c': wrappers / 'font_bindings.c',
            'os_c': root / 'src/c/os.h',
        }
        sources['gtk_c'].write_bytes(_BINDING_SOURCE.encode())
        sources['font_c'].write_bytes(_FONT_SOURCE.encode())
        for name, header in sources.items():
            _translate(translator, zig_lib, aro_resource_dir, header,
                       outputs[name], include_flags)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--translate-c', required=True)
    parser.add_argument('--zig-lib', required=True)
    parser.add_argument('--aro-resource-dir', required=True)
    parser.add_argument('--package', action='append', required=True)
    parser.add_argument('--gtk-out', required=True)
    parser.add_argument('--font-out', required=True)
    parser.add_argument('--os-out', required=True)
    args = parser.parse_args()
    include_flags = shlex.split(subprocess.check_output(
        ['pkg-config', '--cflags', '--keep-system-cflags', *args.package], text=True))
    root = Path(__file__).resolve().parents[1]
    generate(root, args.translate_c, args.zig_lib, args.aro_resource_dir, include_flags,
             {'gtk_c': Path(args.gtk_out), 'font_c': Path(args.font_out),
              'os_c': Path(args.os_out)})


if __name__ == '__main__':
    main()
