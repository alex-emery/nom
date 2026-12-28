#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
if [ "${1:-}" = inside ]; then
	work=$2
	bin=$3
	out=$work/out
	uid=$(id -u)
	echo "inside $$" >> "$work/pids.txt"
	nets=$(tail -n +3 /proc/net/dev | cut -d: -f1 | tr -d ' ' | tr '\n' ' ')
	{
		echo "sandbox $(date -Is)"
		echo "/run/user/$uid entries: $(ls -A "/run/user/$uid" | wc -l)"
		echo "/run/dbus entries: $(ls -A /run/dbus | wc -l)"
		echo "/tmp entries: $(ls -A /tmp | wc -l)"
		echo "/dev/snd: $(ls /dev/snd 2>&1 || true)"
		echo "net: $nets"
		echo "XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR"
		echo "PULSE_SERVER=$PULSE_SERVER"
	} > "$out/sandbox-check.txt"
	[ -z "$(ls -A "/run/user/$uid")" ] || { echo "audio_leg: /run/user/$uid is reachable" >&2; exit 3; }
	[ -z "$(ls -A /run/dbus)" ] || { echo "audio_leg: /run/dbus is reachable" >&2; exit 3; }
	[ -z "$(ls -A /tmp)" ] || { echo "audio_leg: /tmp is reachable" >&2; exit 3; }
	[ ! -e /dev/snd ] || { echo "audio_leg: /dev/snd is reachable" >&2; exit 3; }
	[ "$nets" = "lo " ] || { echo "audio_leg: a network other than lo is reachable" >&2; exit 3; }
	case $XDG_RUNTIME_DIR in "$work"/*) ;; *) echo "audio_leg: XDG_RUNTIME_DIR is outside $work" >&2; exit 3 ;; esac
	pipewire > "$work/pipewire.log" 2>&1 &
	echo "pipewire $!" >> "$work/pids.txt"
	until [ -S "$XDG_RUNTIME_DIR/pipewire-0" ]; do sleep 0.1; done
	wireplumber > "$work/wireplumber.log" 2>&1 &
	echo "wireplumber $!" >> "$work/pids.txt"
	pipewire-pulse > "$work/pipewire-pulse.log" 2>&1 &
	echo "pipewire-pulse $!" >> "$work/pids.txt"
	until pactl info > /dev/null 2>&1; do sleep 0.1; done
	pactl info > "$out/pactl-info.txt"
	"$here/tools/throwaway_rex.sh" run > "$work/rex.log" 2>&1 &
	echo "rex $!" >> "$work/pids.txt"
	"$here/tools/throwaway_rex.sh" wait
	"$here/tools/throwaway_rex.sh" cli new audio --json > "$out/session.json"
	rc=0
	NOM_AUDIO_LEG_REX=$("$here/tools/throwaway_rex.sh" sock) NOM_AUDIO_LEG_DIR=$out \
		NOM_AUDIO_LEG_MIC_HOST="until pactl list sources short | grep -q rex_microphone; do sleep 0.1; done; pactl list sources short > $out/sources.txt; pactl get-default-source > $out/default-source.txt; exec parec --latency-msec=10 -d rex_microphone --raw --format=s16le --rate=16000 --channels=1 $out/mic.raw" \
		NOM_AUDIO_LEG_SPEAKER_HOST="until pactl list sinks short | grep -q rex_speaker; do sleep 0.1; done; pactl list sinks short > $out/sinks.txt; pactl get-default-sink > $out/default-sink.txt; exec pacat -d rex_speaker --raw --format=s16le --rate=48000 --channels=2 $work/tone48k.raw" \
		"$bin" > "$out/leg.txt" 2>&1 || rc=$?
	"$here/tools/throwaway_rex.sh" stop > "$out/rex-stop.txt" 2>&1 || true
	for name in pipewire-pulse wireplumber pipewire; do
		kill "$(sed -n "s/^$name //p" "$work/pids.txt")" 2>/dev/null || true
	done
	wait || true
	for pid in $(sed -n 's/^\(pipewire\|wireplumber\|pipewire-pulse\|rex\) //p' "$work/pids.txt"); do
		if kill -0 "$pid" 2>/dev/null; then echo "running $pid"; else echo "stopped $pid"; fi
	done > "$out/stopped.txt"
	exit $rc
fi
usage="usage: tools/audio_leg.sh <gui-tests binary built with -Dtest-filter='audio leg'> <work dir under ~/.local/state/nom-rex/audio-*>"
bin=${1:?$usage}
work=${2:?$usage}
case $work in "$HOME"/.local/state/nom-rex/audio-*) ;; *) echo "$usage" >&2; exit 2 ;; esac
mkdir -p "$work/out" "$work/home" "$work/cfg/wireplumber/wireplumber.conf.d" "$work/state" "$work/cache" "$work/run"
chmod 700 "$work/run"
echo "bwrap $$" > "$work/pids.txt"
cp "$bin" "$work/gui-tests"
printf '%s\n' 'wireplumber.profiles = {' '  main = {' '    hardware.audio = disabled' '    hardware.bluetooth = disabled' '    hardware.video-capture = disabled' '    support.reserve-device = disabled' '    monitor.alsa.reserve-device = disabled' '    support.portal-permissionstore = disabled' '    script.client.access-portal = disabled' '    support.logind = disabled' '    monitor.bluez.seat-monitoring = disabled' '    monitor.camera.seat-monitoring = disabled' '    support.dbus = disabled' '  }' '}' > "$work/cfg/wireplumber/wireplumber.conf.d/90-private.conf"
python3 -I -B -c 'import math, struct, sys
sys.stdout.buffer.write(b"".join(struct.pack("<hh", s, s) for s in (int(8000 * math.sin(2 * math.pi * 440 * i / 48000)) for i in range(48000 * 4))))' > "$work/tone48k.raw"
exec bwrap --ro-bind / / --dev /dev --tmpfs /dev/shm --tmpfs /tmp --proc /proc --tmpfs "/run/user/$(id -u)" --tmpfs /run/dbus --bind "$work" "$work" --unshare-net --unshare-pid --die-with-parent \
	env -i PATH=/usr/bin:/bin HOME="$work/home" XDG_RUNTIME_DIR="$work/run" XDG_CONFIG_HOME="$work/cfg" XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache" \
	PULSE_SERVER="unix:$work/run/pulse/native" PIPEWIRE_RUNTIME_DIR="$work/run" NOM_REX_ROOT="$work/r" \
	sh "$0" inside "$work" "$work/gui-tests"
