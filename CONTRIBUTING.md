# Contributing

PaglaDISPLAY is a native macOS Swift 6 app. Keep changes small, use public Apple frameworks, and preserve a working display during layout previews.

## Before opening a pull request

- Build and run the app with Xcode on macOS 14 or later.
- Run `xcodebuild -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' build test`.
- Add or update mocked tests for display topology, mode validation, and transaction recovery.
- Do not attach logs or screenshots containing account names, display serials, or other local machine details.
- Describe hardware tests separately from mocked or build verification.

Please do not include personal machine profiles, diagnostic exports, or locally generated account data in a change.
