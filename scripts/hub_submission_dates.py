# /// script
# requires-python = ">=3.14"
# ///
"""Record when CMU-TimeSeries submitted to each forecast hub, from the hub's commit log.

Needs an authenticated `gh`. Writes pipelines/hub_submission_dates.json:
per hub, one row per submitted file. The filename only gives the nominal
Wednesday (hubs accept Thursday/Friday submissions under it), so the real
submission time is the first commit to the hub, converted to Eastern time.

Usage: uv run scripts/hub_submission_dates.py [--out PATH]
"""

import argparse
import json
import subprocess
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timedelta
from zoneinfo import ZoneInfo

ET = ZoneInfo("America/New_York")

HUBS = {
    "covid": "CDCgov/covid19-forecast-hub",
    "flu": "cdcepi/FluSight-forecast-hub",
    "rsv": "CDCgov/rsv-forecast-hub",
}
DIR = "model-output/CMU-TimeSeries"


def gh(path: str, *args: str) -> list | dict:
    out = subprocess.run(
        ["gh", "api", "--paginate", path, *args], check=True, capture_output=True, text=True
    ).stdout
    # --paginate with --jq emits one JSON value per line.
    lines = [line for line in out.splitlines() if line.strip()]
    return [json.loads(line) if line.startswith("{") else line for line in lines]


def file_history(repo: str, name: str) -> dict:
    commits = gh(
        f"repos/{repo}/commits?path={DIR}/{name}&per_page=100",
        "--jq", ".[] | {sha: .sha[0:7], ts: .commit.committer.date}",
    )
    # Commit times are UTC; the team's day is Eastern.
    times = sorted(
        datetime.fromisoformat(c["ts"].replace("Z", "+00:00")).astimezone(ET) for c in commits
    )
    dates = [t.date().isoformat() for t in times]
    ref = date.fromisoformat(name[:10])
    return {
        "file": name,
        "reference_date": ref.isoformat(),
        # The Wednesday label from the filename, NOT when we submitted.
        "nominal_forecast_date": (ref - timedelta(days=3)).isoformat(),
        # Actual submission time: first commit to the hub, Eastern time.
        "submitted_at": times[0].isoformat(timespec="minutes"),
        "submitted_date": dates[0],
        "last_commit_date": dates[-1],
        "n_commits": len(dates),
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="pipelines/hub_submission_dates.json")
    args = ap.parse_args()
    result = {"fetched": date.today().isoformat(), "hubs": {}}
    for disease, repo in HUBS.items():
        names = gh(f"repos/{repo}/contents/{DIR}", "--jq", ".[].name")
        names = sorted(n for n in names if n.endswith("-CMU-TimeSeries.csv"))
        with ThreadPoolExecutor(8) as ex:
            rows = list(ex.map(lambda n: file_history(repo, n), names))
        result["hubs"][disease] = rows
        print(f"{disease}: {len(rows)} submissions")
    with open(args.out, "w") as f:
        json.dump(result, f, indent=1)
        f.write("\n")


if __name__ == "__main__":
    main()
