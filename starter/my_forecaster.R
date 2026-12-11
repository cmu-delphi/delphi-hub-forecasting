# Template forecaster: start here. Copy this file, rename the function, and
# replace the body. Register it in the grid in starter/pipeline.R.
#
# What you receive (see starter/README.md, "The data contract"):
#   epi_data  an epi_df of ONE forecast date, as the data looked on that date.
#             Columns: geo_value, time_value (Wednesday labels), value, source,
#             season info, plus one column per covariate you ask for in
#             `extra_sources` (e.g. "nssp", "inpatient_beds_ew").
#             `source` is "nhsn" for the target series; the grid decides whether
#             you also get "ILI+" and "flusurv" history rows (augmented data).
#             attributes(epi_data)$metadata$as_of is the forecast date.
#   ahead     one horizon in DAYS after the forecast date (grid column
#             ahead_multiplier = 7 turns the hub's weeks into days).
#   ...       the parameters from your grid row.
#
# What you return: a tibble with columns geo_value, forecast_date,
# target_end_date, quantile, value. One row per geo x quantile level.
# The pipeline shifts target_end_date to the Saturday and checks the shape.
#
# This example is a pooled linear model for the k-week log growth,
#   log((y[t+k]+1)/(y[t]+1)) ~ log(y[t]+1) + log(covariate[t]+1) + ...
# whose forecast quantiles are the empirical quantiles of its residuals.
my_forecaster <- function(
  epi_data,
  outcome = "value",
  ahead = 7,
  history_weeks = 104,
  extra_sources = character(),
  quantile_levels = covidhub_probs(),
  ...
) {
  extra_sources <- unlist(extra_sources)
  forecast_date <- attributes(epi_data)$metadata$as_of
  target_date <- forecast_date + ahead
  cols <- c(outcome, extra_sources)
  # Log scale keeps growth multiplicative; +1 keeps zeros finite.
  df <- as_tibble(epi_data) %>%
    filter(time_value >= forecast_date - 7 * history_weeks) %>%
    select(geo_value, source, time_value, all_of(cols)) %>%
    mutate(across(all_of(cols), \(x) log(pmax(x, 0) + 1))) %>%
    rename(y = all_of(outcome))
  covs <- extra_sources

  # Each geo's latest week where the outcome and every covariate are present,
  # for the target series only. Covariates can lag the outcome, so this is not
  # always the latest outcome week.
  last_obs <- df %>%
    filter(source == "nhsn") %>%
    drop_na(y, all_of(covs)) %>%
    group_by(geo_value) %>%
    slice_max(time_value, n = 1) %>%
    ungroup() %>%
    # Weeks from that row to the target; at least 1 so the spread is never degenerate.
    mutate(k = pmax(1L, as.integer(round(as.numeric(target_date - time_value) / 7))))

  # The design matrix for a k-week jump: one row per (geo, source, week) that
  # has a value k weeks later. Joining on the date, not on row position, keeps
  # a missing week from silently shifting the target.
  design <- function(k) {
    future <- df %>% transmute(geo_value, source, time_value = time_value - 7 * k, y_future = y)
    df %>%
      inner_join(future, by = c("geo_value", "source", "time_value")) %>%
      drop_na(y, y_future, all_of(covs)) %>%
      mutate(growth = y_future - y)
  }
  rhs <- paste(c("y", covs), collapse = " + ")
  fit_k <- lapply(setNames(nm = unique(last_obs$k)), function(k) {
    train <- design(k)
    fit <- lm(as.formula(paste("growth ~", rhs)), data = train)
    list(fit = fit, spread = quantile(residuals(fit), probs = quantile_levels, names = FALSE))
  })

  last_obs$center <- vapply(seq_len(nrow(last_obs)), function(i) {
    unname(predict(fit_k[[as.character(last_obs$k[i])]]$fit, newdata = last_obs[i, ]))
  }, numeric(1))
  last_obs %>%
    rowwise() %>%
    reframe(
      geo_value = geo_value,
      forecast_date = forecast_date,
      target_end_date = target_date,
      quantile = quantile_levels,
      value = pmax(0, exp(y + center + fit_k[[as.character(k)]]$spread) - 1)
    )
}
