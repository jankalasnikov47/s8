# Security Policy

## Security model

S8 is designed around **official tool surfaces only**:

- **No secret handling:** S8 never reads the macOS Keychain, never extracts or copies OAuth tokens, never reads Codex's `auth.json`, never proxies API traffic, and makes no direct HTTP requests to Anthropic, OpenAI or Google. The Antigravity CLI's sign-in (a Keychain item) is never read, copied or swapped either.
- **Per-account isolation:** Each Claude and ChatGPT subscription signs in inside its own official `CLAUDE_CONFIG_DIR` or `CODEX_HOME` directory using the unmodified `claude` or `codex` CLI. The Antigravity CLI keeps one sign-in for the whole Mac, so its accounts are not isolated: S8 asks the official `agy login --status` who is signed in, reads that account's quota with `agy usage --json`, and switches only by running the official `agy logout` and `agy login`, where the user picks the Google account in the browser.
- **Plain local state:** `~/.config/csub/` stores only account names, directory paths, usage percentages, rules, pins, and session PIDs.
- **Private handoff notes:** Handoff notes and draft files are stored in `~/.config/csub/handoffs/` with mode `0700` / `0600` and pass through secret redaction before writing.

## Reporting a vulnerability

Please do **not** open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately via GitHub Security Advisories:

- https://github.com/jankalasnikov47/s8/security/advisories/new

Include:

- A clear description of the issue and potential impact
- Steps to reproduce (or a minimal proof of concept)
- macOS, Swift, Claude Code, or Codex versions if relevant

You can expect an acknowledgment within a few days and coordinated disclosure once a fix is ready.
