# Contributing to S8

Thank you for your interest in contributing to S8!

## Ground rules

S8 strictly uses **official Claude Code and Codex surfaces only**:

- No macOS Keychain access, OAuth token extraction, or reading/copying Codex `auth.json`.
- No traffic proxying or calling private/undocumented Anthropic or OpenAI endpoints.
- No automating or bypassing login screens or rate limits.

Pull requests that violate these boundaries will not be accepted.

## Requirements

- macOS 26 or newer
- Swift 6.2 / Xcode 26 Command Line Tools (full Xcode 26 for compiling `Resources/AppIcon.icon`)

## Build & test

```sh
swift build
swift test
./scripts/build-app.sh
```

Always test against a fixture home directory (`CSUB_HOME`) rather than your live accounts:

```sh
python3 scripts/make-fixture-home.py /tmp/csub-fixture connected 1
CSUB_HOME=/tmp/csub-fixture "$(swift build --show-bin-path)/csub" status
```

## Optional pre-commit hygiene hook

Enable the bundled pre-commit hook to guard against accidentally committing private keys, API tokens, or hardcoded local `/Users/<name>` paths:

```sh
git config core.hooksPath .githooks
```

## Submitting a pull request

1. Keep changes focused and small.
2. Run `swift build` and `swift test` with zero warnings and zero failures.
3. Add or update unit tests in `Tests/CSubCoreTests/` for behavior changes in `CSubCore`.
4. Never include personal account names, emails, or machine-specific paths in code, comments, tests, or screenshots.
