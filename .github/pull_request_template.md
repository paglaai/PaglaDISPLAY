## Summary

<!-- Describe what changed and why. Keep changes small and focused. -->

## Verification

- [ ] Built and ran `PaglaDISPLAY` locally on macOS 14+
- [ ] Ran `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test` and all tests pass
- [ ] Hardware behavior checked separately from mocked unit tests (note below if mocked-only)

## Safety & Design Checklist

- [ ] Uses public Apple frameworks only (no private display APIs)
- [ ] Preserves a working display / safe fallback during previews
- [ ] Bounded file reads, symlink checks, and schema validation preserved for persisted JSON
- [ ] Follows PaglaDESIGN v2.2.1 tokens and Sovereign Naming Law (`PaglaDISPLAY`)
- [ ] Zero account names, serial numbers, private IPs, or `*-diagnostics.txt` exports included
