#!/usr/bin/env python3
"""Optional local Codex hook. Retains only event + IDs + receipt time; never reads transcripts.
This file is NOT installed or activated by building/running Designer Notch.
"""
import argparse
import hashlib
import fcntl
import stat
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import time

ALLOWED = {
    "SessionStart", "UserPromptSubmit", "PreModelRequest", "PreToolUse", "PostToolUse",
    "PermissionRequest", "Stop", "Interrupt", "SessionEnd",
}
ID = re.compile(r"^[A-Za-z0-9_-]{1,160}$")

def publish(payload, root):
    event = payload.get("hook_event_name")
    session = payload.get("session_id")
    turn = payload.get("turn_id")
    if event not in ALLOWED or not isinstance(session, str) or not ID.fullmatch(session):
        return None
    if turn is not None and (not isinstance(turn, str) or not ID.fullmatch(turn)):
        return None
    inbox = Path(root) / "CodexEvents"
    if inbox.is_symlink():
        return None
    inbox.mkdir(mode=0o700, parents=True, exist_ok=True)
    # One latest snapshot per session matches the UI semantics and bounds file growth across turns.
    key = hashlib.sha256(session.encode()).hexdigest()
    destination = inbox / (key + ".json")
    lock_path = inbox / ("." + key + ".lock")
    lock_fd = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK, 0o600)
    try:
        lock_info = os.fstat(lock_fd)
        if not stat.S_ISREG(lock_info.st_mode) or lock_info.st_nlink != 1:
            return None
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        record = {"schema": 1, "source": "codex-hook", "sessionID": session,
                  "turnID": turn, "event": event, "receivedAt": time.time()}
        # Whitelist only: prompts, tool input/output, transcript_path and cwd are discarded.
        fd, temporary = tempfile.mkstemp(prefix=".event-", dir=inbox)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as stream:
                json.dump(record, stream, separators=(",", ":"))
                stream.flush()
                os.fsync(stream.fileno())
            os.replace(temporary, destination)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
    finally:
        os.close(lock_fd)
    return destination

def main():
    parser = argparse.ArgumentParser(exit_on_error=False, add_help=False)
    parser.add_argument("--data-root")
    try:
        args, _ = parser.parse_known_args()
        if not args.data_root:
            print("{}")
            return
        raw = sys.stdin.buffer.read(1_048_577)
        if len(raw) > 1_048_576:
            while sys.stdin.buffer.read(65536):
                pass
        else:
            payload = json.loads(raw)
            if isinstance(payload, dict):
                publish(payload, args.data_root)
    except Exception:
        # Status reporting must never block the real task or disclose input in an error log.
        pass
    print("{}")

if __name__ == "__main__":
    main()
