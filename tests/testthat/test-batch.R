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

  # Only the destination reports a wrong size.
  real_size <- file.size
  local_mocked_bindings(file.size = function(path) {
    if (identical(path, to)) 1 else real_size(path)
  }, .package = "base")
  expect_error(.st_copy_file(from, to), "is not complete")
})

test_that("a short read of data or either sidecar leaves no version or note", {
  store <- local_batch_store()
  st_opts(meta_format = "both")
  st_batch_start(store$alias)
  for (part in c("artifact", "json", "qs2")) {
    file <- paste0(part, ".rds")
    source <- if (part == "artifact") {
      .st_artifact_path(file, store$alias)
    } else {
      .st_sidecar_path(file, part, store$alias)
    }
    first <- TRUE
    short_read <- function(con, what, n, ...) {
      if (summary(con)$description == source) {
        if (!first) return(raw())
        first <<- FALSE
        n <- 6L
      }
      readBin(con, what, n, ...)
    }
    copy <- audit_local_function(.st_copy_file,
      bindings = list(readBin = short_read))
    saved <- local({
      local_audit_binding(".st_copy_file", copy)
      st_save(1:5, file, alias = store$alias, verbose = FALSE)
    })
    expect_false(first)
    expect_match(saved$error %||% "", "is not complete")
    versions <- dirname(.st_version_dir(file, "id", store$alias))
    expect_length(list.dirs(versions, recursive = FALSE), 0L)
    expect_length(st_batch_take(), 0L)
  }
  expect_identical(st_batch_finish(), 0L)
})

test_that("a copy fails if the source size is unknown", {
  root <- withr::local_tempdir()
  from <- file.path(root, "from")
  writeLines("data", from)
  copy <- audit_local_function(.st_copy_file, bindings = list(
    file.size = function(path) {
      if (identical(path, from)) NA_real_ else file.size(path)
    }
  ))
  expect_error(copy(from, file.path(root, "to")), "is not complete")
})

test_that("a new batch file has no final name until the writer finishes", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  target <- .st_artifact_path("new.csv", store$alias)
  .st_write_atomic(1:2, target, function(obj, path) {
    writeLines("half", path)
    expect_false(file.exists(target))
    writeLines("whole", path)
  })
  expect_identical(readLines(target), "whole")
  st_batch_finish()
})

test_that("a failed batch writer leaves no new file behind", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  target <- .st_artifact_path("new.csv", store$alias)
  expect_error(.st_write_atomic(1, target, function(obj, path) {
    writeLines("half", path)
    stop("the drive went away")
  }), "the drive went away")
  expect_false(file.exists(target))
  expect_length(list.files(dirname(target), all.files = TRUE, no.. = TRUE), 0L)
  st_batch_finish()
})

test_that("a missed existence check cannot cost the old live file", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  target <- .st_artifact_path("parent.rds", store$alias)
  original <- readBin(target, "raw", n = file.size(target))
  hidden <- FALSE
  write <- audit_local_function(.st_write_atomic, bindings = list(
    file.exists = function(path) {
      if (!hidden && path == target) {
        hidden <<- TRUE
        return(FALSE)
      }
      file.exists(path)
    }
  ))
  expect_error(write(1, target, function(obj, path) {
    writeLines("half", path)
    stop("write failed")
  }, overwrite = TRUE), "write failed")
  expect_true(file.exists(target))
  if (file.exists(target)) {
    expect_identical(readBin(target, "raw", n = file.size(target)), original)
  }
  st_batch_finish()
})

# One note from a worker and one still held by the parent.
batch_pair <- function(env = parent.frame()) {
  local_stamp_state(env)
  root <- withr::local_tempdir(.local_envir = env)
  for (alias in c("first", "second")) {
    st_init(file.path(root, alias), alias = alias, verbose = FALSE)
    st_save(0, "old.rds", alias = alias, verbose = FALSE)
  }
  st_batch_start(c("first", "second"))
  st_save(1, "new.rds", alias = "first", verbose = FALSE)
  notes <- st_batch_take()
  st_save(2, "new.rds", alias = "second", verbose = FALSE)
  notes
}

batch_disk <- function(alias) {
  .st_read_qs2(.st_catalog_path(alias))
}

test_that("a missing second catalog stops all writes and keeps both notes", {
  notes <- batch_pair()
  notes <- c(notes, st_batch_take())
  second <- .st_catalog_path("second")
  real_exists <- fs::file_exists
  hidden <- FALSE
  local_mocked_bindings(file_exists = function(path, ...) {
    if (!hidden && identical(as.character(path), as.character(second))) {
      hidden <<- TRUE
      return(FALSE)
    }
    real_exists(path, ...)
  }, .package = "fs")
  expect_error(st_batch_finish(notes), "second(.|\n)*kept(.|\n)*st_batch_finish")
  expect_true(hidden)
  expect_equal(nrow(batch_disk("first")$versions), 1L)
  expect_equal(nrow(batch_disk("second")$versions), 1L)
  expect_identical(st_batch_finish(), 2L)
  for (alias in c("first", "second")) {
    expect_equal(nrow(batch_disk(alias)$versions), 2L)
    expect_identical(st_load("old.rds", version = 0, alias = alias, verbose = FALSE), 0)
  }
})

test_that("worker notes and local notes are both recorded", {
  notes <- batch_pair()
  expect_identical(st_batch_finish(notes), 2L)
  expect_equal(nrow(batch_disk("first")$versions), 2L)
  expect_equal(nrow(batch_disk("second")$versions), 2L)
})

test_that("a changed store ID stops the batch and the notes can be taken", {
  store <- local_batch_store()
  catalog <- batch_disk(store$alias)
  catalog$store_id <- "original"
  .st_catalog_write(catalog, store$alias)
  st_batch_start(store$alias)
  st_save(1, "new.rds", alias = store$alias, verbose = FALSE)
  catalog$store_id <- "another"
  .st_catalog_write(catalog, store$alias)
  expect_error(st_batch_finish(), "kept")
  expect_equal(nrow(batch_disk(store$alias)$versions), 1L)
  expect_length(st_batch_take(), 1L)
  expect_length(st_batch_take(), 0L)
  expect_identical(st_batch_finish(), 0L)
})

test_that("a second check under the lock protects a partial batch retry", {
  notes <- batch_pair()
  notes <- c(notes, st_batch_take())
  second <- .st_catalog_path("second")
  original <- batch_disk("second")
  lock <- .st_with_lock
  damaged <- FALSE
  local_mocked_bindings(.st_with_lock = function(path, expr) {
    lock(path, {
      if (!damaged && dirname(path) == dirname(second)) {
        damaged <<- TRUE
        .st_catalog_write(.st_catalog_empty(), "second")
      }
      force(expr)
    })
  })
  expect_error(st_batch_finish(notes), "kept")
  expect_true(damaged)
  expect_equal(nrow(batch_disk("first")$versions), 2L)
  expect_equal(nrow(batch_disk("second")$versions), 0L)
  .st_catalog_write(original, "second")
  expect_identical(st_batch_finish(notes), 1L)
  for (alias in c("first", "second")) {
    versions <- batch_disk(alias)$versions
    expect_equal(nrow(versions), 2L)
    expect_identical(anyDuplicated(versions$version_id), 0L)
  }
})

test_that("a write failure keeps all notes for a retry without arguments", {
  notes <- batch_pair()
  notes <- c(notes, st_batch_take())
  write <- .st_catalog_write
  failed <- FALSE
  local_mocked_bindings(.st_catalog_write = function(cat, alias) {
    if (!failed && alias == "second") {
      failed <<- TRUE
      stop("drive unavailable")
    }
    write(cat, alias)
  })
  expect_error(st_batch_finish(notes), "drive unavailable")
  expect_equal(nrow(batch_disk("first")$versions), 2L)
  expect_identical(st_batch_finish(), 1L)
  expect_equal(nrow(batch_disk("first")$versions), 2L)
  expect_equal(nrow(batch_disk("second")$versions), 2L)
})

test_that("an outside note is refused before any catalog is written", {
  notes <- batch_pair()
  st_init(withr::local_tempdir(), alias = "third", verbose = FALSE)
  other <- notes[[1L]]
  other$alias <- "third"
  expect_error(st_batch_finish(c(notes, list(other))), "third")
  expect_equal(nrow(batch_disk("first")$versions), 1L)
  expect_equal(nrow(batch_disk("second")$versions), 1L)
  expect_false(file.exists(.st_catalog_path("third")))
  expect_length(st_batch_take(), 3L)
})

test_that("two aliases share one catalog and duplicate notes count once", {
  store <- local_batch_store()
  other <- paste0(store$alias, "_other")
  st_init(store$root, alias = other, verbose = FALSE)
  writes <- 0L
  write <- .st_catalog_write
  local_mocked_bindings(.st_catalog_write = function(...) {
    writes <<- writes + 1L
    write(...)
  })
  st_batch_start(c(store$alias, other))
  first <- st_save(1, "new.rds", alias = store$alias, verbose = FALSE)
  second <- st_save(2, "new.rds", alias = other, verbose = FALSE)
  notes <- st_batch_take()
  expect_identical(st_batch_finish(c(notes, notes)), 2L)
  expect_identical(writes, 1L)
  expect_identical(st_latest("new.rds", alias = store$alias), second$version_id)
  versions <- st_versions("new.rds", alias = other)
  expect_equal(nrow(versions), 2L)
  expect_setequal(versions$version_id, c(first$version_id, second$version_id))
})

# Stop a real save without running on.exit(), using the same stamp as the test.
stop_batch_save <- function(store, file, request = NULL, mid_write = FALSE) {
  scratch <- withr::local_tempdir()
  script <- file.path(scratch, "stop.R")
  input <- file.path(scratch, "input.rds")
  package <- getNamespaceInfo(asNamespace("stamp"), "path")
  saveRDS(list(libs = .libPaths(), package = package, store = store,
    file = file, request = request, mid_write = mid_write), input)
  child <- function() {
    x <- readRDS(commandArgs(trailingOnly = TRUE)[[1L]])
    .libPaths(x$libs)
    if (file.exists(file.path(x$package, "Meta", "package.rds"))) {
      library(stamp, lib.loc = dirname(x$package))
    } else {
      pkgload::load_all(x$package)
    }
    alias <- x$store$alias
    st_opts_reset()
    st_init(x$store$root, alias = alias, verbose = FALSE)
    st_batch_start(alias)
    if (x$mid_write) {
      st_register_format("rds", readRDS, function(obj, path, ...) {
        writeLines("half", path)
        quit(save = "no", status = 0L, runLast = FALSE)
      })
    } else {
      testthat::local_mocked_bindings(.st_catalog_record_version = function(...) {
        quit(save = "no", status = 0L, runLast = FALSE)
      }, .package = "stamp")
    }
    st_save(2, x$file, request = x$request, alias = alias, verbose = FALSE)
    stop("The save did not reach the interruption")
  }
  dput(body(child), script)
  output <- system2(file.path(R.home("bin"), "Rscript"),
    c("--vanilla", shQuote(script), shQuote(input)), stdout = TRUE, stderr = TRUE)
  expect_null(attr(output, "status"), info = paste(output, collapse = "\n"))
}

test_that("stopping R during a write hides the partial file and allows retry", {
  store <- local_batch_store()
  stop_batch_save(store, "new.rds", mid_write = TRUE)
  expect_false(file.exists(.st_artifact_path("new.rds", store$alias)))
  expect_true(is.na(st_latest("new.rds", alias = store$alias)))
  expect_identical(st_load("parent.rds", version = 0, alias = store$alias,
    verbose = FALSE), 0)
  saved <- st_save(2, "new.rds", alias = store$alias, verbose = FALSE)
  expect_identical(st_latest("new.rds", alias = store$alias), saved$version_id)
  expect_identical(st_load("new.rds", version = 0, alias = store$alias,
    verbose = FALSE), 2)
})

test_that("an ordinary save retries after R stops before recording", {
  store <- local_batch_store()
  old <- store$parents[[1L]]$version_id
  stop_batch_save(store, "parent.rds")
  expect_identical(st_load("parent.rds", alias = store$alias, verbose = FALSE), 2)
  expect_identical(st_latest("parent.rds", alias = store$alias), old)
  saved <- st_save(2, "parent.rds", alias = store$alias, verbose = FALSE)
  expect_false(identical(saved$version_id, old))
  expect_identical(st_latest("parent.rds", alias = store$alias), saved$version_id)
  expect_identical(st_load("parent.rds", version = old, alias = store$alias,
    verbose = FALSE), 0)
  expect_identical(st_load("parent.rds", version = 0, alias = store$alias,
    verbose = FALSE), 2)
})

test_that("a request refuses an unrecorded change until restore and retry", {
  store <- local_batch_store()
  request <- list(schema = 1L, path = file.path(store$root, "value.rds"),
    root = TRUE, parents = list(), required_components = "calculation",
    components = list(calculation = list(hash = "0123456789abcdef",
      algorithm = "siphash13", schema = "v1")),
    semantic_schema = NULL, semantic = list(), format = "rds")
  save <- function(x) {
    st_save(x, "value.rds", alias = store$alias, request = request,
      verbose = FALSE)
  }
  old <- save(1)$version_id
  stop_batch_save(store, "value.rds", request)
  expect_identical(st_load("value.rds", alias = store$alias, verbose = FALSE), 2)
  expect_error(save(2), "Current storage disagrees with the retained version")
  expect_identical(st_latest("value.rds", alias = store$alias), old)
  expect_identical(st_load("value.rds", version = old, alias = store$alias,
    verbose = FALSE), 1)
  expect_identical(st_restore("value.rds", version = 0, alias = store$alias,
    verbose = FALSE), 1)
  saved <- save(2)
  expect_identical(st_latest("value.rds", alias = store$alias), saved$version_id)
  expect_identical(st_load("value.rds", version = 0, alias = store$alias,
    verbose = FALSE), 2)
})
