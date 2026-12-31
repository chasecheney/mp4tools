# Third-Party Licenses & Attribution

MP4tools+ 1.1 includes the third-party software listed here. Each component keeps its own
license; MP4tools+ itself is copyright © 2026 ChaseCheney LLC.

---

## FFmpeg (ffmpeg, ffprobe)

MP4tools+ uses FFmpeg (https://ffmpeg.org) to inspect and process media.

MP4tools+ bundles an **LGPL v2.1-or-later** build of FFmpeg 9.1 (no GPL or nonfree parts).
It runs as separate programs, `Contents/Helpers/ffmpeg` and `ffprobe`, which you may
replace with your own builds. It includes these libraries for subtitle rendering and AV1 decoding:

| Component | Version | License | Source |
| --- | --- | --- | --- |
| FFmpeg | 9.1 | LGPL v2.1+ | https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz |
| libass | 0.17.5 | ISC | https://github.com/libass/libass/releases/tag/0.17.5 |
| FreeType | 2.15.0 | FreeType License | https://download.savannah.gnu.org/releases/freetype/ |
| FriBidi | 1.0.18 | LGPL v2.1+ | https://github.com/fribidi/fribidi/releases/tag/v1.0.18 |
| dav1d | 1.6.0 | BSD 2-Clause | https://downloads.videolan.org/pub/videolan/dav1d/1.6.0/ |
| HarfBuzz | 15.2.0 | MIT | https://github.com/harfbuzz/harfbuzz/releases/tag/15.2.0 |

The sources are unmodified. The build script is
https://github.com/chasecheney/mp4tools/blob/main/scripts/build_ffmpeg.sh and the full
license texts are in the app at `Contents/Resources/licenses`.

Portions of this software are copyright © The FreeType Project (https://freetype.org). All rights reserved.

> This software uses libraries from the FFmpeg project under the LGPLv2.1.
> FFmpeg is a trademark of Fabrice Bellard, originator of the FFmpeg project.

---

## VLCKit / libVLC

MP4tools+ uses VLCKit (https://code.videolan.org/videolan/VLCKit) to preview MKV, AVI, WEBM
and other formats that macOS can't play.

> This software uses VLCKit and libVLC from the VideoLAN project under the LGPLv2.1.

| Component | Version | License | Source |
| --- | --- | --- | --- |
| VLCKit | 3.6.0 | LGPL v2.1+ | https://code.videolan.org/videolan/VLCKit/-/tree/3.6.0 |
| libVLC | 3.0.21 (commit dd8bfdba, plus the patches in VLCKit 3.6.0) | LGPL v2.1+ | https://code.videolan.org/videolan/vlc/-/commit/dd8bfdba |
| vlckit-spm (Swift package that delivers VLCKit) | 3.6.0 | LGPL v2.1 | https://github.com/tylerjonesio/vlckit-spm/tree/3.6.0 |

It is VideoLAN's own build, unmodified. The VLCKit source includes the scripts and patches
that build libVLC and download the libraries it uses. VLCKit is a separate dynamic framework,
`Contents/Frameworks/VLCKit.framework`, which you may replace with your own build (then
re-sign the app).

VLC and VideoLAN are trademarks of the VideoLAN non-profit organization.

---

## License text

FFmpeg, FriBidi, VLCKit and libVLC are covered by the GNU Lesser General Public License,
version 2.1. The full text is in the disk image as `LGPL-2.1.txt`, in the app at
`Contents/Resources/licenses/FFmpeg-LGPLv2.1.txt`, and at
https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html. You may modify these libraries for
your own use and reverse engineer MP4tools+ to debug such modifications.
