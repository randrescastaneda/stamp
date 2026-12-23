# One empty store with a parent file in it.
local_batch_store <- function(env = parent.frame()) {
  old_opts <- st_opts_get()
  root <- withr::local_tempdir(.local_envir = env)
  alias <- paste0("batch_", basename(root))
  withr::defer(
    {
      st_state_set(batch = NULL)
      suppressMessages(do.call(st_opts, old_opts))
    },
    envir = env
  )
  st_opts_reset()
  st_init(root, alias = alias, verbose = FALSE)
  parent <- st_save(0, "parent.rds", alias = alias, verbose = FALSE)
  list(
    alias = alias,
    root = root,
    parents = list(list(path = parent$path, version_id = parent$version_id))
  )
}

test_that("a batch records every save with one catalog write", {
  store <- local_batch_store()
  writes <- 0L
  write_catalog <- .st_catalog_write
  local_mocked_bindings(.st_catalog_write = function(...) {
    writes <<- writes + 1L
    write_catalog(...)
  })

  st_batch_start(store$alias)
  saved <- lapply(1:3, function(i) {
    st_save(
      i, sprintf("value-%d.rds", i),
      alias = store$alias, parents = store$parents, verbose = FALSE
    )
  })
  # The same process sees its own saves; the store does not have them yet.
  expect_identical(
    st_latest("value-2.rds", alias = store$alias), saved[[2L]]$version_id
  )
  expect_identical(writes, 0L)
  expect_identical(st_batch_finish(), 3L)
  expect_identical(writes, 1L)

  for (i in 1:3) {
    file <- sprintf("value-%d.rds", i)
    expect_identical(
      st_latest(file, alias = store$alias), saved[[i]]$version_id
    )
    expect_identical(st_load(file, alias = store$alias, verbose = FALSE), i)
    expect_false(st_is_stale(file, alias = store$alias))
  }
  children <- st_children("parent.rds", alias = store$alias)
  expect_identical(nrow(children), 3L)
})

test_that("a batch keeps the history of a file and skips an equal object", {
  store <- local_batch_store()
  first <- st_save(1, "value.rds", alias = store$alias, verbose = FALSE)

  st_batch_start(store$alias)
  same <- st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  expect_true(same$skipped)
  second <- st_save(2, "value.rds", alias = store$alias, verbose = FALSE)
  third <- st_save(3, "value.rds", alias = store$alias, verbose = FALSE)
  expect_identical(st_batch_finish(), 2L)

  versions <- st_versions("value.rds", alias = store$alias)
  expect_setequal(
    versions$version_id,
    c(first$version_id, second$version_id, third$version_id)
  )
  expect_identical(
    st_latest("value.rds", alias = store$alias), third$version_id
  )
  expect_identical(
    st_load(
      "value.rds", version = second$version_id,
      alias = store$alias, verbose = FALSE
    ),
    2
  )
})

test_that("other processes save and the one that opened the batch records", {
  skip_on_os("windows")
  store <- local_batch_store()

  st_batch_start(store$alias)
  results <- parallel::mclapply(1:6, function(i) {
    saved <- st_save(
      i, sprintf("value-%d.rds", i), alias = store$alias, verbose = FALSE
    )
    list(version_id = saved$version_id, entries = st_batch_take())
  }, mc.cores = 3L)
  entries <- unlist(
    lapply(results, function(result) result$entries),
    recursive = FALSE
  )
  expect_identical(st_batch_finish(entries), 6L)

  latest <- vapply(1:6, function(i) {
    st_latest(sprintf("value-%d.rds", i), alias = store$alias)
  }, character(1))
  expect_identical(
    latest, vapply(results, function(result) result$version_id, character(1))
  )
  expect_identical(nrow(st_catalog_query(store$alias)), 7L)
})

test_that("a batch that never finished loses no later save", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  # The session ended here.
  st_state_set(batch = NULL)
  expect_true(is.na(st_latest("value.rds", alias = store$alias)))

  saved <- st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  expect_identical(
    st_latest("value.rds", alias = store$alias), saved$version_id
  )
  expect_identical(
    st_load("value.rds", alias = store$alias, verbose = FALSE), 1
  )
})

test_that("a batch refuses what it cannot do", {
  store <- local_batch_store()
  expect_error(st_batch_finish(), "No batch is open")
  expect_identical(st_batch_take(), list())

  st_batch_start(store$alias)
  expect_error(st_batch_start(store$alias), "already open")
  st_batch_finish()

  st_opts(retain_versions = 1)
  expect_error(st_batch_start(store$alias), "retain_versions")
})

test_that("in a batch only the files of its stores go without a lock", {
  root <- withr::local_tempdir()
  st_init(file.path(root, "inside"), alias = "batch_inside", verbose = FALSE)
  st_init(file.path(root, "outside"), alias = "batch_outside", verbose = FALSE)
  file_in <- function(alias, name) {
    file.path(st_alias_get(alias)$root, name)
  }
  expect_false(.st_batch_holds(file_in("batch_inside", "a.qs2")))

  st_batch_start("batch_inside")
  expect_true(.st_batch_holds(file_in("batch_inside", "a.qs2")))
  expect_false(.st_batch_holds(file_in("batch_inside", ".stamp/catalog.lock")))
  expect_false(.st_batch_holds(file_in("batch_outside", "a.qs2")))
  st_batch_finish()
  expect_false(.st_batch_holds(file_in("batch_inside", "a.qs2")))
})

test_that("a version copy that is cut short stops the save", {
  root <- withr::local_tempdir()
  from <- file.path(root, "from")
  to <- file.path(root, "to")
  bytes <- as.raw(rep(0:255, 100))
  writeBin(bytes, from)
  .st_copy_file(from, to)
  expect_identical(readBin(to, "raw", n = 1e6), bytes)

  # An empty file and a file that exists already.
  writeBin(raw(), from)
  .st_copy_file(from, to)
  expect_identical(file.size(to), 0)

  local_mocked_bindings(file.size = function(...) 1, .package = "base")
  expect_error(.st_copy_file(from, to), "is not complete")
})

test_that("in a batch a new file is written in place and an old one replaced", {
  root <- withr::local_tempdir()
  st_init(root, alias = "in_place", verbose = FALSE)
  moved <- character()
  local_mocked_bindings(
    file_move = function(path, new_path) {
      moved <<- c(moved, basename(new_path))
      file.rename(path, new_path)
    },
    .package = "fs"
  )

  st_batch_start("in_place")
  st_save(data.frame(x = 1), "a.qs2", alias = "in_place", verbose = FALSE)
  expect_identical(moved, character())
  st_save(data.frame(x = 2), "a.qs2", alias = "in_place", verbose = FALSE)
  expect_true("a.qs2" %in% moved)
  st_batch_finish()
  expect_identical(
    st_load("a.qs2", alias = "in_place", verbose = FALSE)$x, 2
  )

  # A writer that fails leaves no file behind.
  st_batch_start("in_place")
  target <- file.path(root, "b.qs2", "b.qs2")
  expect_error(
    .st_write_atomic(
      1, target,
      writer = function(obj, path) {
        writeLines("half", path)
        stop("the drive went away")
      }
    ),
    "the drive went away"
  )
  expect_false(file.exists(target))
  st_batch_finish()
})
