# Changelog

## Unreleased

- Added an explicit local account rename action with a native text-entry dialog.
- Added safe automatic Graph/IMAP selection, last-success reuse, permission-only fallback, and Advanced Settings overrides.
- Fixed first-load IMAP failures by retrying one transient cold-connection error without retrying rejected credentials.
- Added native inbox refresh on launch, foreground activation, and every 60 seconds while active.
- Fixed the native dashboard layout so empty and loading states fill expanded windows.
- Differentiated the sidebar's initial read action from the dashboard's lightweight refresh action.
- Refined the native interface with compact materials, clearer hierarchy, flatter message rows, polished empty states, and adaptive email reading colors.
- Added native macOS SwiftUI app packaging.
- Added Python CLI and optional local web UI documentation.
- Added open-source project metadata and security guidance.
