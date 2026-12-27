#!/usr/bin/env python3
"""Runs all tests for GitHub's machines (build first: swift build --build-tests).

Many tests hold Fasty to a time. On a shared machine with three cores one of them can miss it by
chance, a different one each run. So a test that failed is run again by itself, at most twice. A real
fault fails every time, and so does the run; what needed another try is printed. A run that ended
without a result (a crash) or with many failures is a failure at once."""
import os, re, subprocess, sys, tempfile
import xml.etree.ElementTree as ET

MOST = 5  # more failures than this are no chance


def run(width, only=None):
    """The tests that ran and those that failed, as filters `swift test` takes."""
    with tempfile.TemporaryDirectory() as d:
        cmd = ["swift", "test", "--skip-build", "--xunit-output", f"{d}/r.xml"]
        if only:
            cmd += ["--filter", f"^{re.escape(only)}"]
        env = {**os.environ, "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": str(width)}
        code = subprocess.run(cmd, env=env).returncode
        try:
            cases = list(ET.parse(f"{d}/r-swift-testing.xml").iter("testcase"))
        except (FileNotFoundError, ET.ParseError):
            return code, 0, []
    failed = [c for c in cases if c.find("failure") is not None]
    return code, len(cases), sorted({f"{c.get('classname')}/{c.get('name')}" for c in failed})


code, ran, failed = run(3)
print(f"ci-tests: {ran} ran, {len(failed)} failed", flush=True)
if code == 0 and ran:
    sys.exit(0)
if not failed or len(failed) > MOST:
    sys.exit("ci-tests: failed" + "".join(f"\n  {f}" for f in failed))
bad = []
for test in failed:
    for attempt in (1, 2):
        code, ran, _ = run(1, test)
        if code == 0 and ran:
            print(f"::warning::{test} passed only when run again ({attempt})", flush=True)
            break
    else:
        bad.append(test)
sys.exit("ci-tests: failed every time" + "".join(f"\n  {b}" for b in bad) if bad else 0)
