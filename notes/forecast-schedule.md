# Forecast schedule and generation dates

Each round has a nominal forecast date (a Wednesday) and a generation date (the
day we actually ran it, used as the data `as_of`). They differ on holiday and
outage weeks. `DELAYED_PROD_RUNS` in `R/forecast_schedule.R` is the one
hand-kept list of those differences. Prod, the evaluation replays
(`generation_date_for()`) and the calibration harness all read it.

## Auditing the list

`just update-hub-dates` rewrites `pipelines/hub_submission_dates.json` from each
hub's commit log (needs an authenticated `gh`). The hub filename only carries
the nominal Wednesday, because the hubs accept Thursday/Friday submissions
under it. The real submission time is the first commit to the hub, converted to
Eastern time (`submitted_at`). Compare `submitted_date` with
`nominal_forecast_date`; any difference should be in `DELAYED_PROD_RUNS` or in
the list below.

Checked 2026-12-01 against all three hubs. Listed delays: 2024-12-25,
2025-01-01, 2025-12-24, 2026-11-11.

## Submissions that differ from the Wednesday but are not in the list

- **Covid 2025-07-23, submitted Thu 2025-07-24 10:00 ET.** Our miss, not the
  hub's: five other teams submitted on Wednesday 07-23 and the hub added its
  baseline that evening. We still made the round's ensemble. Left out because
  it was a one-off mistake and replays should treat the round as a normal
  Wednesday run. Add `"2025-07-24", "2025-07-23"` if a replay should use the
  real as-of.
- **Flu 2024-11-27, submitted Tue 2024-11-26.** Early, ahead of Thanksgiving,
  because the Wednesday data was already out. Left out: the list has no
  disease column, covid was submitted on the Wednesday, and the as-of
  difference is negligible.
- **Covid 2025-10-01, 10-08, 10-15, all committed 2025-11-14.** Backfill after
  the autumn 2025 gap, not real-time runs. Replays use the normal Wednesday
  dates. The hub has no covid files for 2025-10-22 through 11-12.
- **Flu 2023-11-22 (Thanksgiving) and 2024-04-10, one day late.** Before the
  evaluation window starts (2024-11-20) or outside our schedule, so no replay
  uses them.

Not a difference: files with several commits are resubmissions or fixes
(`n_commits` > 1). Only the first commit is the submission time.

The flu replay used as-of 2024-11-21 for its first round before the
unification. The hub shows a 2024-11-20 20:38 ET submission, so it is now the
Wednesday like covid.
