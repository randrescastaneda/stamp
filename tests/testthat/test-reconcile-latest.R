reconcile_fixture <- function(format = "rds", sidecars = "json",
                              env = parent.frame()) {
  alias <- basename(tempfile("reconcile-"))
  root <- local_alias(alias, env = env)
  local_st_opts(versioning = "content", retain_versions = Inf,
    store_file_hash = TRUE, code_hash = TRUE, meta_format = sidecars,
    .local_envir = env)
  clock <- 0L
  local_audit_binding(".st_now_utc", function() {
    clock <<- clock + 1L
    sprintf("2026-11-18T12:00:%02d.000000Z", clock)
  }, .local_envir = env)
  parent <- st_save(1:3, "parent.rds", format = "rds", alias = alias,
    code = "parent", verbose = FALSE)
  path <- paste0("result.", format)
  parents <- list(list(path = parent$path, version_id = parent$version_id))
  a <- st_save(1:3, path, format = format, alias = alias,
    code = "A", parents = parents, verbose = FALSE)
  b <- st_save(4:6, path, format = format, alias = alias,
    code = "B", parents = parents, verbose = FALSE)
  norm <- stamp:::.st_execution_path(path, alias)
  catalog <- stamp:::.st_catalog_read(alias)
  i <- which(catalog$artifacts$path == norm$logical_path)
  data.table::set(catalog$artifacts, i, "latest_version_id", a$version_id)
  stamp:::.st_catalog_write(catalog, alias)
  unlink(stamp:::.st_version_dir(path, a$version_id, alias), recursive = TRUE)
  list(root = root, alias = alias, path = path, norm = norm,
    a = a$version_id, b = b$version_id, parent = parent,
    vdir = stamp:::.st_version_dir(path, b$version_id, alias))
}

reconcile_bytes <- function(f, locks = FALSE) {
  files <- list.files(f$root, recursive = TRUE, all.files = TRUE,
    full.names = TRUE)
  files <- files[!dir.exists(files)]
  if (!locks) files <- files[!grepl("\\.lock$", files)]
  files <- normalizePath(files, winslash = "/", mustWork = TRUE)
  tools::md5sum(sort(files))
}

reconcile_edit_catalog <- function(f, edit) {
  catalog <- stamp:::.st_catalog_read(f$alias)
  i <- which(catalog$versions$version_id == f$b)
  a <- which(catalog$artifacts$path == f$norm$logical_path)
  catalog <- edit(catalog, i, a)
  stamp:::.st_catalog_write(catalog, f$alias)
}

reconcile_extra_current <- function(f, field, value) {
  meta <- jsonlite::read_json(file.path(f$vdir, "sidecar.json"),
    simplifyVector = TRUE)
  meta[field] <- list(value)
  stamp:::.st_write_qs2(meta,
    stamp:::.st_sidecar_path(f$path, "qs2", f$alias))
}

for (spec in list(c("rds", "json"), c("rds", "both"), c("qs2", "qs2"))) {
  local({
    format <- spec[[1L]]
    sidecars <- spec[[2L]]
    test_that(paste("reconciliation is pointer-only for", format, sidecars), {
      devices <- grDevices::dev.list()
      device <- grDevices::dev.cur()
      f <- reconcile_fixture(format, sidecars)
      before <- reconcile_bytes(f, locks = TRUE)
      catalog <- stamp:::.st_catalog_read(f$alias)
      result <- st_reconcile_latest(f$path, f$b, f$a, alias = f$alias)
      expect_identical(result$action, "would_update")
      expect_identical(result$dry_run, TRUE)
      expect_identical(result$previous_id, f$a)
      expect_identical(result$version_id, f$b)
      expect_identical(result$artifact, f$norm$artifact)
      expect_identical(result$store,
        as.character(stamp:::.st_catalog_path(f$alias)))
      expect_true(all(unlist(result$checks)))
      expect_identical(reconcile_bytes(f, locks = TRUE), before)
      result <- st_reconcile_latest(f$path, f$b, f$a, f$alias, FALSE)
      expect_identical(result$action, "updated")
      expect_false(result$dry_run)
      expected <- data.table::copy(catalog)
      i <- which(expected$artifacts$path == f$norm$logical_path)
      data.table::set(expected$artifacts, i, "latest_version_id", f$b)
      expect_equal(stamp:::.st_catalog_read(f$alias), expected)
      expect_identical(st_latest(f$path, f$alias), f$b)
      query <- st_catalog_query(f$alias)
      expect_identical(query$version_id[query$path == f$norm$logical_path], f$b)
      expect_identical(st_load(f$path, alias = f$alias, verbose = FALSE), 4:6)
      expect_identical(st_load_version(f$path, f$b, alias = f$alias,
        verbose = FALSE), 4:6)
      after <- reconcile_bytes(f)
      catalog_path <- normalizePath(stamp:::.st_catalog_path(f$alias),
        winslash = "/", mustWork = TRUE)
      expected_paths <- names(before)[!grepl("\\.lock$", names(before))]
      expect_setequal(names(after), expected_paths)
      unchanged <- setdiff(expected_paths, catalog_path)
      expect_identical(after[unchanged], before[unchanged])
      retry_before <- reconcile_bytes(f, locks = TRUE)
      expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias,
        FALSE)$action, "noop")
      expect_identical(reconcile_bytes(f, locks = TRUE), retry_before)
      expect_identical(grDevices::dev.list(), devices)
      expect_identical(grDevices::dev.cur(), device)
    })
  })
}

test_that("reconciliation accepts Windows separators without rewriting paths", {
  skip_if(.Platform$OS.type != "windows")
  f <- reconcile_fixture()
  reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$artifacts, a, "path", chartr("/", "\\", f$norm$logical_path))
    c
  })
  before <- reconcile_bytes(f, locks = TRUE)
  expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias)$action,
    "would_update")
  expect_identical(reconcile_bytes(f, locks = TRUE), before)
})

test_that("reconciliation refuses duplicate UNC spellings without a lookup", {
  skip_if(.Platform$OS.type != "windows")
  f <- reconcile_fixture()
  reconcile_edit_catalog(f, function(c, i, a) {
    # These strings are catalog values only, never filesystem arguments.
    c$artifacts$path <- c("//example.invalid/share/item.rds",
      "\\\\example.invalid/share/item.rds")
    c
  })
  before <- reconcile_bytes(f, locks = TRUE)
  expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias),
    "Ambiguous artifact, version or parent index binding.", fixed = TRUE,
    class = "stamp_reconcile_error")
  expect_identical(reconcile_bytes(f, locks = TRUE), before)
})

test_that("reconciliation refuses a different catalog path or version owner", {
  for (field in c("path", "owner")) {
    f <- reconcile_fixture()
    reconcile_edit_catalog(f, function(c, i, a) {
      if (field == "path") {
        data.table::set(c$artifacts, a, "path", file.path(f$root, "other.rds"))
      } else {
        owner <- c$artifacts$artifact_id[-a]
        data.table::set(c$versions, i, "artifact_id", owner)
      }
      c
    })
    before <- reconcile_bytes(f, locks = TRUE)
    expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias),
      "Target and artifact catalog binding is not unique.", fixed = TRUE,
      class = "stamp_reconcile_error")
    expect_identical(reconcile_bytes(f, locks = TRUE), before)
  }
})

reconcile_faults <- list(
  count = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$artifacts, a, "n_versions", 1L); c
  }),
  fractional_count = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    c$artifacts$n_versions <- as.numeric(c$artifacts$n_versions)
    data.table::set(c$artifacts, a, "n_versions", 2.5); c
  }),
  invalid_time = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$versions, i, "created_at", "2026-02-30T12:00:00Z"); c
  }),
  tied_time = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    j <- which(c$versions$version_id == f$a)
    data.table::set(c$versions, j, "created_at", c$versions$created_at[[i]]); c
  }),
  missing_time = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$versions, i, "created_at", NA_character_); c
  }),
  list_time = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    c$versions$created_at <- as.list(c$versions$created_at); c
  }),
  duplicate_target = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    c$versions <- rbind(c$versions, c$versions[i]); c
  }),
  duplicate_artifact = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    c$artifacts <- rbind(c$artifacts, c$artifacts[a]); c
  }),
  format = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$artifacts, a, "format", "qs2"); c
  }),
  content = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$versions, i, "content_hash", "wrong"); c
  }),
  code = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$versions, i, "code_hash", "wrong"); c
  }),
  created = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$versions, i, "created_at", "2026-11-19T12:00:00Z"); c
  }),
  size = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$versions, i, "size_bytes", 1); c
  }),
  missing_schema = function(f) {
    c <- stamp:::.st_catalog_read(f$alias)
    c$parents_index <- NULL
    stamp:::.st_catalog_write(c, f$alias)
  },
  parents_index = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    c$parents_index <- c$parents_index[child_version_id != f$b]; c
  }),
  parents_snapshot = function(f) unlink(file.path(f$vdir, "parents.json")),
  retained_bytes = function(f) writeBin(as.raw(1:3),
    file.path(f$vdir, "artifact")),
  missing_snapshot = function(f) unlink(f$vdir, recursive = TRUE),
  missing_sidecar = function(f) unlink(file.path(f$vdir, "sidecar.json")),
  main = function(f) writeBin(as.raw(1:3), f$norm$storage_path),
  current_sidecar = function(f) writeLines("{}",
    stamp:::.st_sidecar_path(f$path, "json", f$alias)),
  extra_current_form = function(f) stamp:::.st_write_qs2(list(wrong = TRUE),
    stamp:::.st_sidecar_path(f$path, "qs2", f$alias)),
  extra_current_size_fraction = function(f) reconcile_extra_current(f,
    "size_bytes", unname(file.info(f$norm$storage_path)$size) + 1e-6),
  extra_current_inf = function(f) reconcile_extra_current(f, "code_label", Inf),
  extra_current_negative_inf = function(f) reconcile_extra_current(f,
    "code_label", -Inf),
  extra_current_nan = function(f) reconcile_extra_current(f, "code_label", NaN),
  extra_retained_form = function(f) stamp:::.st_write_qs2(list(wrong = TRUE),
    file.path(f$vdir, "sidecar.qs2")),
  malformed_metadata_parent = function(f) {
    file <- file.path(f$vdir, "sidecar.json")
    meta <- jsonlite::read_json(file, simplifyVector = FALSE)
    meta$parents <- append(meta$parents, list(list(path = "missing-version")))
    jsonlite::write_json(meta, file, auto_unbox = TRUE, digits = NA)
    fs::file_copy(file, stamp:::.st_sidecar_path(f$path, "json", f$alias),
      overwrite = TRUE)
  },
  checksum = function(f) {
    p <- file.path(f$vdir, "sidecar.json")
    meta <- jsonlite::read_json(p, simplifyVector = TRUE)
    meta$file_hash <- NULL
    jsonlite::write_json(meta, p, auto_unbox = TRUE, digits = NA)
  },
  history_index = function(f) reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$parents_index, 1L, "child_version_id", "unknown"); c
  })
)

for (fault_name in names(reconcile_faults)) local({
  name <- fault_name
  fault <- reconcile_faults[[name]]
  test_that(paste("reconciliation rejects", name, "before any mutation"), {
    f <- reconcile_fixture()
    fault(f)
    before <- reconcile_bytes(f, locks = TRUE)
    expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias),
      class = "stamp_reconcile_error")
    expect_identical(reconcile_bytes(f, locks = TRUE), before)
    expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias, FALSE),
      class = "stamp_reconcile_error")
    expect_identical(reconcile_bytes(f), before[!grepl("\\.lock$", names(before))])
  })
})

test_that("exact inputs and expected prestate cannot silently retarget", {
  f <- reconcile_fixture()
  before <- reconcile_bytes(f, locks = TRUE)
  for (target in list(NULL, 0, -1, "latest", "select", "../outside", f$a,
                      "unknown", NA_character_, c(f$a, f$b))) {
    expect_error(st_reconcile_latest(f$path, target, f$a, f$alias),
      class = "stamp_reconcile_error")
  }
  for (prior in list(NULL, NA_character_, 0, "", "wrong")) {
    expect_error(st_reconcile_latest(f$path, f$b, prior, f$alias),
      class = "stamp_reconcile_error")
  }
  expect_error(st_reconcile_latest("../outside", f$b, f$a, f$alias),
    class = "stamp_reconcile_error")
  expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias, NA),
    class = "stamp_reconcile_error")
  expect_identical(reconcile_bytes(f, locks = TRUE), before)
  expect_error(st_reconcile_latest(f$path, f$b, "wrong", f$alias, FALSE),
    class = "stamp_reconcile_error")
  expect_identical(reconcile_bytes(f), before[!grepl("\\.lock$", names(before))])
})

test_that("reconciliation does not require retained ancestor bytes", {
  f <- reconcile_fixture()
  unlink(stamp:::.st_version_dir("parent.rds", f$parent$version_id, f$alias),
    recursive = TRUE)
  expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias)$action,
    "would_update")
  expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias, FALSE)$action,
    "updated")
})

test_that("pointer-only apply preserves raw legacy catalog tables and attributes", {
  f <- reconcile_fixture()
  path <- as.character(stamp:::.st_catalog_path(f$alias))
  raw <- stamp:::.st_read_qs2(path)
  for (name in names(stamp:::.st_catalog_empty())) {
    raw[[name]] <- as.data.frame(raw[[name]])
  }
  attr(raw$versions, "fixture_note") <- "preserve legacy table attributes"
  raw$fixture_note <- list(unknown_field = "preserve unchanged")
  stamp:::.st_catalog_write(raw, f$alias)
  before <- reconcile_bytes(f, locks = TRUE)
  expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias)$action,
    "would_update")
  expect_identical(reconcile_bytes(f, locks = TRUE), before)
  expected <- stamp:::.st_read_qs2(path)
  i <- which(expected$artifacts$path == f$norm$logical_path)
  expected$artifacts$latest_version_id[[i]] <- f$b
  expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias,
    FALSE)$action, "updated")
  expect_identical(stamp:::.st_read_qs2(path), expected)
  before <- reconcile_bytes(f, locks = TRUE)
  expect_identical(st_reconcile_latest(f$path, f$b, f$a, f$alias,
    FALSE)$action, "noop")
  expect_identical(reconcile_bytes(f, locks = TRUE), before)
})

test_that("all integrity gates also precede an already-target noop", {
  f <- reconcile_fixture()
  reconcile_edit_catalog(f, function(c, i, a) {
    data.table::set(c$artifacts, a, "latest_version_id", f$b); c
  })
  writeBin(as.raw(1:3), f$norm$storage_path)
  before <- reconcile_bytes(f, locks = TRUE)
  expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias),
    class = "stamp_reconcile_error")
  expect_error(st_reconcile_latest(f$path, f$b, f$a, f$alias, FALSE),
    class = "stamp_reconcile_error")
  expect_identical(reconcile_bytes(f), before[!grepl("\\.lock$", names(before))])
})

test_that("apply requires real locks in writer order and releases on failure", {
  f <- reconcile_fixture()
  before <- reconcile_bytes(f, locks = TRUE)
  fn <- st_reconcile_latest
  unavailable <- audit_local_function(fn,
    list(list(quote(requireNamespace("filelock", quietly = TRUE)),
      quote(FALSE))))
  expect_error(unavailable(f$path, f$b, f$a, f$alias, FALSE),
    class = "stamp_reconcile_error")
  expect_identical(reconcile_bytes(f, locks = TRUE), before)
  for (fail_at in 1:2) {
    acquired <- character()
    released <- 0L
    fail <- audit_local_function(fn, list(
      list(quote(filelock::lock), quote(test_lock)),
      list(quote(filelock::unlock), quote(test_unlock))),
      list(test_lock = function(path, ...) {
        acquired <<- c(acquired, path)
        if (length(acquired) == fail_at) return(NULL)
        filelock::lock(path, ...)
      }, test_unlock = function(lock) {
        released <<- released + 1L
        filelock::unlock(lock)
      }))
    expect_error(fail(f$path, f$b, f$a, f$alias, FALSE),
      class = "stamp_reconcile_error")
    expected <- c(paste0(normalizePath(f$norm$storage_path,
      winslash = "/"), ".lock"),
      as.character(file.path(dirname(stamp:::.st_catalog_path(f$alias)),
        "catalog.lock")))
    expect_identical(acquired, expected[seq_len(fail_at)])
    expect_identical(released, fail_at - 1L)
    expect_identical(reconcile_bytes(f),
      before[!grepl("\\.lock$", names(before))])
  }
})

test_that("apply rechecks catalog and main bytes after both locks", {
  for (fault in c("prior", "count", "main")) {
    f <- reconcile_fixture()
    acquired <- 0L
    released <- 0L
    fn <- audit_local_function(st_reconcile_latest, list(
      list(quote(filelock::lock), quote(test_lock)),
      list(quote(filelock::unlock), quote(test_unlock))),
      list(test_lock = function(path, ...) {
        lock <- filelock::lock(path, ...)
        acquired <<- acquired + 1L
        if (acquired == 2L) {
          if (fault == "main") {
            writeBin(as.raw(1:3), f$norm$storage_path)
          } else reconcile_edit_catalog(f, function(c, i, a) {
            if (fault == "prior") {
              data.table::set(c$artifacts, a, "latest_version_id", "changed")
            } else data.table::set(c$artifacts, a, "n_versions", 1L)
            c
          })
        }
        lock
      }, test_unlock = function(lock) {
        released <<- released + 1L
        filelock::unlock(lock)
      }))
    expect_error(fn(f$path, f$b, f$a, f$alias, FALSE),
      class = "stamp_reconcile_error")
    expect_identical(acquired, 2L)
    expect_identical(released, 2L)
    catalog <- stamp:::.st_catalog_read(f$alias)
    i <- which(catalog$artifacts$path == f$norm$logical_path)
    expect_identical(catalog$artifacts$latest_version_id[[i]],
      if (fault == "prior") "changed" else f$a)
  }
})
