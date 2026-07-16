# Security Policy

## Supported Scope

This project is a local-only mail reader. The native app supports Microsoft Graph and IMAP read modes; the Python CLI and optional local web UI use Microsoft Graph. It should not be deployed as a public web service without additional authentication, authorization, logging, and secret-management review.

## Reporting a Vulnerability

Please do not open public issues containing refresh tokens, access tokens, client secrets, mailbox contents, or private tenant details.

For private reports, contact the repository owner through GitHub.

## Sensitive Files

Do not commit:

- `.env`
- `.mail-accounts.json`
- `.mail-account-credentials.json`
- `.credential-storage-mode`
- `.ms-mail-token-cache.json`
- access tokens
- refresh tokens
- IMAP passwords or app-specific passwords
- client secrets
- mailbox exports containing private data

## Security Model

- The native app stores config under `~/Library/Application Support/Microsoft Mail Reader/`.
- Native multi-account metadata is stored in `.mail-accounts.json` without passwords, Client Secrets, or Refresh Tokens.
- Native credentials default to `.mail-account-credentials.json` with `0600` permissions. macOS Keychain is an explicit global option in Account Manager; it stores all accounts in one app-owned bundle, and switching verifies the complete target before clearing the old storage. Short-lived OAuth access tokens are not persisted.
- The Python scripts read config from `.env` by default.
- The optional web UI binds only to `127.0.0.1`.
- The project does not send mail, delete mail, or mark mail as read.
- IMAP OAuth2 credentials are sent only to Microsoft identity and the configured IMAP server. Password mode should be used only with a trusted server that explicitly supports password or app-password authentication.
- Native Microsoft sign-in uses the OAuth 2.0 device authorization flow. The app accepts only HTTPS verification URLs on `microsoft.com` subdomains, keeps device codes and access tokens in memory, and persists only the refresh token needed for later read-only access.
- Reauthorization may use the system browser or a selected Cloak Picker isolated account. The app enumerates only direct, non-symlinked active account directories with valid names, invokes the existing NoTrace launcher with an argument array, and passes only the validated Microsoft verification URL. Access tokens, Refresh Tokens, login codes, mailbox passwords, and Client Secrets are never passed as browser arguments.
- Password authentication is rejected locally for Outlook/Microsoft 365 IMAP hosts before a password can be sent. After a successful Microsoft Graph sign-in, any saved IMAP password for that account is removed.
