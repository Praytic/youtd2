#!/usr/bin/env bash
# Generate ignored substitutes only in a new disposable checkout. No Drive
# access, real client settings, uploads or game exports are needed.
set -euo pipefail
if [[ $# != 1 || -e $1 || -L $1 ]]; then
  echo "usage: bash fixture_assets.sh NEW_WORKTREE" >&2
  exit 1
fi
target=$(realpath -m -- "$1")
root=$(git rev-parse --show-toplevel)
case "$target/" in "$root/"*) echo "Choose a location outside the game tree" >&2; exit 1;; esac
for tool in godot fc-match gst-launch-1.0; do command -v "$tool" >/dev/null; done
font=$(fc-match -f '%{file}' sans-serif)
test -s "$font"
umask 077
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
(
  cd "$scratch"
  gst-launch-1.0 -q audiotestsrc wave=silence num-buffers=2 ! audioconvert ! vorbisenc ! oggmux ! filesink location=silent.ogg
  gst-launch-1.0 -q audiotestsrc wave=silence num-buffers=2 ! audioconvert ! 'audio/x-raw,format=S16LE,channels=1' ! wavenc ! filesink location=silent.wav
  cat > blank.gd <<'GDSCRIPT'
extends SceneTree

func _init():
	for size in [Vector2i(128, 128), Vector2i(2048, 2048), Vector2i(2048, 5376)]:
		var image := Image.create(size.x, size.y, false, Image.FORMAT_RGBA8)
		image.fill(Color(0.1, 0.2, 0.3, 1.0))
		if image.save_png("%d.png" % size.y) != OK:
			quit(1)
			return
	quit()
GDSCRIPT
  HOME="$scratch" godot --headless --script blank.gd
)
git worktree add --detach "$target" HEAD
cd "$target"
while IFS= read -r -d '' metadata; do
  path=${metadata%.import}
  case "$path" in
    assets/tiles/stone_walls.png) source_file=$scratch/5376.png ;;
    assets/tiles/*.png|assets/tiles_decoration/*.png) source_file=$scratch/2048.png ;;
    *.png) source_file=$scratch/128.png ;;
    *.ttf|*.otf) source_file=$font ;;
    *.wav|*.ogg) source_file=$scratch/silent.${path##*.} ;;
    *) continue ;;
  esac
  if [[ ! -e $path && ! -L $path ]]; then cp -- "$source_file" "$path"; fi
done < <(git ls-files -z 'assets/*.import')
set -o noclobber
printf 'key,value\nsocket.server_key,offline\nice.username,offline\nice.credential,offline\n' > assets/secrets/secrets.csv
printf 'word\nSYNTHETICBADWORD\n' > assets/secrets/badwords.csv
printf 'keys,en,zh,it\nPILOT,demo,demo,demo\n' > assets/texts/texts.csv
echo "Run the replay from $target. Keep this checkout for subsequent replay of the same asset digest."
