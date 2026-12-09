suppressPackageStartupMessages(source(here::here("R", "load_all.R")))

test_that("prod_ensemble_coverage separates by-design drops from missing components", {
  fd <- as.Date("2026-04-01")
  mk <- function(f, geo, ahead_wk) {
    tibble(forecaster = f, geo_value = geo, forecast_date = fd, target_end_date = fd + 7 * ahead_wk + 3, quantile = 0.5, value = 1)
  }
  # windowed_seasonal is dropped at h−1 by design; revision_aware carries h−1 but
  # is missing for tx; tx's h−1 is still submitted (climate_linear carried it).
  forecasts <- bind_rows(mk("windowed_seasonal", c("ca", "tx"), -1), mk("windowed_seasonal", c("ca", "tx"), 0), mk("revision_aware", "ca", -1))
  clim_lin <- bind_rows(mk("climate_linear", c("ca", "tx"), -1), mk("climate_linear", c("ca", "tx"), 0))
  submitted <- bind_rows(mk("ensemble_mix", c("ca", "tx"), -1), mk("ensemble_mix", "ca", 0))
  weights <- tibble(
    forecast_date = fd, forecaster = rep(c("windowed_seasonal", "climate_linear", "revision_aware"), 2),
    geo_value = rep(c("ca", "tx"), each = 3), ahead = rep(c(NA, NA, -1), 2), weight = rep(c(1, 0.001, 1), 2)
  )
  spec <- list(
    components = list(nhsn = c("windowed_seasonal", "revision_aware")),
    drop_negative_aheads = list(nhsn = TRUE), drop_negative_aheads_exempt = list(nhsn = "revision_aware")
  )
  cov <- prod_ensemble_coverage(forecasts, clim_lin, submitted, weights, spec, "climate_linear", "nhsn", -1:0)
  missing <- cov$components %>% filter(!present)
  expect_equal(missing$forecaster, "revision_aware")
  expect_equal(missing$geo_value, "tx")
  expect_false(any(cov$components$forecaster == "windowed_seasonal" & cov$components$ahead == -1))
  expect_equal(cov$submission %>% filter(!submitted) %>% select(geo_value, ahead), tibble(geo_value = "tx", ahead = 0L))
  status <- prod_health_status(list(nhsn = cov))
  # tx h0 is half of h0's locations, over the 25% fail threshold.
  expect_equal(status$status, "fail")
})

test_that("notify_slack starts a daily thread once and replies in it", {
  withr::local_envvar(SLACK_BOT_TOKEN = "xoxb-test", SLACK_CHANNEL = "C0TEST")
  thread_file <- withr::local_tempfile()
  bodies <- list()
  httr2::local_mocked_responses(function(req) {
    bodies[[length(bodies) + 1]] <<- req$body$data
    httr2::response_json(body = list(ok = TRUE, ts = sprintf("100.%d", length(bodies))))
  })
  expect_true(notify_slack("first", thread_file = thread_file))
  expect_true(notify_slack("second", thread_file = thread_file))
  expect_length(bodies, 3)
  expect_null(bodies[[1]]$thread_ts)
  expect_match(bodies[[1]]$text, "prod forecasts for")
  expect_equal(readLines(thread_file), "100.1")
  expect_equal(bodies[[2]]$thread_ts, "100.1")
  expect_equal(bodies[[3]]$thread_ts, "100.1")
  expect_null(bodies[[3]]$reply_broadcast)
})

test_that("notify_slack returns FALSE when Slack responds with ok = FALSE", {
  withr::local_envvar(SLACK_BOT_TOKEN = "xoxb-test", SLACK_CHANNEL = "C0TEST")
  thread_file <- withr::local_tempfile()
  httr2::local_mocked_responses(function(req) httr2::response_json(body = list(ok = FALSE, error = "not_in_channel")))
  expect_message(expect_false(notify_slack("hi", thread_file = thread_file)), "not_in_channel")
  expect_false(file.exists(thread_file))
})

test_that("notify_slack returns FALSE without a token or channel", {
  withr::local_envvar(SLACK_BOT_TOKEN = "", SLACK_CHANNEL = "C0TEST")
  expect_false(notify_slack("hi", thread_file = withr::local_tempfile()))
})

test_that("bed_reporting_drops compares the latest first release with recent first releases", {
  weeks <- as.Date("2026-10-03") + 7 * 0:9
  # Each week is first released 4 days later and revised up a week after that.
  first <- tidyr::expand_grid(geo_value = c("id", "ut", "pr"), time_value = weeks) %>%
    mutate(version = time_value + 4, value = 1000)
  revised <- first %>% mutate(version = version + 7, value = 1200)
  beds <- bind_rows(first, revised) %>%
    mutate(value = if_else(geo_value == "ut" & time_value == max(weeks) & version == max(weeks) + 4, 400, value))
  admissions <- bind_rows(
    first %>% mutate(value = 20),
    revised %>% mutate(value = 50)
  )
  drops <- bed_reporting_drops(beds, admissions, as_of = max(weeks) + 4, geos = c("id", "ut"))
  expect_equal(drops$geo_value, c("ut", "id"))
  expect_equal(drops$reference, c(1000, 1000))
  expect_equal(drops$ratio, c(0.4, 1))
  expect_equal(drops$admissions, c(20, 20))
  expect_equal(drops$beds_scaled_admissions, c(50, 20))
  expect_equal(drops$low, c(TRUE, FALSE))
  # Versions after as_of are ignored, so the week before is the latest one.
  earlier <- bed_reporting_drops(beds, admissions, as_of = max(weeks) - 3, geos = "ut")
  expect_equal(earlier$time_value, max(weeks) - 7)
  expect_false(earlier$low)
})

test_that("prod_health_status fails on under-reported first releases", {
  submission <- tibble(geo_value = c("id", "ut"), ahead = 0L, submitted = TRUE, signal = "nhsn")
  components <- tibble(forecaster = "a", geo_value = c("id", "ut"), ahead = 0L, share = 1, present = TRUE, signal = "nhsn")
  coverage <- list(nhsn = list(components = components, submission = submission))
  bed_reporting <- tibble(
    geo_value = c("ut", "id"), time_value = as.Date("2026-12-05"), ratio = c(0.49, 0.99),
    admissions = c(30, 40), beds_scaled_admissions = c(30 / 0.49, 40 / 0.99), low = c(TRUE, FALSE)
  )
  expect_equal(prod_health_status(coverage)$status, "ok")
  status <- prod_health_status(coverage, bed_reporting)
  expect_equal(status$status, "fail")
  expect_match(status$reasons, "week of 2026-12-05", fixed = TRUE)
  expect_match(status$reasons, "UT 49% (admissions 30, beds-scaled 61)", fixed = TRUE)
  expect_no_match(status$reasons, "ID", fixed = TRUE)
})

test_that("pipeline_messages drops targets that are no longer in the pipeline", {
  meta <- tibble(
    name = c("score_plot", "health_coverage_2026.12.09", "fit_abc123", "fit_old_2026.12.02"),
    parent = c(NA, NA, "fit", NA),
    warnings = NA_character_,
    error = c("object 'scores_nhsn' not found", "boom", "branch failed", "old round"),
    time = Sys.time()
  )
  local_mocked_bindings(tar_meta = function(...) meta, .package = "targets")
  messages <- pipeline_messages("store", as.Date("2026-12-09"), c("health_coverage_2026.12.09", "fit", "fit_old_2026.12.02"))
  expect_setequal(messages$target, c("health_coverage_2026.12.09", "fit_abc123"))
})
