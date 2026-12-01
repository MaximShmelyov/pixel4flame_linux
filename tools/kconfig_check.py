# SPDX-License-Identifier: MIT
"""Check a kernel config against pmaports kconfigcheck.toml rules without
'pmbootstrap init' (Linux/WSL only: pmbootstrap imports fcntl).

Usage: python3 -I kconfig_check.py <pmbootstrap-dir> <kconfigcheck.toml> <config> <cat1,cat2,...>
"""
import logging
import sys
from pathlib import Path

sys.path.insert(0, sys.argv[1])
import pmb.parse.kconfig as kconfig  # noqa: E402
import pmb.parse.kconfigcheck as kconfigcheck  # noqa: E402

kconfigcheck.get_path = lambda: Path(sys.argv[2])
logging.basicConfig(level=logging.WARNING, format="%(message)s")

config = Path(sys.argv[3])
for category in sys.argv[4].split(","):
    try:
        ok = kconfig.check_file(config, [category], details=True)
        result = "PASS" if ok else "FAIL"
    except Exception as exc:  # report and keep checking other categories
        result = f"ERROR {type(exc).__name__}: {exc}"
    print(f"### category={category}: {result}", flush=True)
