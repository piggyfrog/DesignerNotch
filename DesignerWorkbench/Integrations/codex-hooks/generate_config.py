#!/usr/bin/env python3
"""Print a configuration suggestion; never edits existing Codex settings."""
import argparse
import json
from pathlib import Path
import shlex
from report_event import ALLOWED

parser = argparse.ArgumentParser()
parser.add_argument("--data-root", required=True)
args = parser.parse_args()
script = Path(__file__).with_name("report_event.py").resolve()
command = "/usr/bin/python3 " + shlex.quote(str(script)) + " --data-root " + shlex.quote(str(Path(args.data_root).resolve()))
print(json.dumps({"hooks": {event: [{"hooks": [{"type": "command", "command": command, "timeout": 3}]}] for event in sorted(ALLOWED)}}, indent=2))
