# Changelog

## Unreleased

- Committed the credential storage mode file before clearing the source vault, so an interruption during a Keychain/local-file switch can only leave a stale duplicate instead of a mode file pointing at an already-emptied vault.
- Wrote the local credential file through a `0600` temporary file and an atomic replace, removing the brief default-permission window that the previous write-then-chmod sequence reopened on every credential save and token rotation.
- Kept **Advanced Settings → First authorization opening method** authoritative for the sidebar's first interactive sign-in, and added a **改用系统默认浏览器完成本次授权** action to the Cloak account selector, so a machine without Cloak Picker installed is never blocked from authorizing.
- Ran the native logic test suite in CI ahead of the app build.
- Added a **Copy Email** action beside **Copy Verification Code** in both Microsoft device-sign-in surfaces, with explicit clipboard feedback and guarded cleanup that never clears unrelated clipboard contents.
- Made mailbox loading fully user-initiated: launch, foreground activation, the former 60-second timer, and account switching no longer start a read; explicit read, refresh, validation, batch-read, and smart-paste actions remain available.
- Allowed pasted `Mail.Read`-only refresh tokens to stay on Graph without weakening account binding: message requests now target the normalized `/users/{userPrincipalName}/mailFolders/...` path, so Microsoft authorizes the exact pasted mailbox and no separate `User.Read` profile call is required.
- Fixed one-click credential paste for IMAP-scoped Microsoft refresh tokens by treating Graph HTTP 403 responses as a protocol permission mismatch and automatically retrying through IMAP; Graph refreshes without an email target still request the `User.Read` scope required by the `/me` identity check.
- Added a main-sidebar **Paste full credential and read** action with `⌘⇧V`: it recognizes one four-part clipboard record, validates the Microsoft identity and mailbox read in memory, then atomically creates or updates the local account only after success.
- Accepted the common eight-hyphen separator after the email field during four-part credential import, and changed stale authorization health so a newly entered or replaced Refresh Token is validated before interactive sign-in is requested.
- Routed first-time and missing-token Microsoft authorization through the same Cloak Picker account selector as reauthorization, and explicitly launched the selected isolated Cloak profile instead of falling back to the last-used browser.
- Made missing Refresh Tokens an explicit “needs authorization” state, kept Graph authentication visibly fixed to OAuth2, showed the mailbox identity and authorization status consistently, and changed the primary action to “Authorize Microsoft” when interaction is required.
- Bound every asynchronous single-account read and validation to its originating account and operation, canceling stale work on account switches and rejecting late results before they can overwrite another account's email, token, health, or message cache.
- Verify the signed-in Microsoft `/me` identity before every Graph mailbox read, including batch operations, so a previously misbound token cannot display another mailbox under the selected local account.
- Bound every interactive Microsoft authorization to the selected local account, verified the signed-in `/me` identity before storing tokens, preferred the intended account when opening Cloak Picker, and persisted account selection immediately so relaunches cannot jump back to another mailbox.
- Tightened the reauthorization split control so the Cloak Picker primary action and system-browser fallback no longer render as a stretched empty menu.
- Replaced bare Chromium reauthorization with a searchable Cloak Picker account selector; the primary reauthorization button now opens that selector directly, while the system browser remains only in the fallback menu.
- Made the `0600` local credential file the default and added one global opt-in macOS Keychain switch that transactionally migrates every account into one Keychain bundle.
- Raised the bounded account batch concurrency from three to five while preserving per-account failure isolation and retry handling.
- Fixed the account manager's oversized empty footer area on large windows and kept the Microsoft device code visible in a compact nonactivating floating panel above the browser.
- Signed installed local builds with a stable identity so Keychain access survives later binary updates.
- Fixed reauthorization clicks being swallowed while another read was active, added immediate one-click progress feedback, and made the copied Microsoft device code prominent with direct paste instructions.
- Added one-click Microsoft reauthorization for expired accounts, actionable batch failure summaries, and synchronized account health after single-account reads.
- Fixed Save and validate so a successful validation immediately loads and displays the mailbox, including after first-time Microsoft web authorization.
- Added built-in Microsoft device-code OAuth sign-in, conditionally started by Save and validate only when a refresh token is unavailable, with browser launch, copied login code, cancellation, timeout handling, and automatic local refresh-token storage.
- Blocked Outlook/Microsoft 365 IMAP password authentication before network access and replaced the misleading password form with a compact contextual warning.
- Clear a saved IMAP password after successful Microsoft Graph authorization and reuse an existing app Client ID when adding another account.
- Added an explicit local account rename action with a native text-entry dialog.
- Added safe automatic Graph/IMAP selection, last-success reuse, permission-only fallback, and Advanced Settings overrides.
- Fixed first-load IMAP failures by retrying one transient cold-connection error without retrying rejected credentials.
- Fixed the native dashboard layout so empty and loading states fill expanded windows.
- Differentiated the sidebar's initial read action from the dashboard's lightweight refresh action.
- Refined the native interface with compact materials, clearer hierarchy, flatter message rows, polished empty states, and adaptive email reading colors.
- Added native macOS SwiftUI app packaging.
- Added Python CLI and optional local web UI documentation.
- Added open-source project metadata and security guidance.
