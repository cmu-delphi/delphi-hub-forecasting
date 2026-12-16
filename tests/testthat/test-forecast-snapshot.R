suppressPackageStartupMessages(source(here::here("R", "load_all.R")))

# A small archive with honest versions (version >= time_value) plus one row
# published ahead of its observation date, the way faux-versioned augmentation
# rows can be if an archive-construction bug stamps them into the future.
# fmt: skip
snapshot_test_archive <- function(rows = NULL) {
  tribble(
    ~geo_value, ~time_value, ~version, ~value,
    "ca", "2024-11-06", "2024-11-08", 1,
    "ca", "2024-11-13", "2024-11-15", 2,
    "ca", "2024-11-20", "2024-11-22", 3,
    "tx", "2024-11-06", "2024-11-08", 4,
    "tx", "2024-11-13", "2024-11-15", 5,
    "tx", "2024-11-20", "2024-11-22", 6
  ) %>%
    bind_rows(rows) %>%
    mutate(time_value = as.Date(time_value), version = as.Date(version)) %>%
    as_epi_archive(versions_end = as.Date("2024-12-01"), compactify = TRUE)
}

test_that("asof snapshot passes version faithfulness on honest data", {
  snapshot <- make_forecast_snapshot(
    snapshot_test_archive(),
    forecast_date = as.Date("2024-11-16"),
    generation_date = as.Date("2024-11-16")
  )
  expect_equal(max(snapshot$time_value), as.Date("2024-11-13"))
  expect_equal(attributes(snapshot)$metadata$as_of, as.Date("2024-11-16"))
})

test_that("asof snapshot aborts when a future observation leaks through", {
  # Published (version) before the generation date but observed (time_value)
  # after it: epix_as_of keeps the row, the faithfulness assert must not.
  leaky <- tibble(
    geo_value = "ca",
    time_value = "2024-11-27",
    version = "2024-11-10",
    value = 7
  )
  expect_error(
    make_forecast_snapshot(
      snapshot_test_archive(leaky),
      forecast_date = as.Date("2024-11-16"),
      generation_date = as.Date("2024-11-16")
    ),
    "time_value after generation_date"
  )
})

test_that("cheating snapshot keeps finalized values but not future time_values", {
  leaky <- tibble(
    geo_value = "ca",
    time_value = "2024-11-27",
    version = "2024-11-10",
    value = 7
  )
  snapshot <- make_forecast_snapshot(
    snapshot_test_archive(leaky),
    forecast_date = as.Date("2024-11-16"),
    generation_date = as.Date("2024-11-16"),
    as_of_policy = "cheating"
  )
  # finalized values (version past generation_date) are the point of cheating...
  expect_equal(snapshot %>% filter(time_value == as.Date("2024-11-13")) %>% pull(value), c(2, 5))
  # ...but rows dated at/after the generation date still must not appear
  expect_lt(max(snapshot$time_value), as.Date("2024-11-16"))
})

test_that("forecast_date after generation_date is rejected", {
  expect_error(
    make_forecast_snapshot(
      snapshot_test_archive(),
      forecast_date = as.Date("2024-11-20"),
      generation_date = as.Date("2024-11-16")
    ),
    "never precede"
  )
})

# fmt: skip
archive_substitutions_csv <- function() {
  path <- withr::local_tempfile(fileext = ".csv", .local_envir = parent.frame())
  readr::write_csv(
    tribble(
      ~geo_value, ~forecast_date, ~time_value, ~value,
      "ca", "2024-11-23", "2024-11-20", 30,
      "ca", "2024-11-23", "2024-11-13", 20,
      "tx", "2024-11-30", "2024-11-20", 60
    ),
    path
  )
  path
}

# fmt: skip
revised_test_archive <- function() {
  snapshot_test_archive(tibble(geo_value = "ca", time_value = "2024-11-13", version = "2024-11-22", value = 2.5))
}

test_that("archive substitutions replace values at the latest retained version only", {
  out <- make_forecast_archive_snapshot(
    revised_test_archive(),
    forecast_date = as.Date("2024-11-20"),
    generation_date = as.Date("2024-11-23"),
    substitutions = c(value = archive_substitutions_csv())
  )
  latest <- out %>% epix_as_of(as.Date("2024-11-22")) %>% arrange(geo_value, time_value)
  expect_equal(latest %>% filter(geo_value == "ca") %>% pull(value), c(1, 20, 30))
  # tx's substitution is for another generation date
  expect_equal(latest %>% filter(geo_value == "tx") %>% pull(value), c(4, 5, 6))
  # earlier vintages (the training history) stay as reported
  earlier <- out %>% epix_as_of(as.Date("2024-11-15"))
  expect_equal(earlier %>% filter(geo_value == "ca") %>% pull(value), c(1, 2))
  # no phantom version and no duplicated keys
  expect_equal(max(out$DT$version), as.Date("2024-11-22"))
  expect_equal(anyDuplicated(out$DT, by = key_colnames(out)), 0L)
  expect_equal(out$versions_end, as.Date("2024-11-23"))
  expect_equal(archive_forecast_date(out), as.Date("2024-11-20"))
})

test_that("archive substitutions keep other keys and touch every source at the key", {
  archive <- revised_test_archive()$DT %>%
    as_tibble() %>%
    mutate(source = "nhsn") %>%
    as_epi_archive(other_keys = "source", versions_end = as.Date("2024-12-01"))
  out <- make_forecast_archive_snapshot(
    archive,
    forecast_date = as.Date("2024-11-20"),
    generation_date = as.Date("2024-11-23"),
    substitutions = c(value = archive_substitutions_csv())
  )
  expect_equal(out$other_keys, "source")
  latest <- out %>% epix_as_of(as.Date("2024-11-22"))
  expect_equal(latest %>% filter(geo_value == "ca", time_value == as.Date("2024-11-20")) %>% pull(value), 30)
})

test_that("archive snapshot without matching substitutions is unchanged", {
  plain <- make_forecast_archive_snapshot(
    revised_test_archive(),
    forecast_date = as.Date("2024-11-13"),
    generation_date = as.Date("2024-11-16")
  )
  substituted <- make_forecast_archive_snapshot(
    revised_test_archive(),
    forecast_date = as.Date("2024-11-13"),
    generation_date = as.Date("2024-11-16"),
    substitutions = c(value = archive_substitutions_csv())
  )
  expect_identical(substituted, plain)
})

test_that("nssp substitutions dated by Saturday land on the Wednesday-shifted week", {
  path <- withr::local_tempfile(fileext = ".csv")
  readr::write_csv(
    tibble(geo_value = "ca", forecast_date = "2024-11-23", time_value = "2024-11-23", value = 2.31),
    path
  )
  archive <- revised_test_archive()$DT %>%
    as_tibble() %>%
    mutate(source = "nssp") %>%
    as_epi_archive(other_keys = "source", versions_end = as.Date("2024-12-01"))
  snapshot <- make_forecast_snapshot(
    archive,
    forecast_date = as.Date("2024-11-20"),
    generation_date = as.Date("2024-11-23"),
    substitutions = c(value = path)
  )
  archive_snapshot <- make_forecast_archive_snapshot(
    archive,
    forecast_date = as.Date("2024-11-20"),
    generation_date = as.Date("2024-11-23"),
    substitutions = c(value = path)
  )
  ca_week <- \(df) df %>% filter(geo_value == "ca", time_value == as.Date("2024-11-20")) %>% pull(value)
  expect_equal(ca_week(snapshot), 2.31)
  expect_equal(ca_week(archive_snapshot %>% epix_as_of(as.Date("2024-11-22"))), 2.31)
})

test_that("substitutions apply per named column, nhsn to value and nssp to nssp", {
  nssp_path <- withr::local_tempfile(fileext = ".csv")
  readr::write_csv(
    tibble(geo_value = "tx", forecast_date = "2024-11-23", time_value = "2024-11-23", value = 2.31),
    nssp_path
  )
  merged <- revised_test_archive()$DT %>%
    as_tibble() %>%
    mutate(nssp = value / 10) %>%
    as_epi_archive(versions_end = as.Date("2024-12-01"))
  substitutions <- c(value = archive_substitutions_csv(), nssp = nssp_path)
  archive_out <- make_forecast_archive_snapshot(
    merged,
    forecast_date = as.Date("2024-11-20"),
    generation_date = as.Date("2024-11-23"),
    substitutions = substitutions
  ) %>%
    epix_as_of(as.Date("2024-11-22"))
  snapshot_out <- make_forecast_snapshot(
    merged,
    forecast_date = as.Date("2024-11-20"),
    generation_date = as.Date("2024-11-23"),
    substitutions = substitutions
  )
  for (out in list(archive_out, snapshot_out)) {
    week <- out %>% filter(time_value == as.Date("2024-11-20")) %>% arrange(geo_value)
    expect_equal(week$value, c(30, 6))
    expect_equal(week$nssp, c(0.3, 2.31))
  }
})

test_that("unnamed substitutions abort rather than silently do nothing", {
  expect_error(
    make_forecast_archive_snapshot(
      revised_test_archive(),
      forecast_date = as.Date("2024-11-20"),
      generation_date = as.Date("2024-11-23"),
      substitutions = archive_substitutions_csv()
    ),
    "must be named"
  )
})
