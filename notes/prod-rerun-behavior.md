# What happens when you run a prod pipeline off-schedule

Applies to `just run <disease> prod` (flu, covid; rsv has the same date logic) against a prod store.
Nothing here publishes: Slack posts come only from `scripts/run_prod_if_fresh.R`, and `just run` never deploys.

## Which date it forecasts

- "Today" is `g_reference_date` (`Sys.Date()`, or `FORECAST_REFERENCE_DATE` if set). It is the as-of
  (generation) date.
- The forecast date is the most recent Wednesday on or before today (`floor_date(..., week_start = 3)`).
  A Monday run therefore re-forecasts the *previous* Wednesday, not the upcoming one.
- The prod schedule is a single row: one forecast date per run. Evaluation projects are the multi-date replays.

## What gets recomputed

- The raw NHSN and NSSP archives are rebuilt on every run (`cue = "always"`), as are the "latest" targets
  (`nhsn_latest_data`, `truth_data`, calibration, scoring notebooks).
- Forecast branches are keyed by forecast date (`<id>_<forecast_date>`) but their commands embed the
  generation date. Re-running the same Wednesday on a later day invalidates those branches and replaces
  them with forecasts whose as-of is the later day.

## Consequences

- A Monday run does not touch the upcoming Wednesday's branches (new date key). It overwrites the previous
  Wednesday's branches in whichever store you ran against.
- The overwritten forecast is recoverable: forecasts are as-of slices of the versioned archive, so
  `FORECAST_REFERENCE_DATE=<that Wednesday>` regenerates it, provided the archive still holds those versions.
  This has not been tested end to end. What was submitted to the hub is the authoritative record.
- Reports are named with the run date (`<forecast_date>_<disease>_prod_on_<today>.html`), so an off-schedule
  run leaves an extra file in `rendered_reports/`. Delete it before `sync-reports` / `publish-reports` if
  you don't want it on the site.
- Weights files are only touched if the forecast date has no entry yet (`stamp_default_weights`).
- Submission CSVs and calibration go to `cache/` or are skipped unless `FLU/COVID/RSV_SUBMISSION_DIRECTORY` is set.
- Don't run against a store that a live systemd prod run is using at the same time.

## Safer ways to smoke-test

- `EVALUATION_N_DATES=1 just eval <disease>` uses a separate evaluation store.
- Run on the prod box's store only on Wednesday or Thursday, or accept the overwrite above.
- There is no `DUMMY_MODE` for prod pipelines (explore only).
