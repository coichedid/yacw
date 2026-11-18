# Security and privacy

YACW is read-only and has no telemetry. This document says exactly what it reads, stores and sends.

## Credentials
- The app **never reads browser cookies** and never asks for your password or an API key.
- Source C (optional, off by default) uses a normal login inside the app's own `WKWebView`. The session cookie stays in WebKit's data store for this app. The app does not read, copy, print or save it: usage requests are same-origin `fetch` calls executed inside that WebView.
- The API source (optional, off by default) works the same way for `platform.claude.com`: a separate login in the app's own WebView, requests are same-origin `fetch` calls inside a second hidden WebView, nothing is read or stored from cookies or tokens. The organization id you type is the only identifier the app holds; it is kept in preferences only.
- No token or cookie is written to any file, log or the repository. The debug log records HTTP status codes and key *names* only.

## What the app reads
- Claude Code logs: `~/.claude/projects`, `$CLAUDE_CONFIG_DIR/projects`, and the Claude desktop app's Cowork sandbox logs under `~/Library/Application Support/Claude/local-agent-mode-sessions`. Only token counts, model, timestamps, session id and working directory are used.
- The consumption folder you choose in Settings (optional): files matching the name pattern are read as JSON (agent, model, token counts, dates). The app never writes, moves or deletes anything there.
- Desktop session metadata files (`local_*.json`): only `cliSessionId` and `title` are read; prompts and everything else are ignored.
- `~/Library/Application Support/YACW/state.json`, written by the optional statusLine script.

## What the app writes (all local)
- `~/Library/Application Support/YACW/` (a folder from earlier pre-release builds is migrated into it): `state.json` (rate limits + timestamp), the history database (percentages over time), `debug.log`, `compare.log`.
- `~/Library/Application Support/YACW/api/balance.jsonl` (API source): one line per balance reading (time, amount, currency, tranche grant time and amount, expiry date), kept 90 days. It holds no token, cookie, organization id or tranche id.
- `UserDefaults` for the app: preferences, the two endpoint URLs you paste and the API organization id (personal identifiers, stored only here), and the last known credit balance.
- Optionally `~/.claude/settings.json` if you install the statusLine script yourself (see `scripts/README.md`).

## Network
Only for the sources you turn on, and only over HTTPS: `claude.ai` for source C and `platform.claude.com` for the API source. Each web session accepts only its own host; any other host is rejected. At most one call per 30 s per endpoint; the API source reads every 5 min by default (minimum 1 min). Nothing is sent anywhere else, and with every remote source off the app makes no network request at all.

The endpoints behind both sources are **undocumented** and can change or be restricted without notice; using them may be against the terms that apply to you (see the README disclaimers).

## Reporting a problem
Please use a private GitHub security advisory ("Report a vulnerability" on the Security tab) or contact the maintainer (Clovis Chedid) privately. Do **not** paste cookies, tokens, organization ids, or real API responses into public issues.
