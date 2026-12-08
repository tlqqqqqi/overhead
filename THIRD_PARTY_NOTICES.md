# Third-party notices

Overhead is licensed under the GNU General Public License, version 3 (see `LICENSE`). The parts
listed here come from others and keep their own terms.

## Bundled code

### mediaremote-adapter

- Upstream: https://github.com/ungive/mediaremote-adapter, tag v0.9.1
- Files: `Overhead/Modules/Music/Adapter/mediaremote-adapter.pl` (the upstream script, unchanged)
  and `Overhead/Modules/Music/Adapter/mediaremote-adapter-lib.b64` (the upstream library built
  for arm64, ad-hoc signed and base64-encoded; see the folder's `README.md` for the rebuild).
- License: BSD 3-Clause, the full text in
  `Overhead/Modules/Music/Adapter/LICENSE-mediaremote-adapter.txt`, which ships inside the app's
  resources.

```
BSD 3-Clause License

Copyright (c) 2025, Jonas van den Berg and contributors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Logos and trademarks

These pictures identify the services Overhead works with. They are trademarks of their owners,
are not covered by the GPL, and their use implies no endorsement.

| File | Mark | Owner |
|---|---|---|
| `Overhead/Modules/Agents/AgentLogos.xcassets/AgentLogoClaude.imageset/claude.png` | Claude | Anthropic, PBC |
| `Overhead/Modules/Agents/AgentLogos.xcassets/AgentLogoOpenAI.imageset/openai.png` | OpenAI | OpenAI |
| `Overhead/Modules/Music/MusicIcons.xcassets/MusicYouTube.imageset/youtube.png` | YouTube | Google LLC |
| `Overhead/Modules/Music/MusicIcons.xcassets/MusicYandex.imageset/yandex-music.png` | Yandex Music | Yandex |

Names of other apps and services in the code and docs (Spotify, Apple Music, NotchNook,
iStat Menus, Pinterest, Instagram, TikTok and others) belong to their owners.

## Tools used but not bundled

Overhead runs these when the user has installed them (for example with Homebrew); none of their
code is part of this repository or the app:

- yt-dlp (https://github.com/yt-dlp/yt-dlp), The Unlicense - video, music and transcript downloads.
- FFmpeg (https://ffmpeg.org), LGPL 2.1 or later / GPL 2 or later depending on the build - video
  and audio conversion.
