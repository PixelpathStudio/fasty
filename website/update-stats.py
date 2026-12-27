#!/usr/bin/env python3
"""Writes stats.js: the commit and star numbers on the website.

Uses the public GitHub repository when it can be reached with `gh`; otherwise this checkout's own
history, marked "local". The page itself never calls GitHub, so visitors load nothing from there."""
import collections, datetime, json, os, subprocess
REPO = "PixelpathStudio/fasty"
here = os.path.dirname(os.path.abspath(__file__))
def run(*a): return subprocess.run(a, cwd=here, capture_output=True, text=True, check=True).stdout
try:
    if json.loads(run("gh", "api", f"repos/{REPO}"))["private"]: raise ValueError
    stars = json.loads(run("gh", "api", f"repos/{REPO}"))["stargazers_count"]
    dates = run("gh", "api", "--paginate", f"repos/{REPO}/commits?per_page=100", "--jq", ".[].commit.author.date[0:10]").split()
    source = "github"
except (subprocess.CalledProcessError, FileNotFoundError, KeyError, ValueError):
    stars, source = None, "local"
    dates = run("git", "log", "--format=%ad", "--date=format:%Y-%m-%d").split()
days = collections.Counter(dates); first = min(days); last = datetime.date.fromisoformat(max(days))
start = max(datetime.date.fromisoformat(first), last - datetime.timedelta(days=59))
span = [(start + datetime.timedelta(days=i)).isoformat() for i in range((last - start).days + 1)]
data = {"source": source, "commits": len(dates), "stars": stars, "since": first, "days": [[d, days[d]] for d in span]}
open(os.path.join(here, "stats.js"), "w").write("window.FASTY_STATS = " + json.dumps(data) + ";\n")
print(source, len(dates), "commits,", stars, "stars")
