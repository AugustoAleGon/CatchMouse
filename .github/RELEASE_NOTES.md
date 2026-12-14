Install CatchMouse on **Intel and Apple Silicon Macs running macOS 12 Monterey or later** from Terminal (no repository checkout, Xcode, or developer tools needed):

```sh
curl -fsSL https://raw.githubusercontent.com/AugustoAleGon/CatchMouse/main/scripts/install.sh | sh
```

The script downloads **CatchMouse-universal.zip** and **SHA256SUMS.txt**, verifies
the SHA-256 checksum and code signature, quits any running CatchMouse, installs
`CatchMouse.app` to `/Applications`, and opens it.

To install to `~/Applications` instead:

```sh
curl -fsSL https://raw.githubusercontent.com/AugustoAleGon/CatchMouse/main/scripts/install.sh | sh -s -- --dir "$HOME/Applications"
```

**First launch:** this release is ad-hoc signed and **not notarized by Apple**.
If macOS blocks it because the developer cannot be verified, and you trust the
release, choose **Open Anyway** in **System Settings → Privacy & Security**
(on Monterey, **System Preferences → Security & Privacy → General**). See
[Apple's instructions](https://support.apple.com/en-us/102445).

Manual **CatchMouse-universal.zip**, **CatchMouse-universal.dmg**, and
**SHA256SUMS.txt** assets are also attached below.
