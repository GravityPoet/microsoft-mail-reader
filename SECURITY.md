# Security Policy

## Supported Scope

This project is a local-only Microsoft Graph mail reader. It should not be deployed as a public web service without additional authentication, authorization, logging, and secret-management review.

## Reporting a Vulnerability

Please do not open public issues containing refresh tokens, access tokens, client secrets, mailbox contents, or private tenant details.

For private reports, contact the repository owner through GitHub.

## Sensitive Files

Do not commit:

- `.env`
- `.ms-mail-token-cache.json`
- access tokens
- refresh tokens
- client secrets
- mailbox exports containing private data

## Security Model

- The native app stores config under `~/Library/Application Support/Microsoft Mail Reader/`.
- The Python scripts read config from `.env` by default.
- The optional web UI binds only to `127.0.0.1`.
- The project does not send mail, delete mail, or mark mail as read.
