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

test_that("a nested store outside the batch keeps both locks", {
  skip_if_not_installed("filelock")
  local_stamp_state()
  root <- local_alias("outer")
  st_init(file.path(root, "inner"), alias = "inner", verbose = FALSE)
  locked <- character()
  lock <- filelock::lock
  local_mocked_bindings(lock = function(path, ...) {
    locked <<- c(locked, basename(path))
    lock(path, ...)
  }, .package = "filelock")
  st_batch_start("outer")
  st_save(1, "outside.rds", alias = "inner", verbose = FALSE)
  expect_identical(locked, c("outside.rds.lock", "catalog.lock"))
  locked <- character()
  st_save(1, "inside.rds", alias = "outer", verbose = FALSE)
  expect_length(locked, 0L)
  expect_identical(st_batch_finish(), 1L)
  expect_identical(locked, "catalog.lock")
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
  info <- fs::file_info
  hidden <- FALSE
  local_mocked_bindings(file_info = function(path, ...) {
    if (!hidden && identical(as.character(path), as.character(second))) {
      hidden <<- TRUE
      return(info(tempfile()))
    }
    info(path, ...)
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
  expect_null(st_state_get("batch"))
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
  local_mocked_bindings(.st_catalog_write = function(cat, path) {
    if (!failed && path == .st_catalog_path("second")) {
      failed <<- TRUE
      stop("drive unavailable")
    }
    write(cat, path = path)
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
  other$catalog_path <- as.character(.st_catalog_path("third"))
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

# A missing answer to one query must agree with the directory listing.
miss_catalog <- function(alias, expr, error = FALSE) {
  catalog <- as.character(.st_catalog_path(alias))
  info <- fs::file_info
  exists <- fs::file_exists
  missed <- FALSE
  miss <- function(path) {
    if (missed || !identical(as.character(path), catalog)) return(FALSE)
    missed <<- TRUE
    TRUE
  }
  local_mocked_bindings(
    file_info = function(path, ...) {
      if (!miss(path)) return(info(path, ...))
      if (error) stop("drive error")
      info(tempfile())
    },
    file_exists = function(path, ...) {
      if (miss(path)) return(FALSE)
      exists(path, ...)
    }, .package = "fs"
  )
  force(expr)
}

test_that("a listed catalog cannot disappear at batch start", {
  store <- local_batch_store()
  expect_error(miss_catalog(store$alias, st_batch_start(store$alias)),
    "try again", ignore.case = TRUE)
  expect_null(st_state_get("batch"))
  expect_equal(nrow(batch_disk(store$alias)$versions), 1L)
})

test_that("an ordinary save protects a listed catalog and reports drive errors", {
  store <- local_batch_store()
  for (error in c(FALSE, TRUE)) {
    result <- miss_catalog(store$alias, st_save(1, paste0(error, ".rds"),
      alias = store$alias, verbose = FALSE), error)
    expect_null(result$version_id)
    expect_match(result$error %||% "", if (error) "drive error" else "try again",
      ignore.case = TRUE)
    expect_identical(batch_disk(store$alias)$versions$version_id,
      store$parents[[1L]]$version_id)
  }
})

test_that("queries allow a missing state folder and writers create it first", {
  root <- local_alias("fresh")
  state <- dirname(.st_catalog_path("fresh"))
  st_state_set(disks_without_lock = as.character(fs::file_info(root)$device_id))
  unlink(state, recursive = TRUE)
  expect_true(is.na(st_latest("new.rds", alias = "fresh")))
  st_batch_start("fresh")
  expect_false(dir.exists(state))
  st_save(1, "new.rds", alias = "fresh", verbose = FALSE)
  expect_identical(st_batch_finish(), 1L)
  expect_true(file.exists(.st_catalog_path("fresh")))

  no_lock <- audit_local_function(.st_with_lock,
    bindings = list(requireNamespace = function(...) FALSE))
  empty <- file.path(root, "empty")
  expect_true(no_lock(file.path(empty, "catalog.lock"), dir.exists(empty)))
})

test_that("an empty catalog present at the start must still be there", {
  local_alias("empty")
  .st_catalog_write(.st_catalog_empty(), "empty")
  st_batch_start("empty")
  st_save(1, "new.rds", alias = "empty", verbose = FALSE)
  catalog <- .st_catalog_path("empty")
  unlink(catalog)
  expect_error(st_batch_finish(), "kept")
  expect_false(file.exists(catalog))
  expect_length(st_batch_take(), 1L)
})

test_that("a first catalog written during a partial finish must survive retry", {
  local_stamp_state()
  root <- withr::local_tempdir()
  for (alias in c("first", "second")) {
    st_init(file.path(root, alias), alias = alias, verbose = FALSE)
  }
  st_batch_start(c("first", "second"))
  for (alias in c("first", "second")) {
    st_save(1, "new.rds", alias = alias, verbose = FALSE)
  }
  local({
    write <- .st_write_qs2
    local_mocked_bindings(.st_write_qs2 = function(x, path) {
      if (dirname(path) == dirname(.st_catalog_path("second"))) stop("cut")
      write(x, path)
    })
    expect_error(st_batch_finish(), "cut")
  })
  first <- .st_catalog_path("first")
  expect_true(file.exists(first))
  unlink(first)
  expect_error(st_batch_finish(), "kept")
  expect_false(file.exists(first))
  expect_false(file.exists(.st_catalog_path("second")))
  expect_length(st_batch_take(), 2L)
})

test_that("switching the default store cannot redirect pending notes", {
  local_alias("left")
  local_alias("right")
  st_batch_start(c("left", "right"))
  st_switch("left")
  left <- st_save(1, "left.rds", verbose = FALSE)
  st_switch("right")
  right <- st_save(2, "right.rds", verbose = FALSE)
  expect_identical(st_batch_finish(), 2L)
  expect_identical(st_latest("left.rds", alias = "left"), left$version_id)
  expect_identical(st_latest("right.rds", alias = "right"), right$version_id)
  expect_true(is.na(st_latest("left.rds", alias = "right")))

  st_batch_start("default")
  saved <- st_save(3, "again.rds", verbose = FALSE)
  st_switch("left")
  expect_identical(st_batch_finish(), 1L)
  expect_identical(st_latest("again.rds", alias = "right"), saved$version_id)
})

test_that("a note with a foreign address is rejected even with a local alias", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "new.rds", alias = store$alias, verbose = FALSE)
  notes <- st_batch_take()
  notes[[1L]]$catalog_path <- file.path(store$root, "other", "catalog.qs2")
  expect_error(st_batch_finish(notes), "outside")
  expect_equal(nrow(batch_disk(store$alias)$versions), 1L)
  expect_identical(st_batch_take(), notes)
})

test_that("each chosen sidecar is required before a note is made", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  commit <- .st_version_commit_files
  local_mocked_bindings(.st_version_commit_files = function(rel_path, ...) {
    unlink(.st_sidecar_path(rel_path, missing, store$alias))
    commit(rel_path, ...)
  })
  for (format in c("json", "qs2", "both")) {
    suppressMessages(st_opts(meta_format = format))
    for (missing in if (format == "both") c("json", "qs2") else format) {
      file <- paste0(format, missing, ".rds")
      saved <- st_save(1, file, alias = store$alias, verbose = FALSE)
      expect_null(saved$version_id)
      expect_match(saved$error %||% "", "not complete")
      expect_length(st_batch_take(), 0L)
      versions <- dirname(.st_version_dir(file, "id", store$alias))
      expect_length(list.dirs(versions, recursive = FALSE), 0L)
    }
  }
  expect_identical(st_batch_finish(), 0L)
})

test_that("changing sidecar formats copies and records only the chosen files", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  formats <- c("json", "qs2", "json", "both", "qs2")
  for (i in seq_along(formats)) {
    format <- formats[[i]]
    suppressMessages(st_opts(meta_format = format))
    saved <- st_save(i, "v.rds", alias = store$alias, verbose = FALSE)
    version <- .st_version_dir("v.rds", saved$version_id, store$alias)
    wanted <- if (format == "both") c("json", "qs2") else format
    expect_setequal(list.files(version, "^sidecar"), paste0("sidecar.", wanted))
    for (ext in c("json", "qs2")) {
      live <- .st_sidecar_path("v.rds", ext, store$alias)
      expect_identical(file.exists(live), ext %in% wanted)
    }
  }
  expect_identical(st_batch_finish(), length(formats))
  expect_identical(tail(batch_disk(store$alias)$versions$sidecar_format, 5),
    formats)
})

test_that("a stale sidecar that survives removal stops the save", {
  store <- local_batch_store()
  suppressMessages(st_opts(meta_format = "json"))
  st_save(1, "old.rds", alias = store$alias, verbose = FALSE)
  suppressMessages(st_opts(meta_format = "qs2"))
  st_batch_start(store$alias)
  stale <- .st_sidecar_path("old.rds", "json", store$alias)
  writer <- audit_local_function(.st_write_sidecar,
    bindings = list(unlink = function(...) 0L))
  local_audit_binding(".st_write_sidecar", writer)
  remove <- fs::file_delete
  local_mocked_bindings(file_delete = function(path) {
    if (path != stale) remove(path)
  }, .package = "fs")
  saved <- st_save(2, "old.rds", alias = store$alias, verbose = FALSE)
  expect_true(file.exists(stale))
  expect_null(saved$version_id)
  expect_match(saved$error %||% "", "remove")
  expect_identical(st_batch_finish(), 0L)
})

test_that("the version data file appears only after metadata and parents", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  copy <- .st_copy_file
  during <- NULL
  local_mocked_bindings(.st_copy_file = function(from, to, ...) {
    if (basename(from) == "x.csv") {
      writeLines(c("x", "1"), to)
      folder <- dirname(to)
      during <<- list(
        files = list.files(folder),
        result = tryCatch(st_load_version("x.csv", basename(folder),
          alias = store$alias, verbose = FALSE), error = identity)
      )
    }
    copy(from, to, ...)
  })
  saved <- st_save(data.frame(x = 1:5), "x.csv", parents = store$parents,
    alias = store$alias, verbose = FALSE)
  expect_true("sidecar.json" %in% during$files)
  expect_true("parents.json" %in% during$files)
  expect_false("artifact" %in% during$files)
  expect_s3_class(during$result, "error")
  expect_identical(st_batch_finish(), 1L)
  expect_equal(nrow(st_load_version("x.csv", saved$version_id,
    alias = store$alias, verbose = FALSE)), 5L)
})

test_that("a batch allows pruning previews and refuses real pruning", {
  store <- local_batch_store()
  st_save(1, "parent.rds", alias = store$alias, verbose = FALSE)
  st_batch_start(store$alias)
  prune <- function(dry) {
    suppressMessages(st_prune_versions(policy = 1L, dry_run = dry,
      alias = store$alias))
  }
  expect_equal(nrow(prune(TRUE)), 1L)
  expect_error(prune(FALSE), "batch")
  expect_equal(nrow(batch_disk(store$alias)$versions), 2L)
  st_save(3, "new.rds", alias = store$alias, verbose = FALSE)
  expect_identical(st_batch_finish(), 1L)
  expect_equal(nrow(prune(FALSE)), 1L)
  expect_equal(nrow(st_versions("parent.rds", alias = store$alias)), 1L)
})

test_that("an option change cannot prune pending versions automatically", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  suppressMessages(st_opts(retain_versions = 1L))
  saved <- suppressMessages(st_save(1, "parent.rds", alias = store$alias,
    verbose = FALSE))
  expect_false(is.null(saved$version_id))
  expect_identical(batch_disk(store$alias)$versions$version_id,
    store$parents[[1L]]$version_id)
  expect_identical(st_batch_finish(), 1L)
  expect_equal(nrow(st_versions("parent.rds", alias = store$alias)), 2L)
})

# Hide one path from the direct lookups of fs, once or always.
hide_from_fs <- function(target, once = TRUE, env = parent.frame()) {
  target <- as.character(target)
  hidden <- FALSE
  hide <- function(path) {
    found <- identical(as.character(path), target) && !(once && hidden)
    if (found) hidden <<- TRUE
    found
  }
  info <- fs::file_info
  exists <- fs::dir_exists
  local_mocked_bindings(
    file_info = function(path, ...) {
      if (hide(path)) path <- paste0(path, ".hidden")
      info(path, ...)
    },
    dir_exists = function(path) if (hide(path)) FALSE else exists(path),
    .package = "fs", .env = env
  )
  function() hidden
}

test_that("a listed catalog counts whatever its capitals", {
  folder <- withr::local_tempdir()
  .st_write_qs2(.st_catalog_empty(), file.path(folder, "Catalog.qs2"))
  asked <- hide_from_fs(file.path(folder, "catalog.qs2"))
  expect_error(.st_catalog_read_disk(file.path(folder, "catalog.qs2")), "lists")
  expect_true(asked())
})

test_that("a hidden version folder does not give an old file a second ID", {
  store <- local_batch_store()
  saved <- st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  # As an earlier stamp recorded it, from another address.
  catalog <- batch_disk(store$alias)
  id <- .st_artifact_id(saved$path, store$alias)
  catalog$artifacts[artifact_id == id, path := "/other/mount/value.rds"]
  catalog$artifacts[artifact_id == id, artifact_id := "old-id"]
  catalog$versions[artifact_id == id, artifact_id := "old-id"]
  .st_catalog_write(catalog, store$alias)
  expect_identical(.st_artifact_id(saved$path, store$alias), "old-id")

  asked <- hide_from_fs(
    .st_version_dir("value.rds", saved$version_id, store$alias)
  )
  expect_error(.st_artifact_id(saved$path, store$alias), "lists")
  expect_true(asked())
  expect_identical(.st_artifact_id(saved$path, store$alias), "old-id")
})

test_that("a save whose file has no known size records nothing", {
  store <- local_batch_store()
  saved <- local({
    hide_from_fs(.st_artifact_path("value.rds", store$alias), once = FALSE)
    st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  })
  expect_match(saved$error %||% "", "size")
  expect_true(is.na(st_latest("value.rds", alias = store$alias)))
  saved <- st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  expect_equal(nrow(st_versions("value.rds", alias = store$alias)), 1L)
})

test_that("a batch refuses its store under another spelling of the address", {
  store <- local_batch_store()
  other <- paste0(store$alias, "_other")
  st_init(store$root, state_dir = ".STAMP", alias = other, verbose = FALSE)
  expect_error(st_batch_start(c(store$alias, other)), "spelling")
  expect_null(st_state_get("batch"))

  st_batch_start(store$alias)
  expect_error(
    st_save(1, "value.rds", alias = other, verbose = FALSE), "spelling"
  )
  expect_error(
    st_prune_versions(policy = 1, dry_run = FALSE, alias = other), "spelling"
  )
  expect_false(file.exists(.st_artifact_path("value.rds", store$alias)))
  expect_identical(st_batch_finish(), 0L)
})

test_that("a batch refuses a store that was never initialized", {
  local_batch_store()
  expect_error(st_batch_start("no_such_store"), "no_such_store")
  expect_null(st_state_get("batch"))
})

test_that("notes that are not one flat list are refused and not kept", {
  notes <- batch_pair()
  notes <- list(notes, st_batch_take())
  expect_error(st_batch_finish(notes), "flat list")
  expect_length(st_state_get("batch")$entries, 0L)
  expect_identical(st_batch_finish(unlist(notes, recursive = FALSE)), 2L)
})

test_that("after a failed finish nothing is saved until it is resolved", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  fail_finish <- function() {
    local_mocked_bindings(.st_catalog_write = function(...) stop("drive away"))
    expect_error(st_batch_finish(), "drive away")
  }
  fail_finish()
  expect_error(
    st_save(2, "later.rds", alias = store$alias, verbose = FALSE), "finish"
  )
  expect_false(file.exists(.st_artifact_path("later.rds", store$alias)))

  # Withdrawing closes the batch: the same object is saved again.
  notes <- st_batch_take()
  expect_length(notes, 1L)
  expect_null(st_state_get("batch"))
  st_batch_start(store$alias)
  again <- st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  expect_null(again$skipped)
  expect_error(st_batch_finish(notes), "another batch")
  fail_finish()
  expect_identical(st_batch_finish(), 1L)
  expect_identical(st_latest("value.rds", alias = store$alias), again$version_id)
})

test_that("the newest save is the latest whatever the order of the notes", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  old <- st_batch_take()
  second <- st_save(2, "value.rds", alias = store$alias, verbose = FALSE)
  expect_identical(st_batch_finish(c(st_batch_take(), old)), 2L)
  expect_identical(
    st_latest("value.rds", alias = store$alias), second$version_id
  )
  artifacts <- batch_disk(store$alias)$artifacts
  expect_identical(
    artifacts[basename(path) == "value.rds"]$latest_version_id,
    second$version_id
  )
})

test_that("an old answer about the size stops the save", {
  store <- local_batch_store()
  live <- as.character(.st_artifact_path("value.rds", store$alias))
  saved <- local({
    info <- fs::file_info
    local_mocked_bindings(file_info = function(path, ...) {
      out <- info(path, ...)
      if (identical(as.character(path), live)) out$size <- out$size - 1
      out
    }, .package = "fs")
    st_save(1:9, "value.rds", alias = store$alias, verbose = FALSE)
  })
  expect_match(saved$error %||% "", "is not complete")
  expect_true(is.na(st_latest("value.rds", alias = store$alias)))
  saved <- st_save(1:9, "value.rds", alias = store$alias, verbose = FALSE)
  versions <- st_versions("value.rds", alias = store$alias)
  expect_identical(versions$version_id, saved$version_id)
  expect_identical(versions$size_bytes, as.numeric(file.size(live)))
})

# The value that the catalog's own pointer names, as st_catalog_query() does.
batch_pointer <- function(file, alias) {
  rows <- st_catalog_query(alias)
  id <- rows$version_id[basename(rows$path) == file]
  st_load_version(file, id, alias = alias, verbose = FALSE)
}

test_that("a batch points to the last save as ordinary saves do", {
  store <- local_batch_store()
  clock <- NULL
  local_mocked_bindings(.st_now_utc = function() clock)
  clocks <- list(
    equal = rep("2026-12-23T00:00:01.000000Z", 3),
    back = sprintf("2026-12-23T00:00:%02d.000000Z", c(5, 9, 3)),
    whole = c("2026-12-23T00:00:01Z", "2026-12-23T00:00:01.500000Z",
      "2026-12-23T00:00:01.600000Z")
  )
  for (kind in names(clocks)) {
    for (batch in c(FALSE, TRUE)) {
      file <- sprintf("%s-%s.rds", kind, batch)
      if (batch) st_batch_start(store$alias)
      for (value in 1:3) {
        clock <- clocks[[kind]][[value]]
        st_save(value, file, alias = store$alias, verbose = FALSE)
      }
      if (batch) st_batch_finish(rev(st_batch_take()))
      expect_identical(batch_pointer(file, store$alias), 3L)
    }
  }
})

# Two stores: the first is written, the second fails.
batch_half_finish <- function(first, second) {
  failing <- as.character(.st_catalog_path(second$alias))
  write_catalog <- .st_catalog_write
  local_mocked_bindings(.st_catalog_write = function(cat, path, ...) {
    if (identical(as.character(path), failing)) stop("drive away")
    write_catalog(cat, path = path, ...)
  })
  expect_error(st_batch_finish(), "drive away")
  expect_true("value.rds" %in% basename(batch_disk(first$alias)$artifacts$path))
}

test_that("a note that comes late does not become the last save", {
  # Stores are written in the order of their address.
  stores <- list(local_batch_store(), local_batch_store())
  stores <- stores[order(vapply(stores, function(one) {
    as.character(.st_catalog_path(one$alias))
  }, character(1)))]
  first <- stores[[1L]]
  second <- stores[[2L]]
  st_batch_start(c(first$alias, second$alias))
  st_save(1, "value.rds", alias = first$alias, verbose = FALSE)
  early <- st_batch_take()
  st_save(2, "value.rds", alias = first$alias, verbose = FALSE)
  st_save(3, "value.rds", alias = second$alias, verbose = FALSE)
  batch_half_finish(first, second)

  expect_identical(st_batch_finish(early), 2L)
  expect_identical(batch_pointer("value.rds", first$alias), 2)
  expect_identical(nrow(st_versions("value.rds", alias = first$alias)), 2L)
})

test_that("withdrawing notes does not hide what a finish already recorded", {
  stores <- list(local_batch_store(), local_batch_store())
  stores <- stores[order(vapply(stores, function(one) {
    as.character(.st_catalog_path(one$alias))
  }, character(1)))]
  first <- stores[[1L]]
  second <- stores[[2L]]
  st_save(1, "value.rds", alias = first$alias, verbose = FALSE)
  st_batch_start(c(first$alias, second$alias))
  saved <- st_save(2, "value.rds", alias = first$alias, verbose = FALSE)
  st_save(3, "value.rds", alias = second$alias, verbose = FALSE)
  batch_half_finish(first, second)

  expect_length(st_batch_take(), 2L)
  expect_identical(
    st_latest("value.rds", alias = first$alias), saved$version_id
  )
  expect_true(is.na(st_latest("value.rds", alias = second$alias)))
  expect_identical(batch_pointer("value.rds", first$alias), 2)
})

# The drive replaces the catalog, but its answer is lost.
batch_lost_reply <- function(alias) {
  before <- .st_batch_catalog(.st_catalog_path(alias))$versions
  move <- fs::file_move
  local({
    local_mocked_bindings(file_move = function(...) {
      move(...)
      stop("lost reply")
    }, .package = "fs")
    expect_error(st_batch_finish(), "Temp file|lost reply")
  })
  newest <- before$version_id[nrow(before)]
  expect_true(newest %in% batch_disk(alias)$versions$version_id)
}

test_that("withdrawing notes shows what the drive recorded without an answer", {
  for (earlier in c(TRUE, FALSE)) {
    store <- local_batch_store()
    if (earlier) st_save(0, "value.rds", alias = store$alias, verbose = FALSE)
    # A store whose first catalog is written by this batch.
    if (!earlier) unlink(.st_catalog_path(store$alias))
    st_batch_start(store$alias)
    st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
    second <- st_save(2, "value.rds", alias = store$alias, verbose = FALSE)
    batch_lost_reply(store$alias)

    expect_length(st_batch_take(), 2L)
    expect_identical(
      st_latest("value.rds", alias = store$alias), second$version_id
    )
    expect_identical(batch_pointer("value.rds", store$alias), 2)
  }
})

test_that("a retry after a lost answer keeps the last save the latest", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  early <- st_batch_take()
  st_save(2, "value.rds", alias = store$alias, verbose = FALSE)
  batch_lost_reply(store$alias)
  expect_identical(st_batch_finish(early), 1L)
  expect_identical(batch_pointer("value.rds", store$alias), 2)
})

test_that("after a failed finish the stores of the batch are not read", {
  skip_on_os("windows")
  store <- local_batch_store()
  other <- local_batch_store()
  st_save(0, "value.rds", alias = store$alias, verbose = FALSE)
  st_batch_start(store$alias)
  # A worker saves version 1 and returns its note.
  notes <- parallel::mcparallel({
    st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
    st_batch_take()
  })
  notes <- parallel::mccollect(notes)[[1L]]
  local({
    local_mocked_bindings(.st_with_lock = function(path, expr) {
      force(expr)
      stop("drive away")
    })
    expect_error(st_batch_finish(notes), "drive away")
  })
  # Before, this gave the old value 0 without an error.
  reads <- list(
    function() st_load("value.rds", version = 0, alias = store$alias,
      verbose = FALSE),
    function() st_latest("value.rds", alias = store$alias),
    function() st_versions("value.rds", alias = store$alias),
    function() st_catalog_query(store$alias),
    function() st_info("value.rds", alias = store$alias),
    function() st_save(2, "value.rds", alias = store$alias, verbose = FALSE)
  )
  for (read in reads) expect_error(read(), "failed")
  expect_null(st_save(1, "x.rds", alias = other$alias, verbose = FALSE)$error)

  expect_length(st_batch_take(), 1L)
  expect_identical(
    st_load("value.rds", version = 0, alias = store$alias, verbose = FALSE), 1
  )
})

test_that("a withdrawn version is recorded when the file is saved again", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  local({
    local_mocked_bindings(.st_catalog_write = function(...) stop("drive away"))
    expect_error(st_batch_finish(), "drive away")
  })
  st_batch_take()
  expect_true(is.na(st_latest("value.rds", alias = store$alias)))
  st_save(1, "value.rds", alias = store$alias, verbose = FALSE)
  expect_identical(batch_pointer("value.rds", store$alias), 1)
})

test_that("the catalog has the format of the last save, not of the last note", {
  store <- local_batch_store()
  st_batch_start(store$alias)
  st_save(1, "x", format = "rds", alias = store$alias, verbose = FALSE)
  st_save(2, "x", format = "qs2", alias = store$alias, verbose = FALSE)
  st_batch_finish(rev(st_batch_take()))
  artifacts <- batch_disk(store$alias)$artifacts
  expect_identical(artifacts[basename(path) == "x"]$format, "qs2")
})

test_that("a plan is never empty because the catalog cannot be read", {
  store <- local_batch_store()
  st_save(1, "child.rds", alias = store$alias, parents = store$parents,
    verbose = FALSE)
  parent <- store$parents[[1L]]$path
  plan <- function() {
    st_plan_rebuild(parent, depth = 1L, include_targets = FALSE, mode = "propagate")
  }
  st_switch(store$alias)
  expect_identical(basename(plan()$path), "child.rds")

  # The drive does not answer.
  local({
    local_mocked_bindings(.st_catalog_read_disk = function(...) stop("away"))
    expect_error(plan(), "away")
  })

  # The last finish failed.
  st_batch_start(store$alias)
  st_save(2, "parent.rds", alias = store$alias, verbose = FALSE)
  batch_lost_reply(store$alias)
  expect_error(plan(), "failed")
  st_batch_finish()
  expect_identical(basename(plan()$path), "child.rds")
})
