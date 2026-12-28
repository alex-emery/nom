#!/bin/sh
# Exits 1, naming each file and line, when a file under src/desk, src/rex,
# src/term or src/ws imports or embeds a path under gui/. Those modules never
# depend on src/gui; gui imports them, not the other way round.
# mise run test runs it.
. "$(dirname "$0")/lib.sh" || exit 1

files=$(find src/desk src/rex src/term src/ws -name '*.zig' | sort) || exit 1

bad=0
for f in $files; do
	hits=$(grep -nE '@(import|embedFile)\("([^"]*/)?gui/' "$f")
	case $? in
	0)
		printf '%s\n' "$hits" | while IFS= read -r hit; do
			echo "tools/layers.sh: $f:${hit%%:*}: reaches into gui/, which src/desk, src/rex, src/term and src/ws never depend on" >&2
		done
		bad=1
		;;
	1) ;;
	*)
		echo "tools/layers.sh: grep failed on $f" >&2
		bad=1
		;;
	esac
done
exit "$bad"
