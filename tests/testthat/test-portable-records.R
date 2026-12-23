# Every store lives under a disposable directory, even after a move.
portable_store <- function(root = NULL, env = parent.frame()) {
  if (is.null(root)) {
    local_stamp_state(env)
    local_st_opts(default_format = "rds", meta_format = "json",
      versioning = "content", retain_versions = Inf, store_file_hash = TRUE,
      .local_envir = env)
    root <- file.path(withr::local_tempdir(.local_envir = env), "original")
  }
  alias <- basename(tempfile("portable"))
  st_init(root, alias = alias, verbose = FALSE)
  list(root = stamp:::.st_normalize_path(root), alias = alias)
}

portable_move <- function(store) {
  moved <- tempfile("moved", dirname(store$root))
  fs::file_move(store$root, moved)
  portable_store(moved)
}

portable_request <- function(store, file = "result.rds", inputs = character()) {
  parents <- lapply(inputs, function(input) {
    list(path = file.path(store$root, input),
      version_id = st_latest(input, alias = store$alias))
  })
  calculation <- list(hash = "0123456789abcdef",
    algorithm = "siphash13", schema = "v1")
  list(schema = 1L, path = file.path(store$root, file),
    root = !length(parents), parents = parents,
    required_components = "calculation",
    components = list(calculation = calculation),
    semantic_schema = NULL, semantic = list(), format = "rds")
}

portable_plan <- function(request) {
  st_plan_rebuild(request$path, include_targets = TRUE, requests = list(request))
}

portable_build <- function(request) {
  built <- st_rebuild(portable_plan(request),
    rebuild_fun = function(path, parents) list(x = 1:3, format = "rds"))
  expect_identical(built$status, "built", info = built$msg)
  invisible(built)
}

portable_failure <- function(store, request = portable_request(store)) {
  st_record_outcome(request$path, "failed", request, alias = store$alias,
    failure = list(class = "deterministic", message = "Invalid input"))
}

expect_portable_plan <- function(request, decision, reason) {
  plan <- portable_plan(request)
  expect_identical(c(plan$decision, plan$reason), c(decision, reason))
  invisible(plan)
}

portable_dir <- function(store, file = "result.rds") {
  stamp:::.st_execution_path(file, store$alias)$storage_dir
}

portable_receipt <- function(store) {
  list.files(portable_dir(store), "^receipt[.]json$", recursive = TRUE,
    all.files = TRUE, full.names = TRUE)[[1L]]
}

portable_id <- function(store) {
  stamp:::.st_catalog_read(store$alias)[["store_id"]]
}

test_that("a moved store returns local addresses for a parent and child", {
  store <- portable_store()
  portable_build(portable_request(store, "input.rds"))
  portable_build(portable_request(store, inputs = "input.rds"))
  moved <- portable_move(store)
  parent <- portable_request(moved, "input.rds")
  child <- portable_request(moved, inputs = "input.rds")
  for (request in list(parent, child)) {
    expect_portable_plan(request, "skip", "current")
    info <- st_execution_info(request$path, alias = moved$alias)
    expect_identical(info$state, "success")
    expect_identical(info$outcome$request, request)
    expect_identical(info$outcome$artifact$root, moved$root)
    expect_identical(info$outcome$schema, 2L)
  }

  wire <- jsonlite::read_json(portable_receipt(moved))
  expect_identical(wire$artifact, list(store = portable_id(moved),
    path = "result.rds"))
  sidecar <- st_read_sidecar("result.rds", alias = moved$alias)
  expect_identical(sidecar$execution$schema, 1L)
  for (encoded in list(wire$request, sidecar$execution$request)) {
    saved <- stamp:::.st_proof_decode(encoded)
    expect_identical(saved$path, "result.rds")
    expect_identical(saved$parents[[1L]]$path, "input.rds")
  }
  saved <- tryCatch(st_should_save(child$path, x = 1:3, request = child,
    alias = moved$alias), error = identity)
  expect_identical(saved$decision, "skip")
})

test_that("a moved store follows parents saved without requests", {
  store <- portable_store()
  first <- st_save(1L, "first.rds", alias = store$alias, verbose = FALSE)
  st_save(2L, "second.rds", alias = store$alias, verbose = FALSE,
    parents = list(first[c("path", "version_id")]))
  portable_build(portable_request(store, inputs = "second.rds"))
  moved <- portable_move(store)
  expect_portable_plan(portable_request(moved, inputs = "second.rds"),
    "skip", "current")
  expect_portable_plan(portable_request(moved, "new.rds", "second.rds"),
    "run", "missing_output")
})

portable_case_probe <- function(store) {
  file.create(file.path(store$root, "Probe"))
  skip_if_not(file.exists(file.path(store$root, "probe")),
    "The file system distinguishes capital letters")
}

portable_lower <- function(expr) {
  original <- stamp:::.st_normalize_path
  local_audit_binding(".st_normalize_path", function(path) tolower(original(path)))
  force(expr)
}

test_that("both directions of case changes keep two parents in the same order", {
  for (lower_writer in c(TRUE, FALSE)) {
    store <- portable_store()
    portable_case_probe(store)
    inputs <- c("B.rds", "a.rds")
    save_files <- function() {
      for (file in inputs) portable_build(portable_request(store, file))
      portable_build(portable_request(store, "Child.rds", inputs))
    }
    check_files <- function() {
      request <- portable_request(store, "Child.rds", inputs)
      expect_portable_plan(request, "skip", "current")
      saved <- tryCatch(st_should_save(request$path, x = 1:3, request = request,
        alias = store$alias), error = identity)
      expect_identical(saved$decision, "skip")
    }
    if (lower_writer) {
      portable_lower(save_files())
      check_files()
    } else {
      save_files()
      portable_lower(check_files())
    }
  }
})

test_that("request IDs and saved metadata ignore the writer's R version", {
  store <- portable_store()
  request <- portable_request(store)
  as_r451 <- function(fun) {
    place <- new.env(parent = environment(fun))
    place$serialize <- function(object, connection, ...) {
      bytes <- base::serialize(object, connection, ...)
      bytes[7:10] <- as.raw(c(0L, 4L, 5L, 1L))
      bytes
    }
    environment(fun) <- place
    fun
  }
  local({
    audit_local_bindings(
      .st_request_id = as_r451(stamp:::.st_request_id),
      .st_execution_validate_pin = as_r451(stamp:::.st_execution_validate_pin)
    )
    portable_build(request)
  })
  plan <- expect_portable_plan(request, "skip", "current")
  expect_identical(plan$request_id, "fb472ee2a2e16b20")
})

test_that("a move does not count as a change after a deterministic failure", {
  store <- portable_store()
  portable_build(portable_request(store, "p.rds"))
  portable_failure(store, portable_request(store, inputs = "p.rds"))
  moved <- portable_move(store)
  expect_portable_plan(portable_request(moved, inputs = "p.rds"),
    "blocked", "deterministic_failure")
})

portable_copy_records <- function(from, to) {
  fs::dir_create(to)
  fs::dir_copy(file.path(from, "executions"), file.path(to, "executions"))
  fs::file_copy(file.path(from, "current-execution.json"), to)
}

test_that("a failure from another store at the same address is refused", {
  for (with_id in c(FALSE, TRUE)) {
    original <- portable_store()
    portable_failure(original)
    moved <- portable_move(original)
    other <- portable_store(original$root)
    if (with_id) portable_failure(other, portable_request(other, "other.rds"))
    portable_copy_records(portable_dir(moved), portable_dir(other))
    expect_portable_plan(portable_request(other), "blocked", "invalid_state")
  }
})

test_that("a success from another store at the same address is refused", {
  original <- portable_store()
  portable_build(portable_request(original))
  moved <- portable_move(original)
  other <- portable_store(original$root)
  portable_failure(other, portable_request(other, "other.rds"))
  st_save(1:3, "result.rds", alias = other$alias, verbose = FALSE)
  portable_copy_records(portable_dir(moved), portable_dir(other))
  expect_portable_plan(portable_request(other), "blocked", "invalid_state")
})

test_that("a moved record cannot stand in for a different file", {
  store <- portable_store()
  portable_failure(store)
  moved <- portable_move(store)
  portable_copy_records(portable_dir(moved), portable_dir(moved, "other.rds"))
  expect_portable_plan(portable_request(moved, "other.rds"),
    "blocked", "invalid_state")
})

test_that("damage blocks a request at both addresses for the same reason", {
  for (damage in c("receipt", "marker", "bytes", "missing", "sidecar",
                   "current", "parent", "parents")) {
    store <- portable_store()
    input <- portable_build(portable_request(store, "p.rds"))
    request <- portable_request(store, inputs = "p.rds")
    output <- portable_build(request)
    receipt <- portable_receipt(store)
    snapshot <- stamp:::.st_version_dir("result.rds", output$version_id,
      store$alias)
    bytes <- file.path(snapshot, "artifact")
    corrupt <- function(path) {
      data <- readBin(path, "raw", n = file.size(path))
      data[1L] <- !data[1L]
      writeBin(data, path)
    }
    switch(damage,
      receipt = corrupt(receipt),
      marker = fs::file_delete(file.path(dirname(receipt), "COMMITTED")),
      bytes = corrupt(bytes),
      missing = fs::file_delete(bytes),
      sidecar = cat(" ", file = file.path(snapshot, "sidecar.json"),
        append = TRUE),
      current = corrupt(stamp:::.st_execution_path(request$path,
        store$alias)$storage_path),
      parent = fs::dir_delete(stamp:::.st_version_dir("p.rds",
        input$version_id, store$alias)),
      parents = writeLines("[]", file.path(snapshot, "parents.json"))
    )
    home <- expect_portable_plan(request, "blocked", "invalid_state")
    moved <- portable_move(store)
    expect_portable_plan(portable_request(moved, inputs = "p.rds"),
      "blocked", home$reason)
  }
})

test_that("a missing store ID invalidates a portable record", {
  store <- portable_store()
  portable_failure(store)
  catalog <- stamp:::.st_catalog_read(store$alias)
  catalog$store_id <- NULL
  stamp:::.st_catalog_write(catalog, store$alias)
  expect_portable_plan(portable_request(store), "blocked", "invalid_state")
})

test_that("a parent outside the store is refused wherever either store moves", {
  store <- portable_store()
  other <- portable_store()
  st_save(1:3, "p.rds", alias = other$alias, verbose = FALSE)
  check <- function() {
    request <- portable_request(other, inputs = "p.rds")
    request$path <- file.path(store$root, "result.rds")
    error <- tryCatch(portable_plan(request), error = identity)
    expect_identical(c(error$decision, error$reason),
      c("blocked", "invalid_request"))
  }
  check()
  store <- portable_move(store)
  check()
  other <- portable_move(other)
  check()
})

# Recreate the old receipt independently of the current request ID code.
portable_as_old <- function(store, request, version) {
  receipt <- portable_receipt(store)
  wire <- jsonlite::read_json(receipt)
  wire$schema <- 1L
  wire$artifact <- list(root = store$root, path = "result.rds")
  request <- stamp:::.st_request_normalize(request, store$alias)
  paths <- vapply(request$parents, `[[`, "", "path")
  request$parents <- request$parents[order(paths, method = "radix")]
  wire$request <- stamp:::.st_proof_encode(request)
  wire$request_id <- secretbase::siphash13(serialize(request, NULL, version = 2L))
  wire$id <- paste0("0000000001-", wire$request_id)
  snapshot <- stamp:::.st_version_dir("result.rds", version, store$alias)
  hashes <- c(json = stamp:::st_hash_file(file.path(snapshot, "sidecar.json")))
  wire$output$metadata_checksum <- secretbase::siphash13(
    serialize(hashes, NULL, version = 2L))
  jsonlite::write_json(wire, receipt, auto_unbox = TRUE, null = "null")
  writeLines(stamp:::st_hash_file(receipt), file.path(dirname(receipt), "COMMITTED"))
  target <- file.path(portable_dir(store), "executions", wire$id)
  if (basename(dirname(receipt)) != wire$id) fs::file_move(dirname(receipt), target)
  jsonlite::write_json(list(schema = 1L, id = wire$id),
    file.path(portable_dir(store), "current-execution.json"), auto_unbox = TRUE)
  catalog <- stamp:::.st_catalog_read(store$alias)
  catalog$store_id <- NULL
  stamp:::.st_catalog_write(catalog, store$alias)
  wire
}

test_that("old records keep their own IDs and can precede new records", {
  store <- portable_store()
  for (file in c("B.rds", "a.rds")) {
    st_save(1:3, file, alias = store$alias, verbose = FALSE)
  }
  request <- portable_request(store, inputs = c("B.rds", "a.rds"))
  built <- portable_build(request)
  old <- portable_as_old(store, request, built$version_id)
  plan <- expect_portable_plan(request, "skip", "current")
  expect_identical(plan$request_id, old$request_id)
  expect_identical(plan$receipt_id, old$id)
  expect_null(portable_id(store))

  next_record <- portable_failure(store, request)
  expect_identical(next_record$schema, 2L)
  expect_identical(next_record$previous_id, old$id)
  expect_portable_plan(request, "blocked", "deterministic_failure")
  expect_identical(st_execution_info(request$path, old$id, store$alias)$state,
    "success")
  moved <- portable_move(store)
  expect_portable_plan(portable_request(moved, inputs = c("B.rds", "a.rds")),
    "blocked", "invalid_state")
})

test_that("a rebuild reports the request ID of the record it returns", {
  store <- portable_store()
  request <- portable_request(store)
  built <- portable_build(request)
  old <- portable_as_old(store, request, built$version_id)
  output <- file.path(portable_dir(store), "result.rds")
  copy <- withr::local_tempfile()
  fs::file_move(output, copy)
  expect_portable_plan(request, "run", "missing_output")

  # The builder puts the same file back, so its old record is still the proof.
  restore <- function(path, parents) {
    fs::file_copy(copy, output)
    list(x = 1:3, format = "rds")
  }
  again <- st_rebuild(portable_plan(request), rebuild_fun = restore)
  expect_identical(again$receipt_id, old$id)
  expect_identical(again$request_id, old$request_id)

  # A file made again is a new version, with a new record.
  fs::file_delete(output)
  made <- portable_build(request)
  record <- st_execution_info(request$path, made$receipt_id, store$alias)$receipt
  expect_identical(record$schema, 2L)
  expect_identical(made$request_id, record$request_id)
})

test_that("a plan links a child to its parent's recipe in other capitals", {
  store <- portable_store()
  portable_case_probe(store)
  portable_build(portable_request(store, "P.rds"))
  portable_build(portable_request(store, "C.rds", "P.rds"))
  parent <- portable_request(store, "P.rds")
  parent$components$calculation$hash <- "aaaaaaaaaaaaaaaa"
  child <- portable_request(store, "C.rds", "P.rds")
  child$parents[[1L]]$path <- file.path(store$root, "p.rds")
  requests <- list(child, parent)

  # The child must wait for its parent and use the parent's new version.
  plan <- st_plan_rebuild(parent$path, include_targets = TRUE,
    requests = requests)
  expect_identical(basename(plan$path), c("P.rds", "C.rds"))
  built <- st_rebuild(plan, rebuild_fun = function(path, parents) {
    value <- if (length(parents)) st_load(parents[[1L]]$path, verbose = FALSE,
      alias = store$alias) else 4:6
    list(x = value, format = "rds")
  })
  expect_identical(built$status, c("built", "built"), info = built$msg)
  expect_identical(st_load("C.rds", alias = store$alias, verbose = FALSE), 4:6)

  # A blocked parent holds the child back.
  parent$components$calculation$schema <- "v2"
  child$parents[[1L]]$version_id <- st_latest("P.rds", alias = store$alias)
  plan <- st_plan_rebuild(parent$path, include_targets = TRUE,
    requests = list(child, parent))
  expect_identical(plan$reason, c("incomparable_proof", "failed_parent"))

  # A target without a recipe finds its children in any capitals.
  plan <- st_plan_rebuild(file.path(store$root, "P.rds"),
    requests = list(child))
  expect_identical(basename(plan$path), "C.rds")

  # A target finds its own recipe in any capitals.
  plan <- st_plan_rebuild(file.path(store$root, "c.rds"),
    include_targets = TRUE, requests = list(child))
  expect_identical(basename(plan$path), "C.rds")

  # Two recipes for one file are refused.
  twice <- parent
  twice$path <- file.path(store$root, "p.rds")
  expect_error(st_plan_rebuild(parent$path, include_targets = TRUE,
    requests = list(parent, twice)), "Duplicate normalized recipe identity")
})

test_that("one plan cannot reach a store at two addresses", {
  skip_on_os("windows")
  store <- portable_store()
  portable_build(portable_request(store, "P.rds"))
  portable_build(portable_request(store, "C.rds", "P.rds"))
  link <- file.path(dirname(store$root), "z-link")
  file.symlink(store$root, link)
  linked <- portable_store(link)
  parent <- portable_request(linked, "P.rds")
  parent$components$calculation$hash <- "aaaaaaaaaaaaaaaa"
  child <- portable_request(store, "C.rds", "P.rds")
  both <- function() st_plan_rebuild(c(parent$path, child$path),
    include_targets = TRUE, requests = list(parent, child))

  # The child would be skipped as current while its parent is built again.
  expect_error(both(), "same store at two addresses")

  # A damaged catalog still blocks its own files and not the whole plan.
  writeLines("damaged", stamp:::.st_catalog_path(store$alias))
  expect_identical(portable_plan(child)$decision, "blocked")
})

test_that("a check of one file is never used for another file", {
  store <- portable_store()
  # Two files on every disk, although both names have the same lower case.
  dotted <- "\u0130.rds"
  skip_if_not(identical(stamp:::.st_fold_path(dotted), "i.rds"))
  portable_build(portable_request(store, dotted))
  version <- st_latest(dotted, alias = store$alias)
  fs::dir_create(portable_dir(store, "i.rds"))
  fs::file_copy(file.path(portable_dir(store, dotted), dotted),
    file.path(portable_dir(store, "i.rds"), "i.rds"))
  first <- portable_request(store, "first.rds", dotted)
  second <- portable_request(store, "second.rds", dotted)
  portable_build(first)
  portable_build(second)
  second$parents[[1L]] <- list(path = file.path(store$root, "i.rds"),
    version_id = version)

  alone <- portable_plan(second)
  together <- st_plan_rebuild(c(first$path, second$path),
    include_targets = TRUE, requests = list(first, second))
  expect_identical(alone$decision, "blocked")
  expect_identical(together$decision[basename(together$path) == "second.rds"],
    "blocked")
})

test_that("planning writes nothing before the first record or after a move", {
  store <- portable_store()
  inventory <- function(store) {
    files <- list.files(store$root, recursive = TRUE, all.files = TRUE,
      full.names = TRUE)
    tools::md5sum(files)
  }
  expect_null(portable_id(store))
  st_save(1L, "plain.rds", alias = store$alias, verbose = FALSE)
  expect_null(portable_id(store))
  before <- inventory(store)
  expect_portable_plan(portable_request(store), "run", "missing_output")
  expect_identical(inventory(store), before)
  portable_build(portable_request(store))
  moved <- portable_move(store)
  before <- inventory(moved)
  expect_portable_plan(portable_request(moved), "skip", "current")
  expect_identical(inventory(moved), before)
})

test_that("the first record gives each store one lasting ID", {
  store <- portable_store()
  withr::local_seed(42L)
  seed <- .Random.seed
  portable_failure(store)
  expect_identical(.Random.seed, seed)
  id <- portable_id(store)
  expect_true(stamp:::.st_proof_string(id))
  portable_failure(store, portable_request(store, "other.rds"))
  expect_identical(portable_id(store), id)
  st_save(1L, "plain.rds", alias = store$alias, verbose = FALSE)
  st_save(2L, "plain.rds", alias = store$alias, verbose = FALSE)
  expect_identical(portable_id(store), id)
  suppressMessages(st_prune_versions(policy = 1L, dry_run = FALSE,
    alias = store$alias))
  expect_equal(nrow(st_versions("plain.rds", store$alias)), 1L)
  expect_identical(portable_id(store), id)
  other <- portable_store()
  portable_failure(other)
  expect_false(identical(portable_id(other), id))
})

test_that("a lower-case record protects its input after a move", {
  store <- portable_store()
  portable_case_probe(store)
  parent <- st_save(1L, "Parent.rds", alias = store$alias, verbose = FALSE)
  portable_lower(portable_build(portable_request(store, inputs = "Parent.rds")))
  st_save(2L, "Parent.rds", alias = store$alias, verbose = FALSE)
  moved <- portable_move(store)
  preview <- tryCatch(suppressMessages(st_prune_versions(policy = 1L,
    alias = moved$alias)), error = identity)
  expect_identical(preview$reason[preview$version_id == parent$version_id],
    "execution_reference")
  refused <- tryCatch(st_prune_versions(policy = 1L, dry_run = FALSE,
    alias = moved$alias), error = identity)
  expect_match(refused$message, "protected execution reference")
  expect_equal(nrow(st_versions("Parent.rds", moved$alias)), 2L)
})

test_that("a new checksum cannot make a noncanonical receipt valid", {
  store <- portable_store()
  portable_failure(store)
  receipt <- portable_receipt(store)
  original <- jsonlite::read_json(receipt)
  for (change in c("schema", "absolute", "dot", "review")) {
    wire <- original
    request <- stamp:::.st_proof_decode(wire$request)
    switch(change,
      schema = wire$schema <- 3L,
      absolute = request$path <- file.path(store$root, "result.rds"),
      dot = request$path <- "./result.rds",
      review = request$review <- list(outcome_id = 1L)
    )
    wire$request <- stamp:::.st_proof_encode(request)
    jsonlite::write_json(wire, receipt, auto_unbox = TRUE, null = "null")
    writeLines(stamp:::st_hash_file(receipt),
      file.path(dirname(receipt), "COMMITTED"))
    expect_identical(st_execution_info("result.rds", alias = store$alias)$state,
      "invalid")
  }
})

test_that("a batch record writes only the ID and keeps the random seed", {
  store <- portable_store()
  local_stamp_state()
  st_batch_start(store$alias)
  saved <- st_save(1, "plain.rds", alias = store$alias, verbose = FALSE)
  catalog <- .st_catalog_path(store$alias)
  expect_false(file.exists(catalog))
  expect_null(portable_id(store))
  withr::local_seed(42L)
  seed <- .Random.seed
  portable_failure(store)
  expect_identical(.Random.seed, seed)
  disk <- .st_read_qs2(catalog)
  expect_equal(nrow(disk$versions), 0L)
  expect_true(.st_proof_string(disk$store_id))
  expect_identical(portable_id(store), disk$store_id)
  expect_identical(st_batch_finish(), 1L)
  expect_identical(portable_id(store), disk$store_id)
  expect_identical(st_latest("plain.rds", alias = store$alias), saved$version_id)
})

test_that("an ID recorded during the batch survives a missed catalog", {
  store <- portable_store()
  st_batch_start(store$alias)
  portable_failure(store)
  id <- portable_id(store)
  st_save(1, "plain.rds", alias = store$alias, verbose = FALSE)
  catalog <- as.character(.st_catalog_path(store$alias))
  exists <- fs::file_exists
  hidden <- FALSE
  local_mocked_bindings(file_exists = function(path, ...) {
    if (!hidden && identical(as.character(path), catalog)) {
      hidden <<- TRUE
      return(FALSE)
    }
    exists(path, ...)
  }, .package = "fs")
  expect_error(st_batch_finish(), "kept")
  expect_true(hidden)
  expect_identical(st_batch_finish(), 1L)
  expect_identical(.st_read_qs2(catalog)$store_id, id)
  expect_identical(st_execution_info("result.rds", alias = store$alias)$state,
    "recorded")
})

test_that("a batch record refuses a catalog missing an earlier version", {
  store <- portable_store()
  st_save(1, "plain.rds", alias = store$alias, verbose = FALSE)
  st_batch_start(store$alias)
  catalog <- .st_catalog_path(store$alias)
  unlink(catalog)
  expect_error(portable_failure(store), "kept")
  expect_false(file.exists(catalog))
  expect_identical(st_batch_finish(), 0L)
})

test_that("workers seeing an empty store agree on its ID without locks", {
  skip_on_os("windows")
  store <- portable_store()
  catalog <- .st_catalog_path(store$alias)
  disk <- as.character(fs::file_info(dirname(catalog))$device_id)
  st_state_set(disks_without_lock = disk)
  st_batch_start(store$alias)
  paths <- c("one.rds", "two.rds")
  ids <- parallel::mclapply(paths, function(path) {
    # Both readers see the same empty catalog even if one finishes first.
    exists <- fs::file_exists
    local_mocked_bindings(file_exists = function(path, ...) {
      if (identical(path, catalog)) return(FALSE)
      exists(path, ...)
    }, .package = "fs")
    portable_failure(store, portable_request(store, path))
    receipt <- list.files(portable_dir(store, path), "^receipt[.]json$",
      recursive = TRUE, full.names = TRUE)
    jsonlite::read_json(receipt)$artifact$store
  }, mc.cores = 2L)
  expect_identical(ids[[1L]], ids[[2L]])
  expect_identical(ids[[1L]], .st_read_qs2(catalog)$store_id)
  states <- function() {
    vapply(paths, function(path) {
      st_execution_info(path, alias = store$alias)$state
    }, character(1), USE.NAMES = FALSE)
  }
  expect_identical(states(), rep("recorded", 2L))
  expect_identical(st_batch_finish(), 0L)
  expect_identical(states(), rep("recorded", 2L))
})

test_that("a batch uses an ID already written to disk by another process", {
  store <- portable_store()
  st_batch_start(store$alias)
  disk <- .st_catalog_empty()
  disk$store_id <- "existing"
  .st_catalog_write(disk, store$alias)
  portable_failure(store)
  expect_identical(portable_id(store), "existing")
  expect_identical(st_batch_finish(), 0L)
  expect_identical(portable_id(store), "existing")
  expect_identical(st_execution_info("result.rds", alias = store$alias)$state,
    "recorded")
})
