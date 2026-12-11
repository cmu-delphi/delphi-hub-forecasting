# Starter: backtest your own flu forecaster

This directory is a small version of the production flu pipeline
(`pipelines/flu_hosp_prod.R`). You write one function. The pipeline gives it
the right data, runs it for every past forecast date, checks the output, scores
it, and renders a notebook comparing it with `windowed_seasonal`, our best
single forecaster.

```sh
just run flu starter                    # last 4 forecast dates, a few minutes
EVALUATION_N_DATES=0 just run flu starter   # every Wednesday since 2025-10-01
open starter/output/comparison.html
```

Nothing here touches production: the store is `flu_hosp_starter/`, the
notebook goes to `starter/output/` (not the deployed `rendered_reports/`), and
no submission files are written. R lives in the `rocker` distrobox.

## What to edit

| File | Purpose |
|---|---|
| `my_forecaster.R` | Your forecaster. Ships with a working example. |
| `pipeline.R` | The grid of forecaster settings, the date range, geo exclusions. |
| `guard_rails.R` | Extra output checks (quantile levels, duplicates, Saturday dates). |
| `report.Rmd` | The comparison notebook. |

To add a forecaster: copy `my_forecaster.R`, then add a row to
`g_forecaster_params_grid` in `pipeline.R`. To sweep a parameter, add more rows
with different values (for example `history_weeks`); every column that is not a spec column
(see `FORECASTER_SPEC_DEFAULTS` in `R/utils.R`) is passed to your function as an argument.

## The data contract

For each forecast date the pipeline calls your function once per ahead, with one
`epi_df` that looks exactly as the data looked on that date.

- **One weekly series per geo**, the NHSN confirmed flu admissions, in raw counts.
  Geos are lowercase state codes plus `us`. American Samoa, Guam, the Northern
  Marianas and the Virgin Islands are removed.
- **Wednesday labels.** NHSN weeks end on Saturday; `time_value` is that Saturday
  minus 3 days, so everything is a Wednesday. The forecast date is also a Wednesday.
- **As of the generation date.** Values are the revisions available on the day
  the forecast was made, not the final values. The most recent weeks are
  usually revised upward later. On normal weeks the generation date is the forecast
  Wednesday; the few delayed rounds (holidays) are listed in
  `R/forecast_schedule.R`. `make_forecast_snapshot()` aborts if any row is
  newer than the generation date.
- **`as_of` metadata** is the nominal forecast date:
  `attributes(epi_data)$metadata$as_of`.
- **A `source` key column.** `"nhsn"` rows are the target. `"ILI+"` and
  `"flusurv"` rows are older surveillance history converted to the same units;
  `windowed_seasonal` trains on them. A grid row with `filter_sources = list("nhsn")`
  hides them; `filter_sources = list(NULL)` hands them to you (augmented data).
- **Covariate columns, if you ask for them.** See "Extra inputs" below.
- **Season columns** `season`, `season_week`, `epiweek`, `epiyear`.
- **Latency.** On a Wednesday forecast date the latest observed week is the
  previous one (`time_value == as_of - 7`).

You can look at a real one after a run:

```r
suppressPackageStartupMessages(source("R/load_all.R"))
x <- targets::tar_read(snapshot_my_forecaster_nhsn_2026.12.02, store = "flu_hosp_starter")
x
```

## Extra inputs

Three optional inputs ship as separate grid rows in `pipeline.R`, so each one
can be compared against the plain version. `my_forecaster.R` handles all of them
with the same code.

| Grid row | Grid columns | What your function receives |
|---|---|---|
| `my_forecaster_nhsn` | `filter_sources = list("nhsn")` | Plain NHSN rows only. |
| `my_forecaster_augmented` | `filter_sources = list(NULL)` | Extra rows with `source` = `"ILI+"` or `"flusurv"`: older seasons in NHSN units, same columns as NHSN rows. Group by `geo_value` and `source` before taking lags. |
| `my_forecaster_nssp` | `join_extra_data = TRUE`, `extra_sources = list("nssp")` | An `nssp` column: the percent of ED visits with flu, as of the generation date. |
| `my_forecaster_beds` | `join_extra_data = TRUE`, `extra_sources = list("inpatient_beds_ew")` | A column of NHSN inpatient bed counts. `inpatient_beds_occupied_pct_ew` is also joined (a count despite its name). |

How it works: `covariate_archive` merges the NSSP and beds archives, keyed by
`geo_value` and `time_value` only. Each cell slices it as of the generation date
(the `covariates_*` target, same rule as `snapshot_*`) and `run_forecaster()`
left-joins it onto the snapshot. So a covariate never shows data from after the
forecast date, and its history can be shorter or later than the outcome's:

- **Covariates lag and have gaps.** NSSP is often a week behind NHSN, and the beds
  history is much shorter in most states. Rows where a requested covariate is
  missing are NA: drop them when you train, and use each geo's latest complete row.
- **Late covariates drop the geo.** `extra_sources` is also what
  `run_forecaster()` checks for latency: a geo whose covariate is more than
  `g_max_primary_latency_weeks` behind gets no forecast (see `my_forecaster_nssp`,
  which has fewer geos). The notebook scores shared cells only, so this is not
  held against the forecaster.
- **Add your own.** Put another archive into `covariate_archive` with
  `epix_merge(..., sync = "locf")`, using Wednesday labels, then list its column
  in `extra_sources`. NWSS wastewater and the VA respiratory archive are built
  in `R/targets/flu_data_targets.R` the same way.

## The output contract

Return a tibble with columns `geo_value`, `forecast_date`, `target_end_date`,
`quantile`, `value`: one row per geo and quantile level, for the single `ahead`
you were given.

- **`ahead` is in days after the forecast date.** The grid turns the hub's
  weeks into days (`ahead_multiplier = 7L`), so you see `-7, 0, 7, 14, 21`.
  Week -1 is the last observed week (predicting its revision), 0 the current
  week, 1 to 3 the future.
- `target_end_date = forecast_date + ahead`, still Wednesday-labeled. The
  pipeline adds `target_date_shift = 3L` to move it to the Saturday that the hub
  and the truth data use.
- `forecast_date` must equal the `as_of` date.
- `quantile` must be exactly `covidhub_probs()` (23 levels).
- Values are non-negative counts and non-decreasing in `quantile`.

## Guard rails (what is checked, and where)

| Check | Where |
|---|---|
| No row newer than the generation date | `make_forecast_snapshot()` |
| Geos with a missing recent report (4+ weeks) get no forecast | `late_input_geos()`, via `max_latency_weeks` |
| Geos you exclude | `g_excluded_geos` / the `excluded_geos` grid column |
| Required columns, no NAs, no negatives, no crossing quantiles | `validate_forecast_output()` |
| Exact quantile levels, no duplicate rows, Saturday dates, correct `forecast_date` | `validate_starter_forecast()` (`guard_rails.R`) |
| Scoring on identical cells for every forecaster | the notebook's "shared cells" step |
| Reproducible random forecasts | `set.seed(tar_seed_create(...))` per cell |

If your forecaster legitimately produces crossing quantiles, set
`sort_quantiles = TRUE` on its grid row (as `windowed_seasonal` does) rather than
sorting inside your function; leave it off while developing so crossings surface as errors.

## Developing

Work up from the cheapest check.

```sh
# one forecaster, two dates
EVALUATION_FORECASTERS=my_forecaster_nhsn,windowed_seasonal \
EVALUATION_DATES=2026-11-18,2026-11-25 just run flu starter
```

To debug inside the function, in an R session started in the repo root:

```r
suppressPackageStartupMessages(source("R/load_all.R"))
Sys.setenv(TAR_PROJECT = "flu_hosp_starter", EVALUATION_N_DATES = "1")
tar_make(snapshot_my_forecaster_nhsn_2026.12.02, callr_function = NULL, use_crew = FALSE)
snap <- tar_read(snapshot_my_forecaster_nhsn_2026.12.02)
source("starter/my_forecaster.R")
debugonce(my_forecaster)
my_forecaster(snap %>% dplyr::filter(source == "nhsn"), ahead = 7)
# For a covariate row, join it first, like the pipeline does:
# cov <- tar_read(covariates_my_forecaster_nssp_2026.12.02)
# my_forecaster(dplyr::left_join(snap, cov, by = c("geo_value", "time_value")), extra_sources = "nssp")
```

Other knobs: `EVALUATION_N_DATES` (default 4; 0 = all), `EVALUATION_DATES`,
`EVALUATION_FORECASTERS`, `STARTER_FIRST_DATE` (default 2025-10-01),
`FORECAST_REFERENCE_DATE` (pin "today"). `just errors flu_hosp_starter` shows
failed targets.

## Reading the notebook

It compares every forecaster on the same (forecast date, ahead, state) cells and
reports relative WIS against `windowed_seasonal` overall, by ahead and by date,
plus 50% and 90% interval coverage, the worst cells, and fan charts. Relative
WIS below 1 beats the reference. Treat a few dates as a smoke test only: flu
seasons differ a lot, so conclusions need a whole season (`EVALUATION_N_DATES=0`).

## What was left out, and where it lives

The starter keeps the data path, forecast fan-out, validation and scoring of
production, and drops the rest.

| Production feature | Where | Why not here |
|---|---|---|
| Ensembles (`climate_linear`, `ens_ar_only`, `ensemble_mix`) | `build_prod_ensemble_targets()` in `R/targets/prod_shared.R`, `run_ensemble()`, `ensemble_weighted()` in `R/ensemble_weights.R` | Once your forecaster is good, add it to `g_ensemble_specs` in `pipelines/flu_hosp_prod.R`. |
| Per-geo weights and exclusions by date | `pipelines/flu_geo_exclusions.csv`, `parse_prod_weights()` | Hand-tuned weekly; ensembles need them. |
| Quantile reweighting / calibration | `R/calibration/`, `notes/calibration-ledger.md` | Needs the hub's submission history. |
| NSSP (ED visits) as a second target | `nssp_target_archive` in `pipelines/flu_hosp_prod.R` | Different units and scoring. |
| Manual data corrections | `pipelines/flu_data_substitutions.csv`, `data_substitutions()` | Prod-only operational fixes. |
| Revision-aware forecasters (`needs_archive`) | `run_forecaster()` | They take the whole archive, not a snapshot. |
| Hub and external forecasts, submission files, weekly report | `pipelines/flu_hosp_prod.R` | Not a backtest concern. |

`windowed_seasonal` in `pipeline.R` is copied from `pipelines/flu_hosp_prod.R`.
If prod changes it, update the copy so the comparison stays against the real reference.

Checked on 2026-12-09: for the rounds 2026-03-04 and 2026-03-11, this pipeline's
`windowed_seasonal` forecasts equal those of `pipelines/flu_hosp_prod.R` in
evaluation mode exactly (6095 rows, maximum difference 0). Old stores such as
`flu_hosp_prod/` do not match, because they were built before later forecaster
changes and an older ILI+ fetch.
