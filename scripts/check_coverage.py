#!/usr/bin/env python3
import json
import pathlib
import sys

payload = json.loads(pathlib.Path(sys.argv[1]).read_text())
data = payload["data"][0]
overall = float(data["totals"]["lines"]["percent"])
if overall < 60.0:
    raise SystemExit(f"overall line coverage {overall:.2f}% is below 60%")

# Check each implementation independently. A small fully covered policy must
# never mask a drop in the services that enforce it.
thresholds = {
    "ProductPolicies.swift": 80,
    "ClipboardSecurity.swift": 80,
    "FinderActionRequest.swift": 80,
    "ProfileStore.swift": 65,
    "SoftDisconnectController.swift": 50,
    "RecoveryManager.swift": 55,
    "AutomationController.swift": 35,
    "DDCController.swift": 30,
    "ClipboardHistoryStore.swift": 80,
    "ClipboardCrypto.swift": 35,
    "ClipboardHistoryController.swift": 50,
    "ContextMenuActionExecutor.swift": 50,
    "PortManager.swift": 65,
    "BoundedCommandRunner.swift": 85,
}
files = {pathlib.Path(item["filename"]).name: item["summary"]["lines"] for item in data["files"]}
failures = []
for name, minimum in thresholds.items():
    summary = files.get(name)
    if not summary or not summary["count"]:
        failures.append(f"{name} is missing from the coverage report")
        continue
    percent = summary["percent"]
    print(f"{name}: {percent:.2f}% (minimum {minimum}%)")
    if percent < minimum:
        failures.append(f"{name} line coverage {percent:.2f}% is below {minimum}%")
if failures:
    raise SystemExit("\n".join(failures))
print(f"coverage accepted: overall {overall:.2f}%")
