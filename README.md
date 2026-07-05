# Microsoft Mail Reader

## Disclaimer

独立第三方工具，与 Microsoft 无隶属、授权或背书关系。

Microsoft Mail Reader is a local-only mailbox reader. The native macOS app supports Microsoft Graph and IMAP read modes; the Python CLI and optional local web UI continue to use Microsoft Graph.

The app only reads mail. It does not send mail, delete messages, or mark messages as read.

## Features

- Native macOS SwiftUI app window.
- Native app account profiles for switching between multiple Microsoft accounts.
- Native app read modes: Microsoft Graph or IMAP over SSL/TLS with OAuth2 or password authentication.
- Python CLI for scripted reads.
- Optional local web UI bound to `127.0.0.1`.
- Reads inbox or another Graph mail folder.
- Reads inbox or another IMAP mail folder.
- Supports unread-only reads, body previews, full text body reads, pagination, and JSON output.
- Stores refresh token cache locally with `0600` permissions.

## Requirements

Native macOS app:

- macOS with Xcode command line tools.
- `swiftc` available through `xcrun`.

Python CLI / local web UI:

- Python 3.11 or newer.
- No third-party Python runtime dependencies.

Microsoft Graph setup:

- A Microsoft Entra / Azure app client id.
- A refresh token already authorized for delegated Microsoft Graph `Mail.Read`.

IMAP setup:

- Email address.
- For Microsoft mailboxes: client id plus a refresh token authorized for delegated `https://outlook.office.com/IMAP.AccessAsUser.All` access.
- For servers that still allow password authentication: mailbox password or app-specific password.
- IMAP server and port. Outlook.com uses `outlook.office365.com` on port `993` with SSL/TLS and requires OAuth2/Modern Auth.

## Configuration

Copy the template:

```bash
cp .env.example .env
chmod 600 .env
```

Edit `.env`:

- `MS_CLIENT_ID`: Microsoft Entra / Azure app client id.
- `MS_REFRESH_TOKEN`: refresh token with delegated `Mail.Read` consent.
- `MS_TENANT`: usually `common`; personal-only accounts may use `consumers`.
- `MS_SCOPE`: default is `https://graph.microsoft.com/Mail.Read`.
- `MS_CLIENT_SECRET`: optional; only needed for confidential web apps.

Do not commit `.env` or `.ms-mail-token-cache.json`.

## Native macOS App

Build and install:

```bash
./build_macos_app.sh
```

Build without installing to `/Applications`:

```bash
INSTALL_APP=0 ./build_macos_app.sh
```

Generated app:

```text
dist-native/Microsoft Mail Reader.app
```

Installed app:

```text
/Applications/Microsoft Mail Reader.app
```

The native app stores its config and token cache in:

```text
~/Library/Application Support/Microsoft Mail Reader/.env
~/Library/Application Support/Microsoft Mail Reader/.mail-accounts.json
~/Library/Application Support/Microsoft Mail Reader/.ms-mail-token-cache.json
```

Launch the installed app:

```bash
open "/Applications/Microsoft Mail Reader.app"
```

## Python CLI

Read recent inbox messages:

```bash
python3 ms_graph_mail_reader.py --top 10
```

Read unread messages:

```bash
python3 ms_graph_mail_reader.py --unread-only --top 20
```

Include body text:

```bash
python3 ms_graph_mail_reader.py --include-body --top 5
```

Output raw JSON:

```bash
python3 ms_graph_mail_reader.py --json --top 10
```

## Optional Local Web UI

Start the local web UI:

```bash
python3 ms_graph_mail_gui.py --open
```

By default it listens only on `127.0.0.1` and protects `/api/*` endpoints with a random session token generated at startup. Refresh tokens are read by the local backend and are not exposed to the browser page.

## Security Notes

- Never share refresh tokens, access tokens, `.env`, or `.ms-mail-token-cache.json`.
- Never share `.mail-accounts.json`; it can contain multiple saved refresh tokens and IMAP passwords.
- Microsoft may return a rotated refresh token. This project caches it locally in `.ms-mail-token-cache.json` with `0600` permissions.
- Graph mode requests delegated Graph read access. IMAP OAuth2 exchanges the saved refresh token for an access token and authenticates with SASL XOAUTH2; password mode sends the configured password only to the selected IMAP server over SSL/TLS.
- The native app is ad-hoc signed for local use. Public distribution to other Macs requires Developer ID signing, notarization, and stapling.

## Development

Run syntax checks:

```bash
python3 -m py_compile ms_graph_mail_reader.py ms_graph_mail_gui.py
```

Build the native app:

```bash
INSTALL_APP=0 ./build_macos_app.sh
```

## License

MIT
