#!/usr/bin/env python3
"""Writes stats.js: the commit and star numbers on the website.

Uses the public GitHub repository when it can be reached with `gh`; otherwise this checkout's own
history, marked "local". The page shows these until GitHub's live numbers arrive."""
import json, os, subprocess, time
REPO = "PixelpathStudio/fasty"
here = os.path.dirname(os.path.abspath(__file__))
def run(*a): return subprocess.run(a, cwd=here, capture_output=True, text=True, check=True).stdout
try:
    if json.loads(run("gh", "api", f"repos/{REPO}"))["private"]: raise ValueError
    stars = json.loads(run("gh", "api", f"repos/{REPO}"))["stargazers_count"]
    log = [json.loads(l) for l in run("gh", "api", "--paginate", f"repos/{REPO}/commits?per_page=100", "--jq", '.[] | [(.commit.message | split("\\n")[0]), .commit.committer.date, .sha] | @json').splitlines()]
    source = "github"
except (subprocess.CalledProcessError, FileNotFoundError, KeyError, ValueError):
    stars, source = None, "local"
    log = [l.split("\t")[::-1] + [""] for l in run("git", "log", "--format=%cI%x09%s").splitlines()]
# The newest 100, as GitHub sends them to the page.
data = {"source": source, "at": int(time.time() * 1000), "commits": len(log), "stars": stars, "since": log[-1][1], "log": log[:100]}
open(os.path.join(here, "stats.js"), "w").write("window.FASTY_STATS = " + json.dumps(data) + ";\n")
print(source, len(log), "commits,", stars, "stars")
