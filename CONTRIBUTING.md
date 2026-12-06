# Contributing

PaglaDISPLAY is a native macOS Swift 6 app. Keep changes small, use public Apple frameworks, and preserve a working display or safe fallback during layout previews.

## Before opening a pull request

- Build and run the app with Xcode 16+ on macOS 14 or later.
- Run the unit test suite:
  ```sh
  xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test
  ```
- Add or update mocked unit tests in `Tests/` for display topology, mode validation, geometry math, persistence bounds/symlink checks, and transaction recovery.
- Follow [PaglaDESIGN v2.2.1](https://github.com/paglaai/PaglaDESIGN/tree/v2.2.1) tokens and the `PaglaDISPLAY` naming convention.
- Describe live hardware verification separately from mocked unit tests.

## Privacy & security hygiene

- Do **not** attach diagnostic exports (`*-diagnostics.txt`), account names, display serial numbers, private/Tailscale IPs, or local machine screenshots to issues or pull requests.
- Report security issues privately per [SECURITY.md](./SECURITY.md).
