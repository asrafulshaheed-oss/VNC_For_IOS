#!/usr/bin/env python3
"""One-shot (re-runnable): strip personal host/session identifiers from text files.

Kept in the repo so the redaction is auditable and can be re-run after a
merge reintroduces them. From the project root:  python3 -I Work/redact_secrets.py
"""
import re
import sys
from pathlib import Path

# Any personal Tailscale hostname -> neutral placeholder (idempotent).
HOST = re.compile(r"\b[a-z0-9][a-z0-9-]{0,62}\.ts\.net\b")
HOST_REPL = "YOUR-CONTROLLER-HOST.ts.net"
SESSION_URL = re.compile(r"app\.revyl\.ai/sessions/[0-9a-fA-F-]{36}")
SESSION_REPL = "app.revyl.ai/sessions/<session-id>"
# Revyl session UUIDs (all expired). Build-version ids are deliberately
# kept: they are opaque and needed to reproduce the install commands.
SESSION_PREFIXES = (
    "ca44dd95", "0b1daf23", "86bffb34",
    "3aad8f1f", "fd8cb4f4", "1cb93406",
)
EXTS = {".md", ".txt", ".py", ".sh", ".json", ".log", ".out", ".plist"}
SKIP_PARTS = {"Parental_Control", "NEED_help", "toolchain", "__pycache__", ".git"}


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    self_path = Path(__file__).resolve()
    changed = []
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix not in EXTS:
            continue
        if path.resolve() == self_path:
            continue
        if any(part in SKIP_PARTS for part in path.parts):
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (UnicodeDecodeError, OSError):
            continue
        new = HOST.sub(HOST_REPL, text)
        new = SESSION_URL.sub(SESSION_REPL, new)
        for prefix in SESSION_PREFIXES:
            new = re.sub(prefix + r"[0-9a-f-]*", "<session-id>", new)
        if new != text:
            path.write_text(new, encoding="utf-8")
            changed.append(str(path.relative_to(root)))
    print("redacted %d file(s):" % len(changed))
    for name in changed:
        print(" ", name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
