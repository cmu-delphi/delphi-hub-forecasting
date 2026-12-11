# Starter-only checks that run on every forecast in addition to
# validate_forecast_output() (R/targets/forecaster_runner.R), which already
# checks columns, NAs, negatives and quantile order.

# Fail if a forecast has the wrong quantile levels, duplicate rows, or the
# wrong date alignment. `expected_forecast_date` is the nominal Wednesday.
validate_starter_forecast <- function(forecast, id, expected_forecast_date, aheads) {
  levels <- sort(unique(forecast$quantile))
  if (!isTRUE(all.equal(levels, sort(covidhub_probs())))) {
    cli::cli_abort("forecaster {id}: quantile levels are not covidhub_probs().")
  }
  dups <- forecast %>% count(geo_value, target_end_date, quantile) %>% filter(n > 1)
  if (nrow(dups) > 0) {
    cli::cli_abort("forecaster {id}: {nrow(dups)} duplicated (geo, target_end_date, quantile) rows.")
  }
  if (any(forecast$forecast_date != expected_forecast_date)) {
    cli::cli_abort("forecaster {id}: forecast_date must equal the nominal forecast date {expected_forecast_date}.")
  }
  # Saturday labels: the Wednesday target date plus 3 days.
  if (any(wday(forecast$target_end_date) != 7L)) {
    cli::cli_abort("forecaster {id}: target_end_date is not a Saturday; set target_date_shift = 3L.")
  }
  forecast
}
