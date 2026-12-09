suppressPackageStartupMessages(source(here::here("R", "load_all.R")))

test_that("prod_forecast_date snaps a run to the Wednesday of its round", {
  expect_equal(prod_forecast_date("2026-11-18"), as.Date("2026-11-18"))
  expect_equal(prod_forecast_date("2026-11-19"), as.Date("2026-11-18"))
  expect_equal(prod_forecast_date("2026-11-24"), as.Date("2026-11-18"))
})

test_that("prod_forecast_date uses the listed forecast date for a delayed run", {
  expect_equal(prod_forecast_date("2025-12-29"), as.Date("2025-12-24"))
  expect_equal(
    prod_forecast_date(c("2025-12-29", "2026-11-12", "2026-11-19")),
    as.Date(c("2025-12-24", "2026-11-11", "2026-11-18"))
  )
})

test_that("every delayed run is for a Wednesday on or before its generation date", {
  expect_true(all(wday(DELAYED_PROD_RUNS$forecast_date) == 4))
  expect_true(all(DELAYED_PROD_RUNS$forecast_date <= DELAYED_PROD_RUNS$generation_date))
})

test_that("is_delayed_prod_run matches only the listed generation dates", {
  expect_true(is_delayed_prod_run("2026-11-12"))
  expect_false(is_delayed_prod_run("2026-11-11"))
})
