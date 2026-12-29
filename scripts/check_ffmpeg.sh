#!/usr/bin/env bash
#
# check_ffmpeg.sh <folder> — verify that the ffmpeg & ffprobe in <folder> are fit to
# ship: present, Apple silicon, self-contained, LGPL, and able to do what the app needs.
# Used on the Vendor folder before a release build and on the exported .app after it.
#
set -euo pipefail
DIR="${1:?Usage: check_ffmpeg.sh <folder containing ffmpeg and ffprobe>}"
fail() { echo "❌ $1" >&2; exit 1; }

for t in ffmpeg ffprobe; do
  B="$DIR/$t"
  [[ -x "$B" ]] || fail "$t is missing from $DIR. Run scripts/build_ffmpeg.sh first."
  lipo -archs "$B" | grep -qw arm64 || fail "$t is not an Apple silicon binary."
  # Anything outside the system folders would be missing on a customer's Mac.
  EXTRA="$(otool -L "$B" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' || true)"
  [[ -z "$EXTRA" ]] || fail "$t depends on libraries macOS doesn't include: $EXTRA"
  "$B" -hide_banner -version >/dev/null 2>&1 || fail "$t doesn't run."
done

F="$DIR/ffmpeg"
CONF="$("$F" -hide_banner -buildconf)"
grep -qE -- '--enable-(gpl|nonfree)' <<< "$CONF" && fail "ffmpeg is a GPL/nonfree build; MP4tools+ ships an LGPL one."
ENC="$("$F" -hide_banner -encoders 2>/dev/null)"
for e in h264_videotoolbox hevc_videotoolbox aac ac3 mov_text; do
  grep -qE "^ [A-Z.]+ $e " <<< "$ENC" || fail "ffmpeg lacks the $e encoder."
done
DEC="$("$F" -hide_banner -decoders 2>/dev/null)"
for d in h264 hevc vp9 libdav1d; do
  grep -qE "^ [A-Z.]+ $d " <<< "$DEC" || fail "ffmpeg lacks the $d decoder."
done
FILT="$("$F" -hide_banner -filters 2>/dev/null)"
for f in scale subtitles; do
  grep -qE "^ [A-Z.|]+ +$f " <<< "$FILT" || fail "ffmpeg lacks the $f filter."
done
echo "✅ ffmpeg check passed: $("$F" -version | head -1 | cut -d' ' -f1-3), LGPL, self-contained"
