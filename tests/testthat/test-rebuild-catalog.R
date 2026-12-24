local_repair_store <- function(alias = "default", mode = "json",
                               env = parent.frame()) {
  root <- local_alias(alias, env)
  local_st_opts(meta_format = mode, versioning = "content",
    retain_versions = Inf, store_file_hash = TRUE, .local_envir = env)
  .st_normalize_path(root)
}

repair_request <- function(root, file = "out.rds", parents = list()) {
  calculation <- list(hash = "0123456789abcdef", algorithm = "siphash13",
    schema = "v1")
  list(schema = 1L, path = file.path(root, file), root = !length(parents),
    parents = parents, required_components = "calculation",
    components = list(calculation = calculation), semantic_schema = NULL,
    semantic = list(), format = "rds")
}

repair_failure <- function(root, file = "out.rds", alias = "default") {
  st_record_outcome(file, "failed", repair_request(root, file), alias = alias,
    failure = list(class = "deterministic", message = "Invalid input"))
}

repair_save <- function(value, day, file = "x.rds") {
  clock <- sprintf("2020-01-%02dT12:00:00.000000Z", day)
  local_mocked_bindings(.st_now_utc = function() clock)
  st_save(value, file, verbose = FALSE)$version_id
}

test_that("a moved store keeps its versions, dependencies and execution proof", {
  root <- local_repair_store("home", "both")
  input <- st_save(1L, "in.rds", alias = "home", verbose = FALSE)
  request <- repair_request(root, parents = list(input[c("path", "version_id")]))
  plan <- st_plan_rebuild(request$path, include_targets = TRUE,
    requests = list(request))
  made <- st_rebuild(plan,
    rebuild_fun = function(path, parents) list(x = 2L, format = "rds"))
  expect_identical(made$status, "built", info = made$msg)
  moved <- withr::local_tempdir()
  fs::dir_copy(root, moved, overwrite = TRUE)
  st_init(moved, alias = "away", verbose = FALSE)
  request <- repair_request(.st_normalize_path(moved), parents = list(list(
    path = file.path(.st_normalize_path(moved), "in.rds"),
    version_id = input$version_id
  )))
  answers <- function() {
    list(versions = st_versions("out.rds", "away"),
      latest = st_latest("out.rds", "away"),
      value = st_load("out.rds", alias = "away", verbose = FALSE),
      info = st_execution_info("out.rds", alias = "away"),
      save = st_should_save("out.rds", 2L, alias = "away", request = request))
  }
  before <- answers()
  expect_identical(before$info$state, "success")
  expect_identical(before$save$decision, "skip")
  child <- st_children("in.rds", alias = "home")
  id <- .st_catalog_read("away")$store_id
  writeLines("damage", .st_catalog_path("away"))
  result <- st_rebuild_catalog("away", FALSE)
  expect_identical(result$store_id, id)
  expect_identical(c(result$files, result$versions, result$parents), c(2L, 2L, 1L))
  expect_equal(answers(), before)
  found <- st_children("in.rds", alias = "away")
  expect_identical(found$child_version, child$child_version)
  expect_identical(found$child_path, request$path)
  next_record <- repair_failure(moved, alias = "away")
  expect_identical(next_record$previous_id, before$info$receipt_id)
  expect_identical(st_execution_info("out.rds", alias = "away")$state, "recorded")
})

test_that("preview writes nothing and a repair backs up the exact damaged bytes", {
  root <- local_repair_store()
  repair_save(1L, 1L)
  path <- .st_catalog_path()
  damage <- as.raw(c(0, 255, 1, 2))
  writeBin(damage, path)
  unlink(file.path(dirname(path), "catalog.lock"))
  inventory <- function() tools::md5sum(list.files(root, all.files = TRUE,
    recursive = TRUE, full.names = TRUE))
  before <- inventory()
  preview <- st_rebuild_catalog()
  expect_false(preview$written)
  expect_identical(preview$versions, 1L)
  expect_true(is.na(preview$backup))
  expect_identical(inventory(), before)
  result <- st_rebuild_catalog(dry_run = FALSE)
  expect_true(result$written)
  expect_match(basename(result$backup), "^catalog[.]qs2[.]damaged-")
  expect_identical(readBin(result$backup, "raw", 100L), damage)
  expect_null(result$store_id)
  expect_false("store_id" %in% names(.st_catalog_read()))
  expect_identical(st_load("x.rds", verbose = FALSE), 1L)
})

test_that("a missing catalog can be restored but a readable one is protected", {
  local_repair_store()
  repair_save(1L, 2L)
  repair_save(2L, 1L)
  path <- .st_catalog_path()
  before <- st_versions("x.rds")
  original <- st_hash_file(path)
  expect_error(st_rebuild_catalog(), "readable")
  expect_error(st_rebuild_catalog(dry_run = FALSE), "readable")
  expect_identical(st_hash_file(path), original)
  fs::file_delete(path)
  expect_error(st_rebuild_catalog("unknown", FALSE), "alias|Alias")
  expect_false(file.exists(path))
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "uncertain")
  expect_match(result$uncertain$reason, "clock")
  expect_true(is.na(result$backup))
  expect_equal(st_versions("x.rds"), before)
  expect_identical(st_latest("x.rds"), before$version_id[1L])
  expect_identical(st_load("x.rds", verbose = FALSE), 2L)
  latest <- repair_save(3L, 1L)
  expect_identical(st_latest("x.rds"), latest)
  expect_identical(.st_catalog_read()$versions$save_number, c(NA, 1L, 2L))
})

test_that("equal times and a new primary key still identify the last save", {
  local_repair_store(mode = "qs2")
  repair_save(data.frame(id = 1L), 1L)
  last <- repair_save(data.frame(id = 2L), 1L)
  before <- st_versions("x.rds")
  suppressMessages(st_add_pk("x.rds", "id", validate = FALSE))
  expect_identical(st_read_sidecar("x.rds")$pk$keys, "id")
  fs::file_delete(.st_catalog_path())
  result <- st_rebuild_catalog(dry_run = FALSE)
  expect_identical(nrow(result$uncertain), 0L)
  expect_equal(st_versions("x.rds"), before)
  expect_identical(st_catalog_query()$version_id, last)
})

test_that("capital letters in the names on the drive do not matter", {
  root <- local_repair_store()
  st_save(0L, "Second/inner.rds", verbose = FALSE)
  repair_save(1L, 2L)
  last <- repair_save(2L, 1L)
  other <- file.path(root, "Second")
  st_init(other, alias = "second", verbose = FALSE)
  st_save(3L, "other.rds", alias = "second", verbose = FALSE)
  local_mocked_bindings(st_alias_list = function() {
    data.table(alias = "second", root = tolower(other),
      stamp_path = tolower(file.path(other, ".stamp")))
  })
  # Windows records some names in lower case. The drive finds both.
  note <- .st_sidecar_path("x.rds")
  fs::file_move(note, paste0(note, ".temporary"))
  fs::file_move(paste0(note, ".temporary"),
    file.path(dirname(note), "X.RDS.stmeta.json"))
  result <- .st_catalog_from_folders("default")
  expect_match(result$uncertain$reason, "clock")
  expect_identical(result$catalog$artifacts$latest_version_id, last)
  expect_identical(result$left_out$file, "Second")
})

test_that("equal content and time use exact notes before breaking ties by ID", {
  local_repair_store()
  last <- repair_save(1L, 1L)
  original <- .st_version_dir("x.rds", last)
  duplicate <- file.path(dirname(original), "zzz")
  fs::dir_copy(original, duplicate)
  note <- file.path(duplicate, "sidecar.json")
  cat(" ", file = note, append = TRUE)
  fs::file_delete(.st_catalog_path())
  # The name of the copied folder does not fit its note.
  expect_warning(first <- st_rebuild_catalog(dry_run = FALSE), "notes")
  expect_identical(first$notes_differ$version_id, "zzz")
  expect_identical(nrow(first$uncertain), 0L)
  expect_identical(st_latest("x.rds"), last)
  fs::file_copy(file.path(original, "sidecar.json"), note, overwrite = TRUE)
  fs::file_delete(.st_catalog_path())
  result <- suppressWarnings(st_rebuild_catalog(dry_run = FALSE))
  expect_match(result$uncertain$reason, "several matching notes")
  expect_identical(result$uncertain$file, "x.rds")
  expect_identical(st_latest("x.rds"), "zzz")
  expect_identical(.st_catalog_read()$versions$save_number, c(NA, 1L))
})

test_that("without a live note the clock decides until a new save", {
  local_repair_store()
  first <- repair_save(1L, 3L)
  repair_save(2L, 2L)
  fs::file_delete(c(.st_catalog_path(), .st_sidecar_path("x.rds")))
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "uncertain")
  expect_identical(result$uncertain$file, "x.rds")
  expect_identical(st_latest("x.rds"), first)
  last <- repair_save(3L, 1L)
  expect_identical(st_latest("x.rds"), last)
  expect_identical(.st_catalog_read()$versions$save_number, c(NA, NA, 1L))
})

test_that("only this store counts, including hidden and reserved folder names", {
  root <- local_repair_store()
  files <- c("raw/versions/part.rds", "raw/executions/ok.rds",
    "raw/stmeta/ok.rds", ".hidden/sample.data")
  for (file in files) st_save(1L, file, format = "rds", verbose = FALSE)
  before <- lapply(files, st_versions)
  other <- file.path(root, "second")
  st_init(other, alias = "second", state_dir = ".internal", verbose = FALSE)
  st_save(2L, "other.rds", alias = "second", verbose = FALSE)
  fs::dir_copy(file.path(root, "raw"), file.path(root, ".stamp", "raw"))
  fs::file_delete(.st_catalog_path())
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "left out")
  expect_identical(result$files, length(files))
  # The copies inside the state folder are named one by one.
  expect_setequal(result$left_out$file, c("second",
    ".stamp/raw/versions/part.rds", ".stamp/raw/executions/ok.rds",
    ".stamp/raw/stmeta/ok.rds"))
  expect_equal(lapply(files, st_versions), before)
})

test_that("incomplete copies and damaged or misplaced notes are reported", {
  local_repair_store()
  good <- repair_save(1L, 2L)
  source <- .st_version_dir("x.rds", good)
  cases <- c("crash", "missing", "unreadable", "no-time", "wrong-place")
  for (id in cases) {
    folder <- file.path(dirname(source), id)
    fs::dir_copy(source, folder)
    note <- file.path(folder, "sidecar.json")
    switch(id,
      crash = fs::file_move(file.path(folder, "artifact"),
        file.path(folder, "artifact.tmp")),
      missing = fs::file_delete(note),
      unreadable = writeLines("{", note),
      `no-time` = jsonlite::write_json(list(path = st_read_sidecar("x.rds")$path),
        note, auto_unbox = TRUE),
      `wrong-place` = jsonlite::write_json(list(path = "/other.rds",
        created_at = "2020"), note, auto_unbox = TRUE)
    )
  }
  fs::file_delete(.st_catalog_path())
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "left out")
  expect_setequal(result$left_out$version_id, cases)
  expect_true(all(nzchar(result$left_out$reason)))
  expect_identical(st_versions("x.rds")$version_id, good)
  expect_true(all(dir.exists(file.path(dirname(source), cases))))
})

test_that("a missing parents file falls back to the note, a different one wins", {
  local_repair_store()
  a <- st_save(1L, "a.rds", verbose = FALSE)
  b <- st_save(2L, "b.rds", verbose = FALSE)
  child <- st_save(3L, "c.rds", verbose = FALSE,
    parents = list(a[c("path", "version_id")]))
  before <- st_children("a.rds")
  folder <- .st_version_dir("c.rds", child$version_id)
  fs::file_delete(c(file.path(folder, "parents.json"), .st_catalog_path()))
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "parents")
  expect_identical(result$parents, 1L)
  expect_identical(result$parents_differ$version_id, child$version_id)
  expect_equal(st_children("a.rds"), before)
  .st_version_write_parents(folder, list(b[c("path", "version_id")]))
  fs::file_delete(.st_catalog_path())
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "parents")
  expect_identical(result$parents_differ$version_id, child$version_id)
  expect_identical(nrow(st_children("a.rds")), 0L)
  expect_identical(st_children("b.rds")$child_version, child$version_id)
  writeLines("[{", file.path(folder, "parents.json"))
  fs::file_delete(.st_catalog_path())
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "parents")
  expect_identical(result$parents_differ$version_id, child$version_id)
  expect_equal(st_children("a.rds"), before)
})

test_that("damage to data does not silently promote an older version", {
  root <- local_repair_store()
  repair_save(1L, 1L)
  request <- repair_request(root, "x.rds")
  saved <- st_save(2L, "x.rds", request = request, verbose = FALSE)
  .st_execution_success("x.rds", request, saved)
  expect_identical(st_execution_info("x.rds")$state, "success")
  before <- st_versions("x.rds")
  writeLines("damage", file.path(.st_version_dir("x.rds", saved$version_id),
    "artifact"))
  fs::file_delete(.st_catalog_path())
  st_rebuild_catalog(dry_run = FALSE)
  expect_equal(st_versions("x.rds"), before)
  expect_identical(st_execution_info("x.rds")$state, "invalid")
})

test_that("a record without a version supplies the ID, pending records do not", {
  root <- local_repair_store()
  repair_failure(root)
  id <- .st_catalog_read()$store_id
  before <- st_execution_info("out.rds")
  pending <- file.path(root, "out.rds", "executions", "pending")
  fs::dir_create(pending)
  writeLines("broken", file.path(pending, "receipt.json"))
  fs::file_delete(.st_catalog_path())
  result <- st_rebuild_catalog(dry_run = FALSE)
  expect_identical(result$files, 0L)
  expect_identical(result$store_id, id)
  expect_identical(st_execution_info("out.rds"), before)
})

test_that("conflicting records and bad checksums block a repair", {
  root <- local_repair_store()
  repair_failure(root)
  other <- local_alias("other")
  repair_failure(other, "second.rds", "other")
  folder <- file.path(root, "second.rds")
  fs::dir_copy(file.path(other, "second.rds"), folder)
  fs::file_delete(.st_catalog_path())
  expect_error(st_rebuild_catalog(dry_run = FALSE), "store ID")
  marker <- fs::dir_ls(folder, recurse = TRUE, regexp = "/COMMITTED$")
  writeLines("wrong", marker)
  expect_error(st_rebuild_catalog(dry_run = FALSE), "checksum")
  expect_false(file.exists(.st_catalog_path()))
})

test_that("a batch blocks repair before its catalog exists", {
  local_repair_store()
  st_batch_start("default")
  repair_save(1L, 1L)
  expect_error(st_rebuild_catalog(dry_run = FALSE), "batch")
  expect_false(file.exists(.st_catalog_path()))
  expect_identical(st_batch_finish(), 1L)
})

test_that("a temporary read failure cannot replace a good catalog", {
  local_repair_store()
  repair_save(1L, 2L)
  repair_save(2L, 1L)
  path <- .st_catalog_path()
  before <- st_hash_file(path)
  files <- list.files(dirname(path))
  read <- .st_read_qs2
  first <- TRUE
  local_mocked_bindings(.st_read_qs2 = function(...) {
    if (first) {
      first <<- FALSE
      stop("drive fault")
    }
    read(...)
  })
  expect_error(st_rebuild_catalog(dry_run = FALSE), "drive")
  expect_false(first)
  expect_identical(list.files(dirname(path)), files)
  expect_identical(st_hash_file(path), before)
  expect_identical(.st_catalog_read()$versions$save_number, 1:2)
})

test_that("a failed write leaves the damaged catalog in place", {
  local_repair_store()
  repair_save(1L, 1L)
  path <- .st_catalog_path()
  writeLines("broken", path)
  local_mocked_bindings(.st_write_qs2 = function(...) {
    expect_identical(readLines(path), "broken")
    stop("write fault")
  })
  expect_error(st_rebuild_catalog(dry_run = FALSE), "write fault")
  expect_identical(readLines(path), "broken")
})

test_that("a failed directory listing or note read stops before writing", {
  root <- local_repair_store()
  id <- repair_save(1L, 1L)
  path <- .st_catalog_path()
  writeLines("broken", path)
  note <- file.path(.st_version_dir("x.rds", id), "sidecar.json")
  # Opening a directory as a note fails even when running as an administrator.
  fs::file_delete(note)
  fs::dir_create(note)
  expect_error(suppressWarnings(st_rebuild_catalog(dry_run = FALSE)),
    "cannot open|directory|read")
  expect_identical(readLines(path), "broken")
  fs::dir_delete(root)
  expect_error(st_rebuild_catalog(), "folder of the store")
  expect_false(dir.exists(root))
})

test_that("modern notes keep their required formats after losing one copy", {
  root <- local_repair_store(mode = "both")
  request <- repair_request(root)
  saved <- st_save(1L, "out.rds", request = request, verbose = FALSE)
  before <- st_versions("out.rds")
  folder <- .st_version_dir("out.rds", saved$version_id)
  fs::file_delete(file.path(folder, "sidecar.qs2"))
  fs::file_delete(.st_catalog_path())
  st_rebuild_catalog(dry_run = FALSE)
  expect_equal(st_versions("out.rds"), before)
  expect_error(st_read_sidecar("out.rds", version_id = saved$version_id),
    "unavailable")
})

test_that("building from folders ignores a readable catalog and writes nothing", {
  root <- local_repair_store()
  one <- repair_save(1L, 3L)
  two <- repair_save(2L, 2L)
  three <- repair_save(3L, 1L)
  path <- .st_catalog_path()
  before <- st_hash_file(path)
  local_mocked_bindings(.st_catalog_read_disk = function(...) stop("read"))
  result <- .st_catalog_from_folders("default")
  expect_identical(result$catalog$artifacts$latest_version_id, three)
  expect_identical(.st_versions("x.rds", "default", result$catalog)$version_id,
    c(three, one, two))
  expect_identical(st_hash_file(path), before)
  expect_match(result$uncertain$reason, "clock")
})

test_that("a root written with ~ keeps the same catalog", {
  home <- as.character(fs::path_norm(withr::local_tempdir()))
  withr::local_envvar(HOME = home, R_FS_HOME = home)
  root <- "~/stores/first"
  expect_identical(as.character(fs::path_expand(root)),
    file.path(home, "stores/first"))
  st_init(root, alias = "tilde", verbose = FALSE)
  id <- st_save(1L, "sub/x.rds", alias = "tilde", verbose = FALSE)$version_id
  before <- .st_catalog_read("tilde")
  result <- .st_catalog_from_folders("tilde")
  expect_identical(result$catalog$artifacts$artifact_id,
    before$artifacts$artifact_id)
  expect_identical(result$catalog$artifacts$path, before$artifacts$path)
  expect_identical(result$catalog$versions$version_id, id)
  expect_identical(nrow(result$left_out), 0L)
})

test_that("a state folder of no registered store stops the repair", {
  root <- local_repair_store()
  st_save(1L, "sub/x.rds", verbose = FALSE)
  st_save(1L, "y.rds", verbose = FALSE)
  fs::dir_create(file.path(root, "sub", ".stamp"))
  fs::file_delete(.st_catalog_path())
  expect_error(st_rebuild_catalog(dry_run = FALSE), "another store")
  expect_false(file.exists(.st_catalog_path()))
  # A registered store is named only when it holds versions.
  st_init(file.path(root, "sub"), alias = "sub", verbose = FALSE)
  st_init(file.path(root, "empty"), alias = "empty", verbose = FALSE)
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "left out")
  expect_identical(result$left_out$file, "sub")
  expect_match(result$left_out$reason, "another store")
  expect_identical(result$files, 1L)
})

test_that("a store without a state folder of its own is read", {
  root <- withr::local_tempdir()
  st_init(root, alias = "flat", state_dir = ".", verbose = FALSE)
  id <- st_save(1L, "x.rds", alias = "flat", verbose = FALSE)$version_id
  expect_identical(.st_catalog_from_folders("flat")$catalog$versions$version_id,
    id)
})

test_that("odd parents are kept as text or reported, and never stop a store", {
  root <- local_repair_store()
  child <- st_save(3L, "c.rds", verbose = FALSE,
    parents = list(list(path = file.path(root, "a.rds"), version_id = 20200101)))
  before <- .st_catalog_read()$parents_index
  expect_equal(.st_catalog_from_folders("default")$catalog$parents_index, before)
  file <- file.path(.st_version_dir("c.rds", child$version_id), "parents.json")
  for (odd in c('[{"path": "a.rds", "version_id": {}}]',
                '[{"path": ["a", "b"], "version_id": "1"}]')) {
    writeLines(odd, file)
    result <- .st_catalog_from_folders("default")
    expect_identical(result$parents_differ$version_id, child$version_id)
    expect_equal(result$catalog$parents_index, before)
  }
})

test_that("a readable qs2 note replaces a damaged JSON one", {
  local_repair_store(mode = "both")
  repair_save(1L, 1L)
  last <- repair_save(2L, 2L)
  before <- st_versions("x.rds")
  writeLines("{", file.path(.st_version_dir("x.rds", last), "sidecar.json"))
  writeLines("{", .st_sidecar_path("x.rds"))
  fs::file_delete(.st_catalog_path())
  result <- st_rebuild_catalog(dry_run = FALSE)
  expect_identical(nrow(result$left_out) + nrow(result$uncertain), 0L)
  expect_equal(st_versions("x.rds"), before)
})

test_that("a note that arrives incomplete is a drive fault, not damage", {
  local_repair_store()
  repair_save(1L, 1L)
  read <- base::readBin
  local_mocked_bindings(.package = "base",
    readBin = function(con, what, n = 1L, ...) read(con, what, min(n, 20L), ...))
  expect_error(.st_catalog_from_folders("default"), "Cannot read")
})

test_that("the live note must name the data, and stray files are ignored", {
  local_repair_store()
  first <- repair_save(1L, 1L)
  second <- repair_save(2L, 1L)
  versions <- dirname(.st_version_dir("x.rds", first))
  writeLines("", file.path(versions, ".DS_Store"))
  # Same time, other data: only the content tells the two apart.
  for (id in c(first, second)) {
    fs::file_copy(file.path(versions, id, "sidecar.json"),
      .st_sidecar_path("x.rds"), overwrite = TRUE)
    result <- .st_catalog_from_folders("default")
    expect_identical(result$catalog$artifacts$latest_version_id, id)
    expect_identical(nrow(result$left_out), 0L)
  }
})

test_that("an unknown store inside this one stops the repair", {
  root <- local_repair_store()
  st_save(1L, "x.rds", verbose = FALSE)
  # A file with the name of a catalog is an ordinary file.
  st_save(1L, "raw/catalog.qs2", format = "rds", verbose = FALSE)
  made <- withr::local_tempdir()
  fs::file_delete(.st_catalog_path())
  states <- c(one = "meta", two = "deep/meta", three = ".")
  for (name in names(states)) {
    st_init(file.path(made, name), alias = paste0("made-", name),
      state_dir = states[[name]], verbose = FALSE)
    st_save(2L, "inner.rds", alias = paste0("made-", name), verbose = FALSE)
    inner <- file.path(root, "sub", name)
    fs::dir_create(dirname(inner))
    fs::dir_copy(file.path(made, name), inner)
    expect_error(st_rebuild_catalog(dry_run = FALSE), "another store")
    expect_false(file.exists(.st_catalog_path()))
    st_init(inner, alias = name, state_dir = states[[name]], verbose = FALSE)
    result <- .st_catalog_from_folders("default")
    expect_setequal(basename(result$catalog$artifacts$path),
      c("x.rds", "catalog.qs2"))
    expect_true(paste0("sub/", name) %in% result$left_out$file)
  }
})

test_that("capital letters in stamp's own folders do not matter", {
  root <- local_repair_store()
  before <- repair_save(1L, 1L)
  repair_failure(root)
  id <- .st_catalog_read()$store_id
  skip_if_not(file.exists(toupper(.st_sidecar_path("x.rds"))),
    "names on this drive differ by capital letters")
  rename <- function(from, to) {
    fs::file_move(from, paste0(from, ".temporary"))
    fs::file_move(paste0(from, ".temporary"), file.path(dirname(from), to))
  }
  rename(dirname(.st_version_dir("x.rds", before)), "Versions")
  rename(file.path(root, "out.rds", "executions"), "Executions")
  result <- .st_catalog_from_folders("default")
  expect_identical(result$catalog$versions$version_id, before)
  expect_identical(result$catalog$store_id, id)
})

test_that("a missing store is not repaired into an empty one", {
  root <- local_repair_store()
  repair_save(1L, 1L)
  fs::dir_delete(root)
  expect_error(st_rebuild_catalog(dry_run = FALSE), "folder of the store")
  expect_false(dir.exists(root))
})

test_that("a parent list that lost a field gives way to the note", {
  local_repair_store()
  parents <- lapply(c("a.rds", "b.rds"), function(file) {
    st_save(file, file, verbose = FALSE)[c("path", "version_id")]
  })
  child <- st_save(3L, "c.rds", verbose = FALSE, parents = parents)
  before <- .st_catalog_read()$parents_index
  folder <- .st_version_dir("c.rds", child$version_id)
  file <- file.path(folder, "parents.json")
  damaged <- parents
  damaged[[2L]]$version_id <- NULL
  for (odd in list(damaged, damaged[2L], damaged[[2L]], "a.rds")) {
    jsonlite::write_json(odd, file, auto_unbox = TRUE)
    result <- .st_catalog_from_folders("default")
    expect_identical(result$parents_differ$version_id, child$version_id)
    expect_equal(result$catalog$parents_index, before)
  }
  # With both lists damaged, what can be read is kept and reported.
  jsonlite::write_json(damaged, file, auto_unbox = TRUE)
  note <- file.path(folder, "sidecar.json")
  meta <- jsonlite::read_json(note)
  meta$parents <- damaged
  jsonlite::write_json(meta, note, auto_unbox = TRUE)
  result <- .st_catalog_from_folders("default")
  expect_identical(result$parents_differ$version_id, child$version_id)
  expect_identical(result$catalog$parents_index$parent_version_id,
    parents[[1L]]$version_id)
})

test_that("an empty JSON note gives way to a qs2 one", {
  local_repair_store(mode = "both")
  repair_save(1L, 2L)
  last <- repair_save(2L, 1L)
  before <- st_versions("x.rds")
  writeLines("{}", file.path(.st_version_dir("x.rds", last), "sidecar.json"))
  writeLines("{}", .st_sidecar_path("x.rds"))
  result <- .st_catalog_from_folders("default")
  expect_identical(nrow(result$left_out), 0L)
  expect_identical(result$catalog$artifacts$latest_version_id, last)
  expect_setequal(result$catalog$versions$version_id, before$version_id)
})

test_that("a folder called COMMITTED is not the mark of a record", {
  local_repair_store()
  st_save(1L, "d/executions/job/COMMITTED/x.rds", verbose = FALSE)
  result <- .st_catalog_from_folders("default")
  expect_identical(nrow(result$catalog$versions), 1L)
  expect_null(result$catalog$store_id)
})

test_that("a long note with an empty field is read whole", {
  local_repair_store()
  id <- repair_save(1L, 1L)
  note <- file.path(.st_version_dir("x.rds", id), "sidecar.json")
  meta <- jsonlite::read_json(note)
  meta$code_hash <- structure(list(), names = character())
  meta$comment <- strrep("a", 200000L)
  jsonlite::write_json(meta, note, auto_unbox = TRUE)
  versions <- .st_catalog_from_folders("default")$catalog$versions
  expect_identical(versions$version_id, id)
  expect_identical(versions$code_hash, NA_character_)
})

test_that("a store below a folder called versions names no empty store", {
  root <- file.path(withr::local_tempdir(), "versions", "one")
  st_init(root, alias = "below", verbose = FALSE)
  st_init(file.path(root, "empty"), alias = "empty", verbose = FALSE)
  expect_identical(nrow(.st_catalog_from_folders("below")$left_out), 0L)
})

test_that("no name or depth of a state folder lets another store in", {
  root <- local_repair_store()
  st_save(1L, "x.rds", verbose = FALSE)
  fs::file_delete(.st_catalog_path())
  made <- withr::local_tempdir()
  # The parent of `.stamp` is not always the root of the store.
  st_init(made, alias = "made", state_dir = "state/.stamp", verbose = FALSE)
  st_save(2L, "inner.rds", alias = "made", verbose = FALSE)
  inner <- file.path(root, "sub")
  fs::dir_copy(made, inner)
  expect_error(st_rebuild_catalog(dry_run = FALSE), "another store")
  # The same without its catalog.
  fs::file_delete(file.path(inner, "state/.stamp/catalog.qs2"))
  expect_error(st_rebuild_catalog(dry_run = FALSE), "another store")
  expect_false(file.exists(.st_catalog_path()))
  st_init(inner, alias = "inner", state_dir = "state/.stamp", verbose = FALSE)
  result <- .st_catalog_from_folders("default")
  expect_identical(basename(result$catalog$artifacts$path), "x.rds")
  expect_identical(result$left_out$file, "sub")
})

test_that("a user folder named like the state folder is an ordinary one", {
  root <- withr::local_tempdir()
  st_init(root, alias = "named", state_dir = "meta", verbose = FALSE)
  st_save(1L, "sub/meta/x.rds", alias = "named", verbose = FALSE)
  st_save(1L, "sub/y.rds", alias = "named", verbose = FALSE)
  expect_identical(nrow(.st_catalog_from_folders("named")$catalog$versions), 2L)
  # With the folders that st_init() makes, it is the state of a store.
  fs::dir_create(file.path(root, "sub/meta", c("temp", "logs")))
  expect_error(.st_catalog_from_folders("named"), "another store")
})

test_that("two copies of a note that disagree are compared and reported", {
  local_repair_store(mode = "both")
  first <- repair_save(1L, 1L)
  repair_save(2L, 2L)
  before <- .st_catalog_read()$versions
  clean <- .st_catalog_from_folders("default")
  expect_identical(nrow(clean$notes_differ), 0L)
  note <- file.path(.st_version_dir("x.rds", first), "sidecar.json")
  text <- readLines(note)
  recovered <- function(from, to) {
    writeLines(sub(from, to, text, fixed = TRUE), note)
    expect_false(identical(readLines(note), text))
    .st_catalog_from_folders("default")
  }
  row <- function(result) {
    result$catalog$versions[result$catalog$versions$version_id == first]
  }
  # A lost field comes from the other copy.
  result <- recovered("\"content_hash\"", "\"content_hasj\"")
  expect_identical(row(result)$content_hash,
    before$content_hash[before$version_id == first])
  expect_identical(result$notes_differ$version_id, first)
  expect_identical(result$notes_differ$fields, "content_hash")
  # A changed one is named: nothing says which copy is right.
  size <- before$size_bytes[before$version_id == first]
  result <- recovered(paste0("\"size_bytes\": ", size),
    paste0("\"size_bytes\": 9", size))
  expect_identical(result$notes_differ$fields, "size_bytes")
  fs::file_delete(.st_catalog_path())
  expect_warning(st_rebuild_catalog(dry_run = FALSE), "notes")
})

test_that("the lock of an unknown store stops the repair too", {
  root <- withr::local_tempdir()
  st_init(root, alias = "outer", state_dir = "meta", verbose = FALSE)
  st_save(1L, "x.rds", alias = "outer", verbose = FALSE)
  made <- withr::local_tempdir()
  st_init(made, alias = "made", state_dir = "meta", verbose = FALSE)
  st_save(2L, "inner.rds", alias = "made", verbose = FALSE)
  # A copy without the list and without the empty folders of its state.
  fs::dir_copy(made, file.path(root, "sub"))
  state <- file.path(root, "sub", "meta")
  fs::file_delete(file.path(state, "catalog.qs2"))
  fs::dir_delete(file.path(state, c("temp", "logs")))
  expect_gt(length(list.files(state)), 0L)
  expect_error(.st_catalog_from_folders("outer"), "another store")
})

test_that("every version folder is either in the catalog or named", {
  root <- withr::local_tempdir()
  st_init(root, alias = "meta", state_dir = "meta", verbose = FALSE)
  local_st_opts(versioning = "content", retain_versions = Inf)
  st_save(1L, "x.rds", alias = "meta", verbose = FALSE)
  # stamp lets a file be saved inside its own state folder.
  first <- st_save(1L, "meta/sales.rds", alias = "meta", verbose = FALSE)
  second <- st_save(2L, "meta/sales.rds", alias = "meta", verbose = FALSE)
  # An older version folder that lost everything in it.
  empty <- file.path(dirname(.st_version_dir("x.rds",
    st_latest("x.rds", "meta"), alias = "meta")), "emptied")
  fs::dir_create(empty)
  writeLines("", file.path(dirname(empty), ".DS_Store"))
  result <- .st_catalog_from_folders("meta")
  expect_identical(nrow(result$catalog$versions), 1L)
  expect_setequal(result$left_out$version_id,
    c(first$version_id, second$version_id, "emptied"))
  expect_setequal(result$left_out$file, c("meta/sales.rds", "x.rds"))
  # A version folder that also looks like a file.
  id <- result$catalog$versions$version_id
  fs::dir_create(file.path(dirname(empty), id, "stmeta"))
  expect_true(id %in% .st_catalog_from_folders("meta")$left_out$version_id)
})

test_that("current notes that disagree make the newest version uncertain", {
  local_repair_store(mode = "both")
  old <- repair_save(1L, 2L)
  repair_save(2L, 1L)
  expect_identical(.st_catalog_from_folders("default")$uncertain$reason,
    "the clock disagrees with the live note")
  # An older JSON note was put back, the qs2 one is the current one.
  fs::file_copy(file.path(.st_version_dir("x.rds", old), "sidecar.json"),
    .st_sidecar_path("x.rds"), overwrite = TRUE)
  result <- .st_catalog_from_folders("default")
  expect_identical(result$uncertain$file, "x.rds")
  expect_match(result$uncertain$reason, "two copies")
})

test_that("two copies are compared on place and required formats too", {
  root <- local_repair_store(mode = "both")
  a <- st_save(1L, "a.rds", verbose = FALSE)
  request <- repair_request(root, parents = list(a[c("path", "version_id")]))
  saved <- st_save(2L, "out.rds", request = request, verbose = FALSE,
    parents = list(a[c("path", "version_id")]))
  before <- .st_catalog_from_folders("default")
  expect_identical(nrow(before$notes_differ), 0L)
  note <- file.path(.st_version_dir("out.rds", saved$version_id), "sidecar.json")
  meta <- jsonlite::read_json(note)
  write <- function(meta) {
    jsonlite::write_json(meta, note, auto_unbox = TRUE, digits = NA)
    .st_catalog_from_folders("default")
  }
  odd <- meta
  odd$attrs$stamp$sidecars <- "json"
  expect_identical(write(odd)$notes_differ$fields, "sidecars")
  odd <- meta
  odd$path <- "/elsewhere/other.rds"
  result <- write(odd)
  expect_identical(result$notes_differ$fields, "path")
  expect_equal(result$catalog, before$catalog)
})

test_that("a file that lost all its versions is named", {
  root <- local_repair_store()
  st_save(1L, "x.rds", verbose = FALSE)
  st_save(2L, "sub/y.rds", verbose = FALSE)
  fs::dir_delete(file.path(root, "sub", "y.rds", "versions"))
  result <- .st_catalog_from_folders("default")
  expect_identical(basename(result$catalog$artifacts$path), "x.rds")
  expect_identical(result$left_out$file, "sub/y.rds")
  expect_identical(result$left_out$reason, "no saved versions")
  # Also when it is the only file.
  fs::dir_delete(file.path(root, "x.rds", "versions"))
  expect_setequal(.st_catalog_from_folders("default")$left_out$file,
    c("x.rds", "sub/y.rds"))
})

test_that("a record inside the state folder keeps the store ID", {
  root <- withr::local_tempdir()
  st_init(root, alias = "inside", state_dir = "meta", verbose = FALSE)
  repair_failure(root, "meta/out.rds", "inside")
  id <- .st_catalog_read("inside")$store_id
  before <- st_execution_info("meta/out.rds", alias = "inside")
  fs::file_delete(.st_catalog_path("inside"))
  expect_identical(st_rebuild_catalog("inside", FALSE)$store_id, id)
  expect_identical(st_execution_info("meta/out.rds", alias = "inside"), before)
})

test_that("a saved file called catalog is an ordinary one", {
  root <- local_repair_store()
  st_save(1L, "catalog", format = "rds", verbose = FALSE)
  st_save(1L, "sub/catalog", format = "rds", verbose = FALSE)
  fs::file_create(file.path(root, "sub", "catalog", "catalog.lock"))
  expect_identical(nrow(.st_catalog_from_folders("default")$catalog$versions),
    2L)
})

test_that("a pointer to a lost record stops the repair", {
  root <- local_repair_store()
  repair_failure(root)
  id <- .st_catalog_read()$store_id
  fs::file_delete(.st_catalog_path())
  records <- file.path(root, "out.rds", "executions")
  kept <- withr::local_tempdir()
  fs::dir_copy(records, file.path(kept, "all"))
  put_back <- function() {
    if (dir.exists(records)) fs::dir_delete(records)
    fs::dir_copy(file.path(kept, "all"), records)
  }
  pointer <- file.path(root, "out.rds", "current-execution.json")
  text <- readLines(pointer, warn = FALSE)
  losses <- list(
    mark = function() fs::file_delete(fs::dir_ls(records, recurse = TRUE,
      regexp = "/COMMITTED$")),
    all = function() fs::dir_delete(records)
  )
  for (loss in losses) {
    for (content in c(text, "{")) {
      writeLines(content, pointer)
      loss()
      expect_error(st_rebuild_catalog(dry_run = FALSE), "current-execution")
      put_back()
    }
  }
  # A damaged pointer next to its records does not hide the store ID.
  writeLines("{", pointer)
  expect_identical(.st_catalog_from_folders("default")$catalog$store_id, id)
  # Without the pointer nothing names the lost record: the way out.
  losses$all()
  fs::file_delete(pointer)
  # A saved file with the name of the pointer is an ordinary one.
  st_save(1L, "current-execution.json", format = "rds", verbose = FALSE)
  expect_null(.st_catalog_from_folders("default")$catalog$store_id)
})

test_that("a field that the only note lost is named", {
  local_repair_store()
  first <- repair_save(1L, 1L)
  repair_save(2L, 2L)
  expect_identical(nrow(.st_catalog_from_folders("default")$notes_differ), 0L)
  note <- file.path(.st_version_dir("x.rds", first), "sidecar.json")
  text <- readLines(note)
  for (field in c("format", "size_bytes", "content_hash", "code_hash",
                  "parents")) {
    writeLines(sub(paste0('"', field, '"'), '"other"', text, fixed = TRUE), note)
    result <- .st_catalog_from_folders("default")
    expect_identical(result$notes_differ$version_id, first)
    expect_identical(result$notes_differ$fields, field)
  }
  fs::file_delete(.st_catalog_path())
  expect_warning(st_rebuild_catalog(dry_run = FALSE), "notes")
})

test_that("a file called catalog without its current note is ordinary", {
  local_repair_store()
  st_save(1L, "catalog", format = "rds", verbose = FALSE)
  fs::file_delete(.st_sidecar_path("catalog"))
  result <- .st_catalog_from_folders("default")
  expect_identical(nrow(result$catalog$versions), 1L)
  expect_identical(result$uncertain$file, "catalog")
})

test_that("a value that cannot be right counts as lost", {
  local_repair_store()
  first <- repair_save(1L, 1L)
  repair_save(2L, 2L)
  note <- file.path(.st_version_dir("x.rds", first), "sidecar.json")
  text <- readLines(note)
  meta <- jsonlite::read_json(note)
  damaged <- function(from, to) {
    changed <- sub(from, to, text, fixed = TRUE)
    expect_false(identical(changed, text))
    writeLines(changed, note)
    .st_catalog_from_folders("default")
  }
  # Without a real time, a policy by days would delete the version.
  for (time in c("2020-01-01T12:00:00.000000[", "2020-13-01T12:00:00.000000Z",
                 "2020-01-01T12:00:00.000000Zz")) {
    result <- damaged(meta$created_at, time)
    expect_identical(result$left_out$version_id, first)
    expect_match(result$left_out$reason, "save time")
  }
  result <- damaged(meta$content_hash, sub(".$", "g", meta$content_hash))
  expect_identical(result$notes_differ$fields, "content_hash")
  result <- damaged(paste0(": ", meta$size_bytes), paste0(": -", meta$size_bytes))
  expect_identical(result$notes_differ$fields, "size_bytes")
  # The format may be one of the user's own: it is named, and kept.
  result <- damaged('"rds"', '"mine"')
  expect_identical(result$notes_differ$fields, "format")
  writeLines(text, note)
  latest <- file.path(dirname(dirname(note)), st_latest("x.rds"), "sidecar.json")
  writeLines(sub('"rds"', '"mine"', readLines(latest), fixed = TRUE), latest)
  result <- .st_catalog_from_folders("default")
  expect_identical(result$catalog$artifacts$format, "mine")
  expect_identical(result$notes_differ$fields, "format")
})

test_that("a real time in the other copy replaces a damaged one", {
  local_repair_store(mode = "both")
  first <- repair_save(1L, 1L)
  repair_save(2L, 2L)
  before <- .st_catalog_from_folders("default")
  note <- file.path(.st_version_dir("x.rds", first), "sidecar.json")
  writeLines(sub("000Z", "000[", readLines(note), fixed = TRUE), note)
  result <- .st_catalog_from_folders("default")
  expect_equal(result$catalog, before$catalog)
  expect_identical(result$notes_differ$fields, "created_at")
})

test_that("the version ID shows a changed time, content or code", {
  local_repair_store(mode = "json")
  code <- function(x) x
  local_mocked_bindings(.st_now_utc = function() "2020-01-01T10:20:40.000000Z")
  first <- st_save(1L, "x.rds", code = code, verbose = FALSE)$version_id
  repair_save(2L, 2L)
  expect_identical(nrow(.st_catalog_from_folders("default")$notes_differ), 0L)
  note <- file.path(.st_version_dir("x.rds", first), "sidecar.json")
  text <- readLines(note)
  meta <- jsonlite::read_json(note)
  other <- function(hash) chartr("0123456789abcdef", "123456789abcdef0", hash)
  for (change in list(c("10:20:40", "10:20:41"),
                      c(meta$content_hash, other(meta$content_hash)),
                      c(meta$code_hash, other(meta$code_hash)))) {
    writeLines(sub(change[1L], change[2L], text, fixed = TRUE), note)
    result <- .st_catalog_from_folders("default")
    expect_identical(result$notes_differ$version_id, first)
    expect_identical(result$notes_differ$fields, "version_id")
    expect_identical(result$catalog$versions[, .N], 2L)
  }
  # A second that does not exist is no time at all.
  writeLines(sub("10:20:40", "10:20:60", text, fixed = TRUE), note)
  result <- .st_catalog_from_folders("default")
  expect_identical(result$left_out$version_id, first)
  expect_match(result$left_out$reason, "save time")
})

test_that("of two copies of a note the one that fits the version ID counts", {
  local_repair_store(mode = "both")
  first <- repair_save(1L, 1L)
  repair_save(2L, 2L)
  before <- .st_catalog_from_folders("default")
  note <- file.path(.st_version_dir("x.rds", first), "sidecar.json")
  text <- readLines(note)
  for (time in c("2020-01-01T12:00:01", "2020-01-01T12:00:60")) {
    writeLines(sub("2020-01-01T12:00:00", time, text, fixed = TRUE), note)
    result <- .st_catalog_from_folders("default")
    expect_equal(result$catalog, before$catalog)
    expect_identical(result$notes_differ$fields, "created_at")
  }
})

test_that("a file copied by hand to another folder is not a second file", {
  root <- local_repair_store()
  repair_save(1L, 1L, "sub/x.rds")
  parent <- st_save(5L, "a.rds", verbose = FALSE)
  last <- st_save(2L, "sub/x.rds", verbose = FALSE,
    parents = list(parent[c("path", "version_id")]))$version_id
  before <- .st_catalog_read()
  fs::dir_copy(file.path(root, "sub", "x.rds"), file.path(root, "x.rds"))
  fs::file_delete(.st_catalog_path())
  expect_warning(result <- st_rebuild_catalog(dry_run = FALSE), "left out")
  expect_identical(result$left_out$file, c("x.rds", "x.rds"))
  expect_match(result$left_out$reason, "copy of sub/x.rds")
  after <- .st_catalog_read()
  expect_setequal(after$versions$version_id, before$versions$version_id)
  expect_equal(after$parents_index, before$parents_index)
  expect_identical(st_latest("sub/x.rds"), last)
  # A file that was moved by hand stays listed, and is named.
  fs::dir_delete(file.path(root, "sub"))
  fs::dir_delete(file.path(root, "x.rds"))
  st_save(1L, "deep/y.rds", verbose = FALSE)
  fs::file_move(file.path(root, "deep", "y.rds"), file.path(root, "y.rds"))
  result <- .st_catalog_from_folders("default")
  expect_true("y.rds" %in% basename(result$catalog$artifacts$path))
  expect_identical(result$notes_differ$file, "y.rds")
})

test_that("versions with an identifier made from an address are confirmed", {
  root <- local_repair_store("old")
  # As older releases did: the identifier of the file is its address.
  local_mocked_bindings(.st_artifact_id = function(path, ...) {
    secretbase::siphash13(.st_norm_path(path))
  })
  first <- st_save(1L, "sub/x.rds", alias = "old", verbose = FALSE)$version_id
  st_save(2L, "sub/x.rds", alias = "old", verbose = FALSE)
  result <- .st_catalog_from_folders("old")
  expect_identical(nrow(result$catalog$versions), 2L)
  expect_identical(nrow(result$notes_differ), 0L)
  note <- list.files(file.path(root, "sub/x.rds/versions", first),
    "sidecar.json", full.names = TRUE)
  text <- readLines(note)
  time <- jsonlite::read_json(note)$created_at
  writeLines(sub(time, sub("^20", "19", time), text, fixed = TRUE), note)
  expect_identical(.st_catalog_from_folders("old")$notes_differ$fields,
    "version_id")
})

test_that("a parent whose version is here is found by that version", {
  root <- local_repair_store("origin")
  parents <- lapply(c("a.rds", "sub/b.rds"), function(file) {
    st_save(file, file, alias = "origin", verbose = FALSE)[c("path", "version_id")]
  })
  for (child in c("c.rds", "d.rds")) {
    st_save(child, child, alias = "origin", verbose = FALSE, parents = parents)
  }
  moved <- withr::local_tempdir()
  fs::dir_copy(root, moved, overwrite = TRUE)
  st_init(moved, alias = "elsewhere", verbose = FALSE)
  before <- .st_catalog_from_folders("elsewhere")
  expect_identical(nrow(before$parents_differ), 0L)
  expect_equal(before$catalog$parents_index, .st_catalog_read("elsewhere")$parents_index,
    ignore_attr = TRUE)
  # The note of one child records another root: its end is still right.
  note <- list.files(file.path(moved, "c.rds/versions"), "sidecar.json",
    recursive = TRUE, full.names = TRUE)
  meta <- jsonlite::read_json(note)
  text <- readLines(note)
  at <- grep('^  "path"', text)[1L]
  text[at] <- sub(meta$path, sub("^/.", "/~", meta$path), text[at], fixed = TRUE)
  writeLines(text, note)
  result <- .st_catalog_from_folders("elsewhere")
  expect_equal(result$catalog, before$catalog)
  expect_identical(result$parents_differ$file, "c.rds")
})

test_that("an address that no other note records does not place a parent", {
  root <- local_repair_store("first")
  save <- function(value, file, alias, ...) {
    st_save(value, file, alias = alias, verbose = FALSE, ...)[
      c("path", "version_id")]
  }
  old <- save(1L, "a.rds", "first")
  save(2L, "c.rds", "first", parents = list(old))
  save(3L, "a.rds", "first")
  suppressMessages(st_prune_versions("a.rds", 1L, dry_run = FALSE,
    alias = "first"))
  copy <- withr::local_tempdir()
  fs::dir_copy(root, copy, overwrite = TRUE)
  st_init(copy, alias = "second", verbose = FALSE)
  # A parent in the first store stays there. It is named, for its version is
  # here too: a damaged address could give the same.
  now <- save(4L, "b.rds", "first")
  fs::dir_copy(file.path(root, "b.rds"), file.path(copy, "b.rds"))
  save(5L, "e.rds", "second", parents = list(now))
  links <- .st_catalog_read("second")$parents_index
  before <- .st_catalog_from_folders("second")
  expect_equal(before$catalog$parents_index[order(child_artifact_id)],
    links[order(child_artifact_id)], ignore_attr = TRUE)
  expect_identical(before$parents_differ$file, "e.rds")
  # The version of the parent was pruned, so only the address can place it.
  note <- list.files(file.path(copy, "c.rds/versions"), "sidecar.json",
    recursive = TRUE, full.names = TRUE)
  meta <- jsonlite::read_json(note)
  text <- readLines(note)
  at <- grep('^  "path"', text)[1L]
  text[at] <- sub(meta$path, sub("^/.", "/~", meta$path), text[at], fixed = TRUE)
  writeLines(text, note)
  result <- .st_catalog_from_folders("second")
  expect_equal(result$catalog$parents_index, before$catalog$parents_index)
  expect_setequal(result$parents_differ$file, c("c.rds", "e.rds"))
})

# A store at another address, with a child of a version that was pruned.
repair_moved_store <- function(name, env = parent.frame()) {
  root <- local_repair_store(paste0(name, "-old"), env = env)
  save <- function(value, file, alias, ...) {
    st_save(value, file, alias = alias, verbose = FALSE, ...)[
      c("path", "version_id")]
  }
  old <- save(1L, "a.rds", paste0(name, "-old"))
  child <- save(2L, "c.rds", paste0(name, "-old"), parents = list(old))
  save(3L, "a.rds", paste0(name, "-old"))
  suppressMessages(st_prune_versions("a.rds", 1L, dry_run = FALSE,
    alias = paste0(name, "-old")))
  # No other note may record the old address of the store.
  fs::dir_delete(file.path(root, "a.rds"))
  copy <- .st_normalize_path(withr::local_tempdir(.local_envir = env))
  fs::dir_copy(root, copy, overwrite = TRUE)
  st_init(copy, alias = name, verbose = FALSE)
  save(4L, "a.rds", name)
  folder <- file.path(copy, "c.rds")
  list(root = copy, old = root, version = child$version_id, parent = old,
    note = file.path(folder, "versions", child$version_id, "sidecar.json"),
    list = file.path(folder, "versions", child$version_id, "parents.json"),
    live = file.path(folder, "stmeta", "c.rds.stmeta.json"))
}

# Give the parents of a version another address.
retype_parents <- function(store, path) {
  parent <- list(path = path, version_id = store$parent$version_id)
  jsonlite::write_json(list(parent), store$list, auto_unbox = TRUE)
  meta <- jsonlite::read_json(store$note)
  meta$parents <- list(parent)
  jsonlite::write_json(meta, store$note, auto_unbox = TRUE, digits = NA)
}

damage_address <- function(note, to = NULL) {
  text <- readLines(note)
  path <- jsonlite::read_json(note)$path
  at <- grep('"path"', text)[1L]
  text[at] <- sub(path, to %||% sub("^/.", "/~", path), text[at], fixed = TRUE)
  writeLines(text, note)
}

test_that("the working folder does not decide who a parent is", {
  store <- repair_moved_store("short")
  id <- st_save(9L, "sub/a.rds", alias = "short", verbose = FALSE)$version_id
  before <- .st_catalog_read("short")$parents_index
  retype_parents(store, "a.rds")
  # The version of the parent is gone: the name counts from the store.
  withr::local_dir(file.path(store$root, "sub"))
  result <- .st_catalog_from_folders("short")
  expect_equal(result$catalog$parents_index, before)
  expect_identical(result$parents_differ$version_id, store$version)
  # Its version gives a better guess, but a copy of another store has it too.
  store$parent$version_id <- id
  retype_parents(store, "a.rds")
  result <- .st_catalog_from_folders("short")
  expect_identical(result$catalog$parents_index$parent_artifact_id,
    .st_artifact_id(file.path(store$root, "sub/a.rds"), "short"))
  expect_identical(result$parents_differ$version_id, store$version)
})

test_that("an address that is typed in another way is the same one", {
  store <- repair_moved_store("typed")
  before <- .st_catalog_read("typed")$parents_index
  for (path in c("//a.rds", "/./a.rds", "/sub/../a.rds")) {
    retype_parents(store, paste0(store$old, path))
    result <- .st_catalog_from_folders("typed")
    expect_equal(result$catalog$parents_index, before)
    expect_identical(nrow(result$parents_differ), 0L)
  }
})

test_that("a parent that nothing can place is named", {
  store <- repair_moved_store("lost")
  before <- .st_catalog_from_folders("lost")
  expect_identical(nrow(before$parents_differ), 0L)
  damage_address(store$note)
  # The current note of the child still has the right address.
  result <- .st_catalog_from_folders("lost")
  expect_equal(result$catalog$parents_index, before$catalog$parents_index)
  expect_identical(result$parents_differ$version_id, store$version)
  # Without it no note has.
  fs::file_delete(store$live)
  result <- .st_catalog_from_folders("lost")
  expect_identical(nrow(result$catalog$parents_index), 1L)
  expect_identical(result$parents_differ$version_id, store$version)
})

test_that("a parent whose address and version disagree is named", {
  store <- repair_moved_store("both")
  id <- st_save(9L, "b.rds", alias = "both", verbose = FALSE)$version_id
  store$parent$version_id <- id
  retype_parents(store, file.path(store$old, "a.rds"))
  result <- .st_catalog_from_folders("both")
  expect_identical(result$catalog$parents_index$parent_artifact_id,
    .st_artifact_id(file.path(store$root, "b.rds"), "both"))
  expect_identical(result$parents_differ$version_id, store$version)
})

test_that("a note that names the present address by accident is seen", {
  store <- repair_moved_store("swap")
  before <- .st_catalog_from_folders("swap")
  # The damage gives an address that other notes confirm.
  damage_address(store$note, file.path(store$root, "c.rds"))
  result <- .st_catalog_from_folders("swap")
  expect_equal(result$catalog$parents_index, before$catalog$parents_index)
  expect_identical(result$parents_differ$version_id, store$version)
  # With the version of the parent here, and no current note to compare.
  id <- st_save(9L, "a.rds", alias = "swap", verbose = FALSE)$version_id
  store$parent$version_id <- id
  retype_parents(store, file.path(store$old, "a.rds"))
  fs::file_delete(store$live)
  result <- .st_catalog_from_folders("swap")
  expect_identical(result$parents_differ$version_id, store$version)
})

test_that("every way to write an address names the same parent or a doubt", {
  homes <- file.path(fs::path_real(withr::local_tempdir()), c("one", "two"))
  fs::dir_create(homes)
  withr::local_envvar(HOME = homes[1L], R_FS_HOME = homes[1L])
  withr::local_dir(withr::local_tempdir())
  local_stamp_state()
  local_st_opts(meta_format = "json", versioning = "content",
    retain_versions = Inf)
  for (start in c("~", homes[1L])) {
    alias <- if (start == "~") "short" else "full"
    root <- file.path(start, alias)
    st_init(root, alias = alias, verbose = FALSE)
    save <- function(value, file, ...) {
      st_save(value, file, alias = alias, verbose = FALSE, ...)$version_id
    }
    first <- save(1L, "sub/a.rds")
    save(1L, "a.rds")
    typed <- c(outer(c("sub/a.rds", "/sub//a.rds", "b/../sub/a.rds"),
      c("~", homes[1L]), function(file, home) file.path(home, alias, file)),
      "sub/a.rds", "./sub/a.rds")
    files <- sprintf("child-%d.rds", seq_along(typed))
    for (i in seq_along(typed)) {
      save(i, files[i],
        parents = list(list(path = typed[i], version_id = first)))
    }
    check <- function(alias, doubt) {
      result <- .st_catalog_from_folders(alias)
      expect_identical(unique(result$catalog$parents_index$parent_artifact_id),
        secretbase::siphash13("sub/a.rds"))
      expect_setequal(result$parents_differ$file, doubt)
    }
    doubt <- files[c(7:8, if (start == "~") 4:6 else 1:3)]
    check(alias, doubt)
    # Without the version of the parent only the address can place it.
    save(2L, "sub/a.rds")
    fs::dir_delete(fs::path_expand(
      file.path(root, "sub/a.rds/versions", first)))
    check(alias, doubt)
    # In another home folder, `~` and the old home are two addresses.
    fs::file_move(file.path(homes[1L], alias), file.path(homes[2L], alias))
    withr::with_envvar(c(HOME = homes[2L], R_FS_HOME = homes[2L]), {
      moved <- paste0(alias, "-moved")
      st_init(file.path(homes[2L], alias), alias = moved, verbose = FALSE)
      result <- .st_catalog_from_folders(moved)
      expect_setequal(result$parents_differ$file, doubt)
      sure <- result$catalog$parents_index[
        !child_version_id %in% result$parents_differ$version_id]
      expect_identical(unique(sure$parent_artifact_id),
        secretbase::siphash13("sub/a.rds"))
      expect_identical(nrow(sure), 3L)
    })
  }
})

test_that("a store in the place of another one does not take its files", {
  base <- withr::local_tempdir()
  local_stamp_state()
  local_st_opts(meta_format = "json", versioning = "content",
    retain_versions = Inf)
  current <- file.path(base, "current")
  st_init(current, alias = "current", verbose = FALSE)
  st_init(file.path(base, "staging"), alias = "staging", verbose = FALSE)
  parent <- st_save(1L, "a.rds", alias = "current", verbose = FALSE)
  st_save(2L, "a.rds", alias = "staging", verbose = FALSE)
  child <- st_save(3L, "c.rds", alias = "staging", verbose = FALSE,
    parents = list(parent[c("path", "version_id")]))
  fs::file_move(current, file.path(base, "archive"))
  fs::file_move(file.path(base, "staging"), current)
  result <- .st_catalog_from_folders("current")
  expect_identical(result$parents_differ$version_id, child$version_id)
})

test_that("a copy of a store does not take the files of the original", {
  home <- as.character(fs::path_real(withr::local_tempdir()))
  withr::local_envvar(HOME = home, R_FS_HOME = home)
  local_stamp_state()
  local_st_opts(meta_format = "json", versioning = "content",
    retain_versions = Inf)
  first <- file.path(home, "first")
  st_init(first, alias = "first", verbose = FALSE)
  parent <- st_save(1L, "a.rds", alias = "first", verbose = FALSE)
  fs::dir_copy(first, file.path(home, "work"))
  st_init("~/work", alias = "work", verbose = FALSE)
  st_save(2L, "a.rds", alias = "work", verbose = FALSE)
  # The copy has that version too, but the parent is in the first store.
  child <- withr::with_dir(first, lapply(c(parent$path, "a.rds"), function(path) {
    st_save(path, "c.rds", alias = "work", verbose = FALSE,
      parents = list(list(path = path, version_id = parent$version_id)))
  }))
  result <- .st_catalog_from_folders("work")
  expect_setequal(result$parents_differ$version_id,
    vapply(child, `[[`, character(1), "version_id"))
})
