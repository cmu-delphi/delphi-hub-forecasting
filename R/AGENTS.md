# R/

Shared R codebase for all pipeline projects. Sourced wholesale via `load_all.R` (recursive, no package build step).

## Subdirectories

- **forecasters/** — Forecaster implementations and modeling utilities. See `forecasters/CLAUDE.md`.
- **targets/** — `targets` pipeline factories and runners. See `targets/CLAUDE.md`.
- **new_epipredict_steps/** — Custom `epipredict` recipe steps (`step_training_window`).
- **data/** — Data acquisition and preparation (NHSN, NSSP, geo, time). See `data/CLAUDE.md`.
- **eval/** — Scoring and visualisation. See `eval/CLAUDE.md`.

## Top-level files

- **load_all.R** — Entry point: sources `imports.R` then all `.R` files recursively.
- **imports.R** — `library()` calls for all shared dependencies.
- **looping.R** — Sliding forecast loop: `slide_forecaster`, `epix_slide_simple`, `make_forecast_snapshot`, `make_forecast_archive_snapshot`.
- **forecaster_config.R** — Forecaster grid machinery: `forecaster_lookup`, `add_id`, `get_single_id`, `make_forecaster_grid`, `FORECASTER_SPEC_DEFAULTS`, `read_data_substitutions` (shared CSV reader), `data_substitutions` (epi_df), `archive_data_substitutions` (latest archive version, for revision-aware forecasters).
- **ensemble_weights.R** — Prod weight CSV parsing and validation (`parse_prod_weights`, `merge_geo_weights` for geo-over-all precedence, `validate_prod_weights_*`, `exclude_geos`, `LEGACY_PROD_WEIGHT_FORECASTER_IDS`), and the weighted ensemble that applies them: `ensemble_weighted` (via `resolve_ensemble_weights`, `expand_weights_by_ahead`, `add_week_ahead`).
- **submission.R** — Output writing: `write_submission_file`, `validate_submission_or_abort` (hub validation; errors list each failing check and its flagged locations; skips the submission window check on delayed runs), `get_forecast_reference_date`, `update_site`.
- **prod_health.R** — Weekly prod health check: `prod_ensemble_coverage`, `bed_reporting_drops` (NHSN first-release under-reporting from inpatient beds), `prod_health_status`, `pipeline_messages`, `render_prod_health`, and the Slack posts (`notify_slack`). See `notes/prod-health-check.md`.
- **forecast_schedule.R** — Prod round dates: `prod_forecast_date` (the round's Wednesday for a generation date), `DELAYED_PROD_RUNS` (the one hand-kept list of runs not on the round's Wednesday), `generation_date_for` (evaluation replays and the calibration harness), `is_delayed_prod_run`. Audit the list against `pipelines/hub_submission_dates.json` (`just update-hub-dates`). Used by the prod and evaluation pipelines, `check_data_freshness`, and `validate_submission_or_abort`.
- **utils.R** — General utilities: `%nin%`, `sort_by_quantile`, `get_targets_errors`, `retry_fn`, `validate_epi_data`, `get_unique`, `filter_shared_geo_dates`, `get_file_hash`.
