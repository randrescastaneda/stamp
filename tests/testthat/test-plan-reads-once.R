# Use real saved outputs so the counts include checks of the execution records.
plan_store <- function(alias = "plan-one", env = parent.frame()) {
  root <- local_alias(alias, env)
  local_st_opts(default_format = "rds", meta_format = "json",
    versioning = "content", retain_versions = Inf, .local_envir = env)
  list(root = root, alias = alias)
}

plan_request <- function(store, file, parents = list()) {
  calculation <- list(hash = "0123456789abcdef",
    algorithm = "siphash13", schema = "v1")
  list(schema = 1L, path = as.character(fs::path(store$root, file)),
    root = !length(parents), parents = parents,
    required_components = "calculation",
    components = list(calculation = calculation),
    semantic_schema = NULL, semantic = list(), format = "rds")
}

plan_all <- function(requests) {
  requests <- unname(requests)
  targets <- vapply(requests, `[[`, character(1L), "path")
  st_plan_rebuild(targets, include_targets = TRUE, requests = requests)
}

plan_builder <- function(path, parents) {
  list(x = 1L)
}

plan_seed <- function(requests) {
  built <- st_rebuild(plan_all(requests), plan_builder)
  expect_identical(built$status, rep("built", length(requests)))
  invisible(built)
}

plan_files <- function(request) {
  norm <- stamp:::.st_normalize_user_path(request$path)
  version <- st_latest(request$path, norm$alias)
  directory <- stamp:::.st_version_dir(norm$rel_path, version, norm$alias)
  list(current = norm$storage_path, snapshot = fs::path(directory, "artifact"),
    sidecar = stamp:::.st_sidecar_path(norm$rel_path, "json", norm$alias),
    saved_sidecar = fs::path(directory, "sidecar.json"))
}

# Keep the file length unchanged so only checking the bytes catches the edit.
plan_damage <- function(path) {
  bytes <- readBin(path, "raw", n = file.size(path))
  bytes[1L] <- !bytes[1L]
  writeBin(bytes, path)
}

expect_plan_reads_once <- function(requests, aliases) {
  files <- lapply(requests, plan_files)
  catalogs <- character()
  hashed <- character()
  read_catalog <- stamp:::.st_catalog_read
  hash_file <- stamp:::st_hash_file
  audit_local_bindings(
    .st_catalog_read = function(alias = NULL) {
      catalogs <<- c(catalogs, alias)
      read_catalog(alias)
    },
    st_hash_file = function(path) {
      hashed <<- c(hashed, as.character(path))
      hash_file(path)
    }
  )
  plan <- plan_all(requests)
  expect_identical(plan$decision, rep("skip", length(requests)))
  expect_identical(sort(catalogs), sort(aliases))
  expect_identical(length(hashed), length(unique(hashed)))
  for (file in files) {
    expect_identical(sum(hashed == file$current), 1L)
    expect_identical(sum(hashed == file$snapshot), 1L)
    expect_identical(sum(hashed == file$sidecar), 1L)
    expect_identical(sum(hashed == file$saved_sidecar), 1L)
  }
  expect_identical(sum(basename(hashed) == "receipt.json"), length(requests))
}

test_that("one plan reads a single catalog and checks each root once", {
  store <- plan_store()
  requests <- lapply(c("a.rds", "b.rds", "c.rds"), plan_request, store = store)
  plan_seed(requests)
  expect_plan_reads_once(requests, store$alias)
})

test_that("children reuse a selected parent's checks and preview version", {
  store <- plan_store()
  parent <- plan_request(store, "parent.rds")
  pin <- list(path = parent$path, version_id = NULL)
  children <- lapply(c("a.rds", "b.rds", "c.rds"), plan_request,
    store = store, parents = list(pin))
  requests <- c(list(parent), children)
  built <- plan_seed(requests)
  expect_plan_reads_once(requests, store$alias)
  expect_identical(attr(plan_all(requests), "stamp_parent_versions"),
    setNames(list(built$version_id[[1L]]), built$path[[1L]]))
})

test_that("one plan reads each alias's own catalog once", {
  first <- plan_store()
  second <- plan_store("plan-two")
  requests <- list(plan_request(first, "a.rds"), plan_request(second, "a.rds"),
    plan_request(first, "b.rds"), plan_request(second, "b.rds"))
  plan_seed(requests)
  expect_plan_reads_once(requests, c(first$alias, second$alias))
})

test_that("a mixed plan matches every column of separate decisions", {
  store <- plan_store()
  expected <- data.frame(
    file = c("current", "changed", "missing", "edited", "snapshot",
      "deleted", "sidecar", "failed", "new", "child"),
    decision = c("skip", "run", "run", "blocked", "blocked",
      "blocked", "blocked", "blocked", "run", "blocked"),
    reason = c("current", "request_changed", "missing_output", "invalid_state",
      "invalid_state", "invalid_state", "invalid_state", "deterministic_failure",
      "missing_output", "invalid_state")
  )
  requests <- lapply(paste0(expected$file, ".rds"), plan_request, store = store)
  names(requests) <- expected$file
  plan_seed(requests[1:7])
  parent <- requests$edited
  pin <- list(path = parent$path, version_id = st_latest(parent$path, store$alias))
  requests$child <- plan_request(store, "child.rds", list(pin))
  plan_seed(list(requests$child))
  requests$changed$components$calculation$hash <- "fedcba9876543210"
  fs::file_delete(plan_files(requests$missing)$current)
  plan_damage(plan_files(parent)$current)
  plan_damage(plan_files(requests$snapshot)$snapshot)
  fs::file_delete(plan_files(requests$deleted)$snapshot)
  plan_damage(plan_files(requests$sidecar)$sidecar)
  st_record_outcome(requests$failed$path, "failed", requests$failed,
    list(class = "deterministic", message = "Bad input"), store$alias)

  joint <- plan_all(requests)
  for (i in seq_along(requests)) {
    file <- expected$file[[i]]
    single <- plan_all(requests[i])
    expect_identical(single$decision, expected$decision[[i]], info = file)
    expect_identical(single$reason, expected$reason[[i]], info = file)
    index <- match(single$path, joint$path)
    for (column in names(single)) {
      expect_identical(joint[[column]][[index]], single[[column]][[1L]],
        info = paste(file, column))
    }
  }
})

test_that("fresh plans and execution of an old plan detect later changes", {
  store <- plan_store()
  for (change in c("current", "snapshot", "missing")) {
    request <- plan_request(store, paste0(change, ".rds"))
    plan_seed(list(request))
    first <- plan_all(list(request))
    expect_identical(first$decision, "skip")
    files <- plan_files(request)
    if (change == "missing") {
      fs::file_delete(files$current)
    } else {
      plan_damage(files[[change]])
    }
    second <- plan_all(list(request))
    result <- st_rebuild(first, plan_builder)
    if (change == "missing") {
      expect_identical(second$decision, "run")
      expect_identical(second$reason, "missing_output")
      expect_identical(result$status, "built")
      expect_true(fs::file_exists(files$current))
    } else {
      expect_identical(second$decision, "blocked")
      expect_identical(second$reason, "invalid_state")
      expect_identical(result$status, "blocked")
      expect_identical(result$reason, "invalid_state")
    }
  }
})

test_that("each rebuild decision sees changes made by earlier builders", {
  store <- plan_store()
  earlier <- plan_request(store, "a.rds")
  later <- plan_request(store, "b.rds")
  plan_seed(list(later))
  current <- plan_files(later)$current
  plan <- plan_all(list(earlier, later))
  expect_identical(plan$decision, c("run", "skip"))
  result <- st_rebuild(plan, function(path, parents) {
    plan_damage(current)
    list(x = 2L)
  })
  expect_identical(result$status, c("built", "blocked"))
  expect_identical(result$reason[[2L]], "invalid_state")
})

test_that("catalog reuse preserves the public arguments and catalog contents", {
  arguments <- as.pairlist(alist(path = , alias = NULL))
  expect_identical(formals(st_versions), arguments)
  expect_identical(formals(st_latest), arguments)
  expect_identical(formals(st_read_sidecar),
    as.pairlist(alist(rel_path = , alias = NULL, version_id = NULL)))
  store <- plan_store()
  requests <- list(plan_request(store, "b.rds"), plan_request(store, "a.rds"))
  plan_seed(requests)
  catalog <- stamp:::.st_catalog_read(store$alias)
  catalog$versions$created_at <- as.list(catalog$versions$created_at)
  before <- data.table::copy(catalog)
  audit_local_bindings(.st_catalog_read = function(alias = NULL) catalog)
  expect_identical(plan_all(requests)$decision, c("skip", "skip"))
  expect_identical(catalog, before)
})

test_that("an invalid creation time still disqualifies an exact version", {
  store <- plan_store()
  request <- plan_request(store, "a.rds")
  built <- plan_seed(list(request))
  catalog <- stamp:::.st_catalog_read(store$alias)
  catalog$versions$created_at <- NA_character_
  audit_local_bindings(.st_catalog_read = function(alias = NULL) catalog)
  expect_warning(versions <- st_versions(request$path, store$alias),
    "invalid created_at")
  expect_equal(nrow(versions), 0L)
  expect_error(suppressWarnings(st_read_sidecar(request$path, store$alias,
    built$version_id)), "Unknown exact version")
  plan <- suppressWarnings(plan_all(list(request)))
  expect_identical(plan$decision, "blocked")
  expect_identical(plan$reason, "invalid_state")
})

test_that("a check without a saved checksum cannot certify a parent", {
  store <- plan_store()
  local_st_opts(store_file_hash = FALSE)
  parent <- plan_request(store, "parent.rds")
  saved <- st_save(1L, parent$path, alias = store$alias, verbose = FALSE)
  pin <- list(path = parent$path, version_id = saved$version_id)
  child <- plan_request(store, "child.rds", list(pin))
  plan <- plan_all(list(parent, child))
  expect_identical(plan$decision, c("run", "blocked"))
  expect_identical(plan$reason, c("missing_saved_proof", "invalid_state"))
})

test_that("a child is refused when its parent's current files are unproven", {
  store <- plan_store()
  unproven <- plan_request(store, "unproven.rds")
  edited <- plan_request(store, "edited.rds")
  plan_seed(list(unproven, edited))
  child <- function(file, parent) {
    pin <- list(path = parent$path,
      version_id = st_latest(parent$path, store$alias))
    plan_request(store, file, list(pin))
  }
  # Both children keep a proven version, so only the parent's latest is wrong.
  children <- list(child("child-unproven.rds", unproven),
    child("child-edited.rds", edited))
  plan_seed(children)
  local_st_opts(store_file_hash = FALSE)
  st_save(2L, unproven$path, alias = store$alias, verbose = FALSE)
  plan_damage(plan_files(edited)$sidecar)

  # The parents are planned first and share their checks with the children.
  plan <- plan_all(c(list(unproven, edited), children))
  refused <- plan[grepl("child-", plan$path), ]
  expect_identical(refused$decision, c("blocked", "blocked"))
  expect_identical(refused$reason, c("invalid_state", "invalid_state"))
})
