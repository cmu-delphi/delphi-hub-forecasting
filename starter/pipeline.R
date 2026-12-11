# Starter pipeline: backtest your own flu forecaster against windowed_seasonal.
# The data, forecast, and scoring steps mirror pipelines/flu_hosp_prod.R; see
# starter/README.md for the walkthrough and for what was left out.
#
# Run with `just run flu starter` (project flu_hosp_starter in _targets.yaml).
suppressPackageStartupMessages(source("R/load_all.R"))
source("starter/my_forecaster.R")
source("starter/guard_rails.R")


# ================================ GLOBALS =================================
# Globals are prefixed `g_` and must be top-level: targets freezes commands as
# expressions, so they cannot be passed as function arguments.
set_targets_config()
g_aheads <- -1:3
# Geos with too little NHSN history to forecast.
g_insufficient_data_geos <- c("as", "mp", "vi", "gu")
# Geos you want dropped from every forecast, e.g. c("pr") while you debug them.
g_excluded_geos <- character(0)
# Geos whose data has missed this many reports in a row get no forecast.
g_max_primary_latency_weeks <- 4
# ILI+/flusurv rows are shifted from Sunday-start weeks to the Wednesday label.
g_time_value_adjust <- 3
# Whole-season quantile regression solver used by windowed_seasonal ("br" can hang).
g_quantreg <- epipredict::quantile_reg(method = "fn")
# windowed_seasonal must ignore these sources when finding very late geos.
g_very_latent_locations <- list(list(
  c("source"),
  c("flusurv", "ILI+")
))
g_disease <- "flu"

# "Today", pinnable for reproducible runs: FORECAST_REFERENCE_DATE=2026-12-02.
g_reference_date <- {
  raw <- Sys.getenv("FORECAST_REFERENCE_DATE", "")
  if (nzchar(raw)) as.Date(raw) else Sys.Date()
}
# First round of the backtest. Every Wednesday from here to today is replayed.
g_first_forecast_date <- as.Date(Sys.getenv("STARTER_FIRST_DATE", "2025-10-01"))

# The schedule is one tibble so forecast_date and generation_date stay aligned.
# generation_date is the data's as_of; it differs from the Wednesday only for
# the delayed rounds listed in R/forecast_schedule.R.
fc_dates <- seq.Date(g_first_forecast_date, g_reference_date, by = 7L)
g_forecast_schedule <- tibble(
  forecast_date_int = fc_dates,
  forecast_generation_date_int = generation_date_for(fc_dates),
  forecast_date_chr = as.character(fc_dates)
) %>%
  # EVALUATION_DATES=2026-11-18,2026-11-25 keeps only those rounds.
  filter_evaluation_dates()
# Keep the last N rounds. Default 4 so a first run is fast; 0 means all of them.
g_n_dates <- as.integer(Sys.getenv("EVALUATION_N_DATES", "4"))
if (!is.na(g_n_dates) && g_n_dates > 0) {
  g_forecast_schedule <- slice_tail(g_forecast_schedule, n = g_n_dates)
}
g_forecast_dates <- g_forecast_schedule$forecast_date_int

# The forecaster grid: one row per forecaster x parameter setting.
# Spec columns (ahead_multiplier, target_date_shift, filter_sources,
# sort_quantiles, ...) tell run_forecaster() how to wrap the forecaster; every
# other column is passed to your function as an argument.
g_forecaster_params_grid <- list(
  # The reference forecaster. Copied from pipelines/flu_hosp_prod.R; do not edit
  # it, or the comparison stops being against prod's best single forecaster.
  windowed_seasonal = tibble(
    id = "windowed_seasonal",
    forecaster = "scaled_pop_seasonal",
    outcome = "value",
    trainer = "g_quantreg",
    seasonal_method = "window",
    fixed_seasonal_window = TRUE,
    pop_scaling = FALSE,
    lags = list(c(0, 7)),
    keys_to_ignore = g_very_latent_locations,
    ahead_multiplier = 7L,
    target_date_shift = 3L,
    sort_quantiles = TRUE
  ),
  # Yours. One row per parameter setting is how you sweep: add rows with
  # different `history_weeks` (or anything else your function takes). The four
  # rows below show the three kinds of extra input; see "Extra inputs" in the README.
  my_forecaster = bind_rows(
    # Plain NHSN rows only (filter_sources = "nhsn").
    tibble(
      id = "my_forecaster_nhsn",
      extra_sources = list(character(0)),
      join_extra_data = FALSE,
      filter_sources = list("nhsn")
    ),
    # Augmented data: also receive the ILI+ and flusurv history rows
    # (filter_sources = NULL keeps every `source`).
    tibble(
      id = "my_forecaster_augmented",
      extra_sources = list(character(0)),
      join_extra_data = FALSE,
      filter_sources = list(NULL)
    ),
    # NSSP covariate: join_extra_data = TRUE left-joins the as-of covariate
    # columns, and extra_sources names the ones to use.
    tibble(
      id = "my_forecaster_nssp",
      extra_sources = list("nssp"),
      join_extra_data = TRUE,
      filter_sources = list("nhsn")
    ),
    # NHSN covariate: occupied inpatient beds, from the same NHSN dataset.
    tibble(
      id = "my_forecaster_beds",
      extra_sources = list("inpatient_beds_ew"),
      join_extra_data = TRUE,
      filter_sources = list("nhsn")
    )
  ) %>%
    mutate(
      forecaster = "my_forecaster",
      history_weeks = 104,
      ahead_multiplier = 7L,
      target_date_shift = 3L,
      .before = 1
    )
) %>%
  imap(\(tib, family) make_forecaster_grid(tib, family)) %>%
  bind_rows() %>%
  select(-family)
# EVALUATION_FORECASTERS=my_forecaster_nhsn,windowed_seasonal keeps only those ids.
g_forecaster_params_grid <- filter_evaluation_forecasters(g_forecaster_params_grid)
if (!"windowed_seasonal" %in% g_forecaster_params_grid$id) {
  cli::cli_abort("The notebook compares against windowed_seasonal; keep it in EVALUATION_FORECASTERS.")
}


# ================================ DATA TARGETS ================================
data_targets <- list(
  tar_target(aheads, command = g_aheads),
  tar_file(report_rmd, command = "starter/report.Rmd"),
  # The raw NHSN archive: every revision of every week, Saturday-labeled.
  tar_target(
    name = nhsn_archive_data,
    command = get_nhsn_data_archive("flu"),
    cue = tar_cue("always")
  ),
  # Extra history for the seasonal forecasters: FluSurv-NET and ILI+, expressed
  # in the same units as NHSN. They carry `source` = "flusurv" / "ILI+".
  tar_target(
    name = flusurv,
    command = {
      generate_flusurv_adjusted()$DT %>%
        mutate(
          time_value = time_value + g_time_value_adjust,
          version = version + g_time_value_adjust,
          source = "flusurv"
        ) %>%
        select(geo_value, time_value, version, hhs = adj_hosp_rate, source, agg_level, season, season_week)
    }
  ),
  tar_target(
    name = ili_plus,
    command = {
      ili <- gen_ili_data()$DT %>%
        drop_na() %>%
        filter(hhs > 0.0001) %>%
        mutate(
          time_value = time_value + g_time_value_adjust,
          version = version + g_time_value_adjust
        ) %>%
        select(geo_value, time_value, version, hhs, source, agg_level, season, season_week)
      # Keep only geo-seasons with at least 20 weeks of data.
      to_keep <- ili %>%
        group_by(geo_value, season) %>%
        summarize(n_weeks = n_distinct(time_value), .groups = "drop") %>%
        filter(n_weeks >= 20) %>%
        select(geo_value, season)
      to_keep %>%
        left_join(ili, by = join_by(geo_value, season), relationship = "many-to-many") %>%
        as_epi_archive(other_keys = "source", compactify = TRUE) %>%
        extract2("DT")
    }
  ),
  # The canonical training archive that every forecaster is sliced from: NHSN
  # shifted to Wednesday labels, with season columns, plus the ILI+/flusurv rows.
  # All version-independent cleaning happens here once, not per forecaster.
  tar_target(
    name = nhsn_prod_archive,
    command = {
      nhsn_dt <- nhsn_archive_data$DT %>%
        add_season_info() %>%
        mutate(
          geo_value = ifelse(geo_value == "usa", "us", geo_value),
          time_value = time_value - 3,
          source = "nhsn"
        ) %>%
        filter(geo_value %nin% g_insufficient_data_geos)
      extra_dt <- bind_rows(ili_plus, flusurv) %>%
        filter(agg_level %in% c("state", "nation"), geo_value %nin% g_insufficient_data_geos) %>%
        mutate(epiweek = epiweek(time_value), epiyear = epiyear(time_value)) %>%
        select(geo_value, source, time_value, version, value = hhs, season, season_week, epiweek, epiyear)
      bind_rows(nhsn_dt, extra_dt) %>%
        as_epi_archive(other_keys = "source", compactify = TRUE)
    }
  ),
  # Covariates: columns that sit next to the target, keyed by geo_value and
  # time_value only (no `source`). NSSP is the share of ED visits with flu;
  # beds is NHSN's inpatient bed count. Both are shifted to Wednesday labels.
  tar_target(
    name = nssp_archive_data,
    command = up_to_date_nssp_state_archive("influenza"),
    cue = tar_cue("always")
  ),
  tar_target(
    name = beds_archive_data,
    command = {
      get_nhsn_beds_archive()$DT %>%
        as.data.frame() %>%
        mutate(
          geo_value = ifelse(geo_value == "usa", "us", geo_value),
          time_value = time_value - 3L
        ) %>%
        as_epi_archive(compactify = TRUE)
    },
    cue = tar_cue("always")
  ),
  tar_target(
    name = covariate_archive,
    command = {
      merged <- epix_merge(nssp_archive_data, beds_archive_data, sync = "locf")$DT %>%
        select(-any_of("signal")) %>%
        filter(geo_value %nin% g_insufficient_data_geos)
      as_epi_archive(merged, compactify = TRUE)
    }
  ),
  # Truth for scoring: the latest NHSN values, Saturday-labeled, raw geo names.
  tar_target(
    name = nhsn_latest_data,
    command = {
      nhsn_archive_data %>%
        epix_as_of(min(g_reference_date, nhsn_archive_data$versions_end)) %>%
        filter(geo_value %nin% g_insufficient_data_geos)
    }
  )
)


# ================================ FORECAST TARGETS ================================
# One cell per (forecaster, forecast date). Each cell is sliced from the same
# archive as of its generation date, so no forecaster can see the future.
forecast_targets <- tar_map(
  values = tidyr::expand_grid(g_forecaster_params_grid, g_forecast_schedule),
  names = c("id", "forecast_date_chr"),
  tar_target(
    name = snapshot,
    command = {
      # The as-of epi_df your forecaster receives (before source filtering).
      make_forecast_snapshot(
        nhsn_prod_archive,
        forecast_date = forecast_date_int,
        generation_date = forecast_generation_date_int,
        as_of_policy = as_of_policy
      )
    }
  ),
  tar_target(
    name = covariates,
    command = {
      # The covariates as they looked on the generation date, same rule as the snapshot.
      make_forecast_snapshot(
        covariate_archive,
        forecast_date = forecast_date_int,
        generation_date = forecast_generation_date_int,
        as_of_policy = as_of_policy
      )
    }
  ),
  tar_target(
    name = forecast,
    command = {
      # Seed from the cell, not the target name, so renaming never moves a forecast.
      set.seed(targets::tar_seed_create(paste(id, forecast_date_chr, aheads, sep = "/")))
      run_forecaster(
        snapshot = snapshot, forecaster = forecaster, aheads = aheads * ahead_multiplier,
        params = params, id = id,
        target_date_shift = target_date_shift,
        join_extra_data = join_extra_data, extra_data = covariates,
        filter_sources = filter_sources,
        excluded_geos = c(excluded_geos, g_excluded_geos),
        sort_quantiles = sort_quantiles,
        max_latency_weeks = g_max_primary_latency_weeks
      ) %>%
        validate_starter_forecast(id, forecast_date_int)
    },
    pattern = map(aheads),
    resources = forecast_resources()
  )
)

# ================================ SCORE TARGETS ================================
score_targets <- list(
  tar_combine(
    name = all_forecasts,
    forecast_targets[["forecast"]],
    command = dplyr::bind_rows(!!!.x)
  ),
  tar_target(
    name = scores,
    command = score_forecasts(nhsn_latest_data, all_forecasts, "wk inc flu hosp")
  ),
  # The comparison notebook, written to starter/output/ (not rendered_reports/,
  # which is deployed to the public site).
  tar_target(
    name = comparison_notebook,
    command = {
      dir.create(here::here("starter", "output"), showWarnings = FALSE)
      rmarkdown::render(
        report_rmd,
        output_file = here::here("starter", "output", "comparison.html"),
        params = list(
          scores = scores,
          forecasts = all_forecasts,
          truth = nhsn_latest_data,
          grid = g_forecaster_params_grid %>% select(id, params),
          reference = "windowed_seasonal"
        )
      )
    },
    cue = tar_cue("always")
  )
)

list2(data_targets, forecast_targets, score_targets)
