local_order_store <- function(env = parent.frame()) {
  local_stamp_state(.local_envir = env)
  local_st_opts(
    versioning = "content", retain_versions = Inf, .local_envir = env
  )
  st_init(withr::local_tempdir(.local_envir = env), verbose = FALSE)
}

# Each later value has an earlier date unless the test sets a different clock.
save_at <- function(value, file = "x.rds", day = 10L - value) {
  clock <- sprintf("2020-01-%02dT12:00:00.000000Z", day)
  local_mocked_bindings(.st_now_utc = function() clock)
  st_save(value, file, verbose = FALSE)$version_id
}

test_that("reads follow the last save when the clock steps back", {
  local_order_store()
  ids <- save_at(1L)
  for (i in 2:3) {
    ids <- c(ids, save_at(i))
    expect_identical(st_versions("x.rds")$version_id, rev(ids))
    expect_identical(st_latest("x.rds"), ids[i])
    expect_identical(st_load("x.rds", verbose = FALSE), i)
    expect_identical(st_load("x.rds", version = 0, verbose = FALSE), i)
    expect_identical(st_load("x.rds", version = -1, verbose = FALSE), i - 1L)
    expect_identical(st_load_version("x.rds", ids[1], verbose = FALSE), 1L)
    expect_identical(st_catalog_query()$version_id, ids[i])
  }
})

test_that("equal times preserve save order and numbers stay internal", {
  local_order_store()
  expect_false("save_number" %in% names(st_versions("x.rds")))
  ids <- vapply(1:4, save_at, character(1), day = 1L)
  expect_identical(st_versions("x.rds")$version_id, rev(ids))
  expect_false("save_number" %in% names(st_versions("x.rds")))
  expect_false("save_number" %in% names(st_versions("missing.rds")))
  expect_false("save_number" %in% names(st_catalog_query()))
  expect_identical(.st_catalog_read()$versions$save_number, 1:4)
})

test_that("batch notes may arrive out of order even when the clock steps back", {
  local_order_store()
  first <- save_at(1L)
  st_batch_start("default")
  ids <- c(first, vapply(2:4, save_at, character(1)))
  expect_identical(st_versions("x.rds")$version_id, rev(ids))
  notes <- st_batch_take()
  st_batch_finish(notes[c(3, 1, 2)])
  expect_identical(st_versions("x.rds")$version_id, rev(ids))
  expect_identical(st_catalog_query()$version_id, ids[4])
  last <- save_at(5L)
  expect_identical(st_latest("x.rds"), last)
  expect_identical(.st_catalog_read()$versions$save_number[5], 5L)
})

test_that("a catalog without save numbers can be read, pruned and extended", {
  local_order_store()
  oldest <- save_at(0L, day = 1L)
  ids <- vapply(1:2, save_at, character(1))
  catalog <- .st_catalog_read()
  if ("save_number" %in% names(catalog$versions)) {
    catalog$versions$save_number <- NULL
  }
  .st_catalog_write(catalog)
  expect_identical(st_versions("x.rds")$version_id, c(ids, oldest))
  st_prune_versions(policy = 2, dry_run = FALSE)
  expect_identical(st_versions("x.rds")$version_id, ids)
  third <- save_at(3L)
  expect_identical(st_versions("x.rds")$version_id, c(third, ids))
  expect_identical(st_load("x.rds", version = -1, verbose = FALSE), 1L)
  expect_identical(.st_catalog_read()$versions$save_number, c(NA, NA, 1L))
})

# An older stamp appends a row without a number to a numbered catalog.
save_with_older_stamp <- function() {
  ids <- vapply(1:3, save_at, character(1))
  catalog <- .st_catalog_read()
  data.table::set(catalog$versions, 3L, "save_number", NA_integer_)
  .st_catalog_write(catalog)
  ids
}

test_that("an older writer restores time order until a new numbered save", {
  local_order_store()
  ids <- save_with_older_stamp()
  expect_identical(st_versions("x.rds")$version_id, ids)
  fourth <- save_at(4L)
  expect_identical(st_versions("x.rds")$version_id, c(fourth, ids))
  expect_identical(.st_catalog_read()$versions$save_number, c(1L, 2L, NA, 3L))
})

test_that("removing the last unnumbered row restores the known save order", {
  local_order_store()
  ids <- save_with_older_stamp()
  expect_identical(st_versions("x.rds")$version_id, ids)
  st_prune_versions(policy = 2, dry_run = FALSE)
  expect_identical(st_versions("x.rds")$version_id, ids[2:1])
  expect_identical(st_catalog_query()$version_id, ids[2])
  st_prune_versions(policy = 1, dry_run = FALSE)
  expect_identical(st_versions("x.rds")$version_id, ids[2])
  expect_identical(st_catalog_query()$version_id, ids[2])
})

test_that("pruning by count keeps the last saves of the selected file", {
  local_order_store()
  ids <- vapply(1:3, save_at, character(1))
  other <- vapply(1:2, save_at, character(1), file = "other.rds")
  expect_identical(.st_catalog_read()$versions$save_number, c(1:3, 1:2))
  for (n in 2:1) {
    st_prune_versions("x.rds", policy = n, dry_run = FALSE)
    expect_identical(st_versions("x.rds")$version_id, ids[3:(4 - n)])
    expect_identical(st_versions("other.rds")$version_id, rev(other))
    rows <- st_catalog_query()
    expect_identical(rows$version_id[basename(rows$path) == "x.rds"], ids[3])
    other_id <- rows$version_id[basename(rows$path) == "other.rds"]
    expect_identical(other_id, other[2])
  }
})

test_that("a days policy keeps the last save even outside the time window", {
  local_order_store()
  recent <- st_save(1L, "x.rds", verbose = FALSE)$version_id
  old <- save_at(2L)
  last <- save_at(3L)
  removed <- st_prune_versions(policy = list(days = 2), dry_run = FALSE)
  expect_identical(removed$version_id, old)
  expect_identical(st_versions("x.rds")$version_id, c(last, recent))
  expect_identical(st_catalog_query()$version_id, last)
})

test_that("the order of one file does not depend on another file", {
  local_order_store()
  ids <- vapply(1:2, save_at, character(1))
  other <- vapply(1:2, save_at, character(1), file = "other.rds")
  # An older stamp wrote the last row of the other file.
  catalog <- .st_catalog_read()
  data.table::set(catalog$versions, 4L, "save_number", NA_integer_)
  .st_catalog_write(catalog)
  st_prune_versions(policy = 1, dry_run = FALSE)
  expect_identical(st_versions("x.rds")$version_id, ids[2])
  expect_identical(st_versions("other.rds")$version_id, other[1])
})

have_snapshots <- function(ids) {
  folders <- vapply(ids, function(id) {
    as.character(.st_version_dir("x.rds", id))
  }, character(1))
  all(dir.exists(folders))
}

test_that("pruning neither counts nor deletes a row without a time", {
  cases <- expand.grid(
    numbers = c("all", "none", "not the corrupt row"), corrupt = c(1L, 4L),
    time = c(NA, ""), keep = 2:1, stringsAsFactors = FALSE
  )
  for (case in split(cases, seq_len(nrow(cases)))) {
    local_order_store()
    # The clock steps back only when every good row has a number.
    day <- if (case$numbers == "none") 1:4 else 9:6
    ids <- mapply(save_at, 1:4, day = day)
    catalog <- .st_catalog_read()
    data.table::set(catalog$versions, case$corrupt, "created_at", case$time)
    if (case$numbers == "none") {
      catalog$versions$save_number <- NULL
    } else if (case$numbers != "all") {
      data.table::set(catalog$versions, case$corrupt, "save_number", NA_integer_)
    }
    .st_catalog_write(catalog)
    good <- rev(ids[-case$corrupt])
    listed <- suppressWarnings(st_versions("x.rds")$version_id)
    expect_identical(listed, good)

    # Pruning works on that list. The corrupt row and its snapshot stay.
    removed <- st_prune_versions(policy = case$keep, dry_run = FALSE)
    expect_setequal(removed$version_id, good[-seq_len(case$keep)])
    kept <- c(good[seq_len(case$keep)], ids[case$corrupt])
    expect_setequal(.st_catalog_read()$versions$version_id, kept)
    expect_true(have_snapshots(kept))
    listed <- suppressWarnings(st_versions("x.rds")$version_id)
    expect_identical(listed, good[seq_len(case$keep)])
    pointer <- .st_catalog_read()$artifacts$latest_version_id
    expect_identical(pointer, good[1])
  }
})

test_that("pruning deletes nothing from a file whose rows all lack a time", {
  local_order_store()
  ids <- vapply(1:3, save_at, character(1))
  other <- vapply(1:2, save_at, character(1), file = "other.rds")
  catalog <- .st_catalog_read()
  data.table::set(catalog$versions, 1:3, "created_at", NA_character_)
  .st_catalog_write(catalog)
  for (policy in list(1, list(days = 1))) {
    st_prune_versions(policy = policy, dry_run = FALSE)
    left <- .st_catalog_read()$versions$version_id
    expect_identical(left, c(ids, other[2]))
    expect_true(have_snapshots(ids))
  }
})
