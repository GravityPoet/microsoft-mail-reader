# Contributing

## Local Checks

Run Python syntax checks:

```bash
python3 -m py_compile ms_graph_mail_reader.py ms_graph_mail_gui.py
```

Run native routing tests:

```bash
xcrun swiftc -D MAIL_READER_LOGIC_TESTS -parse-as-library NativeMailReaderApp.swift NativeMailReaderLogicTests.swift -o /tmp/microsoft-mail-reader-logic-tests
/tmp/microsoft-mail-reader-logic-tests
```

Build the native macOS app without installing it:

```bash
INSTALL_APP=0 ./build_macos_app.sh
```

## Pull Requests

- Keep refresh tokens, access tokens, client secrets, and mailbox data out of commits.
- Keep UI changes focused and include screenshots when possible.
- Keep Microsoft Graph permissions limited to read-only mail access unless the change explicitly requires otherwise.
