"""Run a smoke step with a bounded lifetime and report its wall time."""
import os
import signal
import subprocess
import sys
import time

limit = int(sys.argv[1])
start = time.monotonic()
with subprocess.Popen(sys.argv[2:], start_new_session=True) as process:
    try:
        code = process.wait(timeout=limit)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
        print(f"Timed out after {limit}s", file=sys.stderr)
        code = 124
print(f"wall {time.monotonic() - start:.2f}s", flush=True)
sys.exit(code if code >= 0 else 128 - code)
