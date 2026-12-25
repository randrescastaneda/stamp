# The top folder also contains the store after a move, and any removed copy.
history_store <- function(file = "sub/x.rds", older = FALSE,
                          env = parent.frame()) {
  local_stamp_state(env)
  local_st_opts(versioning = "content", retain_versions = Inf,
                verbose = FALSE, .local_envir = env)
  top <- withr::local_tempdir(.local_envir = env)
  root <- file.path(top, "store")
  st_init(root, verbose = FALSE)
  ids <- vapply(1:2, function(i) {
    st_save(i, file, verbose = FALSE)$version_id
  }, character(1))

  if (older) {
    # Earlier releases used the full address in both tables.
    catalog <- .st_catalog_read()
    id <- secretbase::siphash13(as.character(catalog$artifacts$path[[1L]]))
    catalog$artifacts$artifact_id <- id
    catalog$versions$artifact_id <- rep(id, length(ids))
    .st_catalog_write(catalog)
  }
  list(root = root, original = file.path(root, file),
       copy = file.path(root, "x.rds"), ids = rev(ids))
}

# Include hidden files, empty directories and the contents of every record.
history_disk <- function(root) {
  paths <- fs::dir_ls(root, all = TRUE, recurse = TRUE)
  files <- paths[!fs::is_dir(paths)]
  list(paths = as.character(paths), contents = tools::md5sum(files))
}

history_plan <- function(paths) {
  requests <- lapply(paths, function(path) {
    calculation <- list(hash = "0123456789abcdef", algorithm = "siphash13",
                        schema = "v1")
    list(schema = 1L, path = path, root = TRUE, parents = list(),
         required_components = "calculation",
         components = list(calculation = calculation),
         semantic_schema = NULL, semantic = list(), format = "rds")
  })
  st_plan_rebuild(paths, include_targets = TRUE, requests = requests)
}

test_that("a copy can be read but cannot extend or prune the original", {
  for (older in c(FALSE, TRUE)) {
    store <- history_store(older = older)
    fs::dir_copy(store$original, store$copy)
    expect_identical(st_versions("x.rds")$version_id, store$ids)
    expect_identical(st_load("x.rds", version = store$ids[2]), 1L)

    before <- history_disk(store$root)
    expect_error(st_save(3L, "x.rds"), class = "stamp_shared_history")
    expect_identical(history_disk(store$root), before)
    expect_error(
      st_prune_versions("x.rds", policy = 1L, dry_run = FALSE),
      class = "stamp_shared_history"
    )
    expect_identical(history_disk(store$root), before)
  }
})

test_that("an unchanged save at a copy also stops", {
  store <- history_store()
  fs::dir_copy(store$original, store$copy)
  before <- history_disk(store$root)
  expect_error(st_save(2L, "x.rds"), class = "stamp_shared_history")
  expect_identical(history_disk(store$root), before)
})

test_that("a batch records nothing for a refused copy", {
  store <- history_store()
  fs::dir_copy(store$original, store$copy)
  st_batch_start("default")
  before <- history_disk(store$root)
  expect_error(st_save(3L, "x.rds"), class = "stamp_shared_history")
  notes <- st_batch_take()
  st_batch_finish(notes)
  expect_length(notes, 0L)
  expect_identical(history_disk(store$root), before)
})

test_that("a version limit cannot shorten the original through a copy", {
  store <- history_store()
  fs::dir_copy(store$original, store$copy)
  local_st_opts(retain_versions = 1L)
  before <- history_disk(store$root)
  expect_error(st_save(3L, "x.rds"), class = "stamp_shared_history")
  expect_identical(history_disk(store$root), before)
  expect_identical(st_versions("sub/x.rds")$version_id, store$ids)
})

test_that("a moved file can keep its history", {
  store <- history_store()
  fs::file_move(store$original, store$copy)
  saved <- st_save(3L, "x.rds")
  expect_length(saved$version_id, 1L)
  expect_identical(st_versions("x.rds")$version_id,
                   c(saved$version_id, store$ids))
  expect_identical(st_load("x.rds", version = store$ids[2]), 1L)
})

test_that("a copy of a moved folder still stops", {
  store <- history_store("a/b/x.rds")
  moved <- file.path(store$root, "b", "x.rds")
  dir.create(dirname(moved))
  fs::file_move(store$original, moved)
  fs::dir_copy(moved, store$copy)
  before <- history_disk(store$root)
  expect_error(st_save(3L, "x.rds"), class = "stamp_shared_history")
  expect_identical(history_disk(store$root), before)
})

test_that("both remedies work after a store with older rows moves", {
  store <- history_store(older = TRUE)
  moved <- file.path(dirname(store$root), "moved")
  fs::file_move(store$root, moved)
  st_init(moved, verbose = FALSE)
  fs::dir_copy(file.path(moved, "sub/x.rds"), file.path(moved, "x.rds"))
  before <- history_disk(moved)
  expect_error(st_save(3L, "sub/x.rds"), class = "stamp_shared_history")
  expect_error(st_save(3L, "x.rds"), class = "stamp_shared_history")
  expect_identical(history_disk(moved), before)

  renamed <- st_save(3L, "new.rds")
  expect_identical(st_versions("new.rds")$version_id, renamed$version_id)
  fs::file_move(file.path(moved, "x.rds"), file.path(dirname(moved), "out"))
  saved <- st_save(4L, "sub/x.rds")
  expect_length(saved$version_id, 1L)
  expect_identical(st_versions("sub/x.rds")$version_id,
                   c(saved$version_id, store$ids))
})

test_that("moving a store up leaves the former address off limits", {
  store <- history_store()
  top <- dirname(store$root)
  fs::file_move(fs::dir_ls(store$root, all = TRUE), top)
  st_init(top, verbose = FALSE)
  before <- history_disk(top)
  expect_error(st_save(3L, "store/sub/x.rds"), class = "stamp_shared_history")
  expect_identical(history_disk(top), before)
  saved <- st_save(3L, "sub/x.rds")
  expect_length(saved$version_id, 1L)
  expect_identical(st_versions("sub/x.rds")$version_id,
                   c(saved$version_id, store$ids))
})

test_that("unmoved files can be saved and pruned normally", {
  for (older in c(FALSE, TRUE)) {
    store <- history_store(older = older)
    expect_identical(st_save(2L, "sub/x.rds")$version_id, store$ids[1])
    saved <- st_save(3L, "sub/x.rds")
    expect_identical(st_versions("sub/x.rds")$version_id,
                     c(saved$version_id, store$ids))
    st_prune_versions("sub/x.rds", 1L, dry_run = FALSE)
    expect_identical(st_versions("sub/x.rds")$version_id, saved$version_id)
  }
})

test_that("both rebuild routes stop before calculations or records", {
  for (requests in c(FALSE, TRUE)) {
    store <- history_store()
    fs::dir_copy(store$original, store$copy)
    paths <- file.path(store$root, c("a.rds", "x.rds"))
    plan <- if (requests) {
      history_plan(paths)
    } else {
      data.frame(path = paths, level = 1L, reason = "new")
    }
    calls <- character()
    build <- function(path, parents) {
      calls <<- c(calls, path)
      list(x = 3L, format = "rds")
    }
    before <- history_disk(store$root)
    expect_error(st_rebuild(plan, build), class = "stamp_shared_history")
    expect_length(calls, 0L)
    expect_identical(history_disk(store$root), before)
  }
})

test_that("a drive failure stays a save error", {
  history_store()
  local_mocked_bindings(.st_catalog_read_disk = function(...) {
    stop("drive unavailable")
  })
  saved <- st_save(3L, "sub/x.rds", verbose = FALSE)
  expect_null(saved$version_id)
  expect_match(saved$error, "drive unavailable")
})

test_that("an unreadable store does not block a healthy one", {
  store <- history_store()
  other <- local_alias("other")
  # The result holds normalized addresses; a temporary folder may contain "//".
  paths <- vapply(file.path(c(store$root, other), "new.rds"),
                  .st_normalize_path, character(1), USE.NAMES = FALSE)
  plan <- history_plan(paths)
  writeLines("unreadable", .st_catalog_path("other"))

  result <- st_rebuild(plan, function(...) list(x = 7L, format = "rds"))
  statuses <- result$status[match(paths, result$path)]
  expect_identical(statuses, c("built", "blocked"))
  expect_identical(result$reason[result$path == paths[2]], "invalid_state")
  value <- st_load(paths[1], alias = "default", verbose = FALSE)
  expect_identical(value, 7L)
})

test_that("an ordinary file cannot hold another history", {
  store <- history_store(older = TRUE)
  moved <- file.path(dirname(store$root), "moved")
  fs::file_move(store$root, moved)
  st_init(moved, verbose = FALSE)
  ordinary <- file.path(moved, "x.rds")
  writeLines("external", ordinary)
  saved <- st_save(3L, "sub/x.rds")
  expect_length(saved$version_id, 1L)
  expect_identical(st_versions("sub/x.rds")$version_id,
                   c(saved$version_id, store$ids))
  expect_identical(readLines(ordinary), "external")
})

test_that("automatic pruning does not recheck a completed save", {
  store <- history_store()
  local_st_opts(retain_versions = 1L)
  path <- file.path(store$root, "new.rds")
  plan <- history_plan(path)
  absent <- .st_is_absent
  local_mocked_bindings(.st_is_absent = function(path) {
    if (basename(dirname(path)) == "versions" && file.exists(path)) {
      stop("drive unavailable after save")
    }
    absent(path)
  })
  result <- st_rebuild(plan, function(...) list(x = 7L, format = "rds"))
  expect_identical(result$status, "built")
  expect_identical(st_load(path, verbose = FALSE), 7L)
  expect_identical(history_plan(path)$decision, "skip")
})

test_that("no outcome is recorded at a copy", {
  store <- history_store()
  fs::dir_copy(store$original, store$copy)
  request <- history_plan(store$copy)$request[[1L]]
  before <- history_disk(store$root)
  for (outcome in c("failed", "blocked")) {
    expect_error(
      st_record_outcome("x.rds", outcome, request,
                        failure = list(class = "unknown", message = "no")),
      class = "stamp_shared_history"
    )
  }
  expect_identical(history_disk(store$root), before)
})

test_that("a copy seen only after the calculation leaves no record", {
  for (fails in c(FALSE, TRUE)) {
    store <- history_store()
    fs::dir_copy(store$original, store$copy)
    plan <- history_plan(store$copy)
    build <- function(...) {
      if (fails) stop("calculation failed")
      list(x = 9L, format = "rds")
    }
    before <- history_disk(store$root)
    # The list cannot be read at the start, also not at the second try.
    read <- .st_catalog_read
    reads <- 0L
    result <- with_mocked_bindings(
      st_rebuild(plan, build),
      .st_catalog_read = function(...) {
        reads <<- reads + 1L
        if (reads <= 2L) stop("drive busy")
        read(...)
      }
    )
    expect_identical(result$status, "failed")
    expect_identical(result$outcome_id, NA_character_)
    expect_identical(history_disk(store$root), before)

    # The original can still be saved, and other files can be pruned.
    st_save(8L, "sub/x.rds")
    for (i in 1:2) st_save(i, "other.rds")
    expect_no_error(st_prune_versions("other.rds", 1L, dry_run = FALSE))
    expect_identical(nrow(st_versions("other.rds")), 1L)
  }
})

test_that("an ordinary file called versions holds no history", {
  store <- history_store("sub/data.rds", older = TRUE)
  moved <- file.path(dirname(store$root), "moved")
  fs::file_move(store$root, moved)
  st_init(moved, verbose = FALSE)
  dir.create(file.path(moved, "data.rds"))
  writeLines("report", file.path(moved, "data.rds", "versions"))
  saved <- st_save(3L, "sub/data.rds")
  expect_length(saved$version_id, 1L)
  expect_identical(st_versions("sub/data.rds")$version_id,
                   c(saved$version_id, store$ids))
})

test_that("a row that names no newest version can still be saved", {
  for (latest in c(NA_character_, "")) {
    store <- history_store()
    catalog <- .st_catalog_read()
    catalog$artifacts$latest_version_id <- latest
    .st_catalog_write(catalog)
    saved <- st_save(3L, "sub/x.rds")
    expect_length(saved$version_id, 1L)
    expect_true(saved$version_id %in% st_versions("sub/x.rds")$version_id)
  }
})

test_that("a drive that gives no answer does not lose a failure record", {
  store <- history_store()
  plan <- history_plan(store$original)
  build <- function(...) {
    rlang::abort("bad input", class = "stamp_deterministic_failure")
  }
  absent <- .st_is_absent
  unanswered <- 0L
  result <- with_mocked_bindings(
    st_rebuild(plan, build),
    .st_is_absent = function(path) {
      # No look at a folder of versions, or at a version, gets an answer.
      if ("versions" %in% basename(c(path, dirname(path)))) {
        unanswered <<- unanswered + 1L
        stop("drive unavailable")
      }
      absent(path)
    }
  )
  expect_gt(unanswered, 0L)
  expect_identical(result$status, "failed")
  expect_false(is.na(result$outcome_id))
  expect_identical(history_plan(store$original)$decision, "blocked")
})

test_that("one missed look at the newest version does not fail a save", {
  store <- history_store()
  absent <- .st_is_absent
  missed <- 0L
  local_mocked_bindings(.st_is_absent = function(path) {
    if (missed == 0L && basename(dirname(path)) == "versions") {
      missed <<- 1L
      stop("drive missed one look")
    }
    absent(path)
  })
  saved <- st_save(3L, "sub/x.rds")
  expect_identical(missed, 1L)
  expect_length(saved$version_id, 1L)
  expect_identical(st_versions("sub/x.rds")$version_id,
                   c(saved$version_id, store$ids))
})

test_that("one missed look at another folder does not decide", {
  for (copied in c(FALSE, TRUE)) {
    # Older rows of a moved store: every save looks in the other places.
    store <- history_store(older = TRUE)
    moved <- file.path(dirname(store$root), "moved")
    fs::file_move(store$root, moved)
    st_init(moved, verbose = FALSE)
    if (copied) {
      fs::dir_copy(file.path(moved, "sub/x.rds"), file.path(moved, "x.rds"))
    } else {
      # Another file, with its own versions.
      expect_length(st_save(0L, "x.rds")$version_id, 1L)
    }
    absent <- .st_is_absent
    missed <- 0L
    save_once_missed <- function() {
      with_mocked_bindings(
        st_save(3L, "sub/x.rds"),
        .st_is_absent = function(path) {
          other <- !grepl("sub/x.rds", path, fixed = TRUE)
          if (missed == 0L && other && basename(path) == "versions") {
            missed <<- 1L
            stop("drive missed one look")
          }
          absent(path)
        }
      )
    }
    if (copied) {
      expect_error(save_once_missed(), class = "stamp_shared_history")
    } else {
      expect_length(save_once_missed()$version_id, 1L)
    }
    expect_identical(missed, 1L)
  }
})

test_that("one missed answer in the check does not fail an unchanged save", {
  store <- history_store(older = TRUE)
  moved <- file.path(dirname(store$root), "moved")
  fs::file_move(store$root, moved)
  st_init(moved, verbose = FALSE)
  # The first look at a version finds out which history a save would extend.
  absent <- .st_is_absent
  missed <- 0L
  local_mocked_bindings(.st_is_absent = function(path) {
    if (missed == 0L && basename(dirname(path)) == "versions") {
      missed <<- 1L
      stop("drive missed one look")
    }
    absent(path)
  })
  expect_identical(st_save(2L, "sub/x.rds")$version_id, store$ids[1])
  expect_identical(missed, 1L)
})

test_that("an earlier address too long for this drive holds no history", {
  # The temporary folder of a Mac is a link; its real address is longer.
  root_length <- nchar(fs::path_real(history_store()$root), "bytes")
  # Around the limit of 1,024 bytes on a Mac, one length at a time. With plain
  # letters an ordinary file has the name of the first folder of the earlier
  # address. With accents R can cut a letter of two bytes in half.
  cases <- rbind(data.frame(total = c(1015:1035, 1300L), letter = "a"),
                 data.frame(total = 1040:1060, letter = "\u00e9"))
  for (i in seq_len(nrow(cases))) {
    total <- cases$total[[i]]
    letter <- cases$letter[[i]]
    store <- history_store(older = TRUE)
    st_init(fs::path_real(store$root), verbose = FALSE)
    if (letter == "a") writeLines("x", file.path(store$root, "report.txt"))
    # What follows: the first folder, "/sub/x.rds" and "/versions".
    room <- total - root_length - 31L
    folders <- strrep("a", 100L)
    while (nchar(folders) < room - 210L) {
      folders <- paste0(folders, "/", strrep("a", 100L))
    }
    size <- nchar(letter, "bytes")
    rest <- room - nchar(folders) - 1L
    long <- paste0(folders, "/", strrep("b", rest %% size),
                   strrep(letter, rest %/% size))
    catalog <- .st_catalog_read()
    catalog$artifacts$path <-
      paste0("d:/report.txt/", long, "/sub/x.rds")
    .st_catalog_write(catalog)
    expect_no_warning(saved <- st_save(3L, "sub/x.rds"))
    expect_length(saved$version_id, 1L)
  }
})

test_that("a link to the same folder is not another folder", {
  skip_on_os("windows")
  for (copied in c(FALSE, TRUE)) {
    # Older rows of a moved store, and a link in the store to the same folder.
    store <- history_store(older = TRUE)
    moved <- file.path(dirname(store$root), "moved")
    fs::file_move(store$root, moved)
    st_init(moved, verbose = FALSE)
    dir.create(file.path(moved, "store"))
    expect_true(file.symlink(file.path(moved, "sub"),
                             file.path(moved, "store", "sub")))
    if (copied) {
      fs::dir_copy(file.path(moved, "sub/x.rds"), file.path(moved, "x.rds"))
      expect_error(st_save(3L, "sub/x.rds"), class = "stamp_shared_history")
      next
    }
    expect_identical(st_save(2L, "sub/x.rds")$version_id, store$ids[1])
    saved <- st_save(3L, "sub/x.rds")
    expect_length(saved$version_id, 1L)
    expect_identical(st_versions("sub/x.rds")$version_id,
                     c(saved$version_id, store$ids))
  }
})

test_that("a place that never answers neither stops a save nor hides a copy", {
  skip_on_os("windows")
  for (trouble in c("loop", "broken link", "no permission")) {
    for (copied in c(FALSE, TRUE)) {
      # The earlier address ends in deep/a/sub/x.rds: "a/sub/x.rds" is the
      # place in trouble, "x.rds" the copy, and "sub/x.rds" the file itself.
      store <- history_store(older = TRUE)
      catalog <- .st_catalog_read()
      catalog$artifacts$path <- "d:/deep/a/sub/x.rds"
      .st_catalog_write(catalog)
      place <- file.path(store$root, "a")
      if (trouble == "loop") file.symlink("a", place)
      if (trouble == "broken link") {
        dir.create(file.path(place, "sub", "x.rds"), recursive = TRUE)
        file.symlink("missing", file.path(place, "sub", "x.rds", "versions"))
      }
      if (trouble == "no permission") {
        dir.create(place)
        Sys.chmod(place, "0000")
        withr::defer(Sys.chmod(place, "0755"))
      }
      if (copied) {
        fs::dir_copy(store$original, store$copy)
        expect_error(st_save(3L, "sub/x.rds"), class = "stamp_shared_history")
      } else {
        saved <- st_save(3L, "sub/x.rds")
        expect_length(saved$version_id, 1L)
        expect_identical(st_versions("sub/x.rds")$version_id,
                         c(saved$version_id, store$ids))
      }
      if (trouble == "no permission") Sys.chmod(place, "0755")
    }
  }
})
