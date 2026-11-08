#!/usr/bin/env python3
"""Run the isolated production-worker regression, retaining synthetic fixtures."""
import argparse
from pathlib import Path
import subprocess
import uuid

parser = argparse.ArgumentParser()
parser.add_argument("binary", type=Path)
parser.add_argument("host")
args = parser.parse_args()
root = "Desktop/RetroCloudCacheTests-" + uuid.uuid4().hex[:12]
ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", args.host]
subprocess.run(ssh + [f"mkdir -p {root}"], check=True)
subprocess.run(["scp", "-O", str(args.binary), f"{args.host}:{root}/rcloudd"], check=True)
result = subprocess.run(ssh + [f'cd {root} && chmod 700 rcloudd && ./rcloudd "$PWD"'],
                        capture_output=True, timeout=90)
log = args.binary.parent / (args.host + ".log")
log.write_bytes(result.stdout + result.stderr)
subprocess.run(["scp", "-O", str(log), f"{args.host}:{root}/test.log"], check=True)
print(result.stdout.decode(errors="replace"), end="")
if result.returncode:
    print(result.stderr.decode(errors="replace"), end="")
print(f"Artifacts: {args.host}:~/{root}; log: {log}")
raise SystemExit(result.returncode)
