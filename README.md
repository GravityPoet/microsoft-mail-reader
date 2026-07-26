# Microsoft Mail Reader

## Disclaimer

独立第三方工具，与 Microsoft 无隶属、授权或背书关系。

Microsoft Mail Reader is a local-only mailbox reader. The native macOS app automatically selects Microsoft Graph or IMAP and keeps manual overrides in Advanced Settings; the Python CLI and optional local web UI continue to use Microsoft Graph.

The app only reads mail. It does not send mail, delete messages, or mark messages as read. The logic test suite enforces this in CI: IMAP is restricted to a read-only command allowlist, mail bodies are fetched with `BODY.PEEK` so the server never sets `\Seen`, and Graph write methods and send-mail calls are rejected outright.

## Features

- Native macOS SwiftUI app window.
- Searchable, filterable, multi-select account manager for batch validation, batch mail reads, local deletion, and credential export.
- TXT paste/file import with preview for `邮箱----密码----client_id----refresh_token` and the compatible `邮箱--------密码----client_id----refresh_token` variant, including invalid, duplicate, existing, and new-account classification.
- One-click **Paste full credential and read** action in the main sidebar: it recognizes one four-part clipboard record, verifies the Microsoft mailbox identity, loads mail, and only then saves the new or updated local account.
- Native app account profiles for switching between multiple Microsoft accounts. An account is labeled by its mailbox address as soon as one is known; a local rename overrides that and can be reverted to automatic mailbox naming at any time.
- Built-in Microsoft device-code sign-in with an explicit authorization status and one-click copy actions for both the intended mailbox email and verification code; a newly entered or replaced refresh token is validated first, and the primary action becomes **Authorize Microsoft** only when a token is missing or the stored grant is known to require interaction.
- Per-account operation binding and Microsoft `/me` identity verification prevent late requests or misbound tokens from displaying or saving another mailbox under the selected account.
- Reauthorization can open the Microsoft device-login page in the system default browser or a selected Cloak Picker isolated account.
- Automatic native read routing: reuse the last successful mode, fall back only for permission mismatches, and keep Graph/IMAP overrides in Advanced Settings.
- IMAP over SSL/TLS with OAuth2 or password authentication.
- Python CLI for scripted reads.
- Optional local web UI bound to `127.0.0.1`.
- Reads inbox or another Graph mail folder.
- Reads inbox or another IMAP mail folder.
- Supports unread-only reads, body previews, full text body reads, pagination, and JSON output.
- Keeps mailbox reads fully manual: launching the app, returning to the foreground, waiting in the app, and switching accounts never start a network read. Mail is loaded only after an explicit read, refresh, validation, batch-read, or smart-paste action.
- Stores native-app passwords and tokens in a `0600` local file by default; macOS Keychain is an optional global choice. The JSON account file contains metadata only.

## Requirements

Native macOS app:

- macOS with Xcode command line tools.
- `swiftc` available through `xcrun`.
- Optional Cloak integration requires `/Applications/Cloak Picker.app`, the NoTrace repository at `~/Tools/AI-tools/notrace-browser`, and at least one active account under `~/Library/Application Support/NoTrace Browser/Accounts/`.

Python CLI / local web UI:

- Python 3.11 or newer.
- No third-party Python runtime dependencies.

Microsoft Graph setup:

- The bundled Microsoft Entra / Azure public client id, or another compatible app client id entered in Advanced Settings.
- Imported Graph tokens require delegated `Mail.Read`. Interactive sign-in additionally requires `User.Read`; imported `Mail.Read`-only tokens are bound to the pasted mailbox through Graph's `/users/{userPrincipalName}/mailFolders/.../messages` path.
- For personal Outlook.com accounts, the app registration must support personal Microsoft accounts.
- The native app uses an entered refresh token directly. If it is left empty, **Authorize Microsoft** opens the official Microsoft sign-in page and obtains one automatically.

IMAP setup:

- Email address.
- For Microsoft mailboxes: client id plus a refresh token authorized for delegated `https://outlook.office.com/IMAP.AccessAsUser.All` access.
- For non-Microsoft servers that still allow password authentication: mailbox password or app-specific password.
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

Do not commit `.env`, `.ms-mail-token-cache.json`, `.mail-accounts.json`, or `.mail-account-credentials.json`.

## Native macOS App

Build and install:

```bash
./build_macos_app.sh
```

Installed builds use a stable local code-signing identity so the optional
macOS Keychain mode recognizes later updates as the same app. The one-time
migration from an older Keychain-only, ad-hoc-signed build can require macOS
approval while all accounts are moved to the default local file. Set
`MMR_CODESIGN_IDENTITY` only when an explicit alternate code-signing identity
is required.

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

The native app stores account metadata in:

```text
~/Library/Application Support/Microsoft Mail Reader/.mail-accounts.json
```

By default, passwords, Client Secrets, and Refresh Tokens are stored together in:

```text
~/Library/Application Support/Microsoft Mail Reader/.mail-account-credentials.json
```

The credentials file is created with `0600` permissions. Account Manager has one global **Credential storage** switch; choosing **Keychain** migrates every account in one transaction and stores them in one app-owned Keychain bundle, while choosing **Local file** moves them back. Existing Keychain-only installations are migrated once to the default local file and the old per-account Keychain records are removed only after the local copy is verified. Existing plaintext native-app credentials are also migrated; legacy `.env` credential fields are cleared and the legacy token cache is removed only after persistence succeeds.

Launch the installed app:

```bash
open "/Applications/Microsoft Mail Reader.app"
```

The native app defaults to automatic routing. OAuth2 accounts reuse the last successful protocol and switch only when Microsoft reports that the required mail permission is unavailable. Password authentication always uses IMAP. An email address is optional for Graph but required before automatic mode can fall back to IMAP.

To manage accounts in bulk, click **Manage** beside the account picker. Import accepts a TXT file or clipboard text and shows only email addresses and classification results before committing. Batch tasks run with bounded concurrency, keep one account failure from stopping the others, and save rotated Refresh Tokens per account. Credential storage is selected once for all accounts; it is not configured account by account. **Delete local records** never changes server mail or the Microsoft account. **Export credentials** is an explicit plaintext export and writes the selected file with `0600` permissions.

For a single account, copy the complete `邮箱----密码----client_id----refresh_token` line and click **粘贴整串并读取** in the main sidebar (or press `⌘⇧V`). The app keeps the candidate credentials in memory, checks that the Token belongs to the pasted email address, reads the mailbox, and saves the account only after that succeeds. Existing stored credentials remain unchanged if recognition, validation, identity matching, or mail loading fails.

To add a Microsoft account without manually creating a refresh token:

1. Add a new account in the native app and leave authentication on `OAuth2`. The bundled public Client ID is filled automatically; a different compatible Client ID can be entered in **Advanced Settings**.
2. If you use a different app registration, enable **Allow public client flows**, add delegated Microsoft Graph `Mail.Read` and `User.Read` permissions, and replace the Client ID in **Advanced Settings**. Interactive sign-in uses `User.Read` for `/me`; pasted `Mail.Read`-only Refresh Tokens use the normalized email in Graph's mailbox path so Microsoft authorizes that exact mailbox before any mail or token is saved. Refresh tokens carrying only `IMAP.AccessAsUser.All` remain supported through automatic Graph-to-IMAP fallback.
3. Click **Save and validate**. With no refresh token present, the app copies the short login code and opens Microsoft's official device-login page. **Advanced Settings → First authorization opening method** controls this first-login path. In Account Manager, the primary **重新授权** button always opens the searchable Cloak Picker account list first; its adjacent menu keeps the system default browser only as a fallback. If you need a fresh isolated account, click **Open Cloak Picker and create account**, return to Mail Reader, refresh, and select it. The account list also offers **改用系统默认浏览器完成本次授权**, so a machine without Cloak Picker installed can still complete authorization. The authorization page then opens with that account's NoTrace profile, fingerprint, proxy, region, and privacy preflight rather than the ordinary Chromium `Default` profile. If a refresh token is already present, it validates it directly without showing the web sign-in flow. After validation succeeds, the mailbox is loaded and displayed immediately; a second refresh click is not required.
4. Complete sign-in and consent in the browser. The app first verifies the signed-in Microsoft identity against the selected local account, then validates `Mail.Read`, stores the refresh token in the globally selected credential storage, switches the account to Graph, and removes any saved IMAP password for that account. A mismatched browser account is rejected without overwriting any saved token.

The app blocks password authentication before any network request when the IMAP server is an Outlook/Microsoft 365 server. Microsoft disabled Basic Authentication for Outlook.com, so a password that works on the web cannot be used as an IMAP `LOGIN` credential. In this case, **Save and validate** changes the account to OAuth2 and starts web sign-in only if no refresh token is available. Password mode remains available for other IMAP servers that explicitly support it.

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
- The native `.mail-accounts.json` contains account metadata but no passwords, Client Secrets, or Refresh Tokens. Email addresses may still be present, so treat it as private.
- The default `.mail-account-credentials.json` contains plaintext account credentials protected by macOS user permissions (`0600`). Do not share or commit it. Customers who prefer macOS Keychain can select it once in Account Manager for all accounts.
- Explicit credential exports contain plaintext passwords and Refresh Tokens. Store or transmit them only through a trusted channel; exported files are created with `0600` permissions.
- Device login codes and access tokens are kept only in memory. The login code is copied to the clipboard only after the user starts sign-in.
- Browser launch uses only Microsoft's validated HTTPS device-login URL. Cloak launches use an argument array containing only the NoTrace launcher path, the selected local account name, and that URL; no access token, refresh token, login code, or mailbox credential is passed to the browser process.
- Microsoft may return a rotated Refresh Token. The native app replaces the corresponding value in the selected credential storage; it does not write the token to account metadata or logs.
- Graph mode requests delegated Graph read access. IMAP OAuth2 exchanges the saved refresh token for an access token and authenticates with SASL XOAUTH2; password mode sends the configured password only to the selected IMAP server over SSL/TLS.
- Installed local builds use a stable self-signed identity; non-installed development builds are ad-hoc signed. Public distribution to other Macs requires Developer ID signing, notarization, and stapling.

## Development

Run syntax checks:

```bash
python3 -m py_compile ms_graph_mail_reader.py ms_graph_mail_gui.py
```

Run native routing tests:

```bash
xcrun swiftc -D MAIL_READER_LOGIC_TESTS -parse-as-library ./*.swift -o /tmp/microsoft-mail-reader-logic-tests
/tmp/microsoft-mail-reader-logic-tests
```

Build the native app:

```bash
INSTALL_APP=0 ./build_macos_app.sh
```

## License

MIT
