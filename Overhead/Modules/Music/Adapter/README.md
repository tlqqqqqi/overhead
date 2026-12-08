# mediaremote-adapter (vendored)

Upstream: https://github.com/ungive/mediaremote-adapter, tag v0.9.1, BSD-3-Clause
(`LICENSE-mediaremote-adapter.txt`, shipped in the app's resources).

- `mediaremote-adapter.pl` - the upstream script, unchanged.
- `mediaremote-adapter-lib.b64` - the upstream library (`src/adapter`, `src/private`,
  `src/utility`), built for arm64 with clang and ad-hoc signed, then base64-encoded. It is
  stored as text because a Mach-O file or a `.framework` inside a buildable folder gets linked
  into the app by Xcode instead of copied. `AdapterInstaller` decodes it at launch into
  `Application Support/Overhead/MediaRemoteAdapter/<version>/MediaRemoteAdapter.framework/`.

Rebuild (from a checkout of the tag):

    clang -dynamiclib -arch arm64 -fobjc-arc -fvisibility=default -mmacosx-version-min=13.0 \
      -Iinclude -Isrc src/adapter/*.m src/private/*.m src/utility/*.m \
      -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
      -o MediaRemoteAdapter
    codesign --force --sign - MediaRemoteAdapter
    base64 -i MediaRemoteAdapter -o mediaremote-adapter-lib.b64

Checked on macOS 27.0: the script's `test` command exits 0 and `get` returns the
playing track.
