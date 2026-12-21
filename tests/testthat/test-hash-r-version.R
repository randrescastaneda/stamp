test_that("compact and ordinary columns have equal obj-v2 hashes", {
  compact <- data.frame(a = 1:5)
  ordinary <- data.frame(a = c(1L, 2L, 3L, 4L, 5L))

  expect_identical(st_hash_obj(compact), st_hash_obj(ordinary))
  expect_identical(
    st_hash_obj(data.table::as.data.table(compact)),
    st_hash_obj(data.table::as.data.table(ordinary))
  )
})

test_that("obj-v1 preserves the original full serialized bytes", {
  x <- data.frame(a = c(1L, 4L), b = c("north", "south"))
  normalized <- stamp:::st_normalize_attrs(stamp:::st_sanitize_for_hash(x))
  bytes <- serialize(normalized, connection = NULL, version = 3)

  expect_identical(st_hash_obj(x, "obj-v1"), secretbase::siphash13(bytes))
  # The original hash encodes the writer version and native encoding.
  if (getRversion() == "4.6.2" && l10n_info()[["UTF-8"]]) {
    expect_identical(st_hash_obj(x, "obj-v1"), "6a82073294e0cecf")
  }
})

test_that("obj-v2 agrees with tables hashed by R 4.5.3", {
  source(test_path("fixtures", "make-hash-v2-r453.R"), local = TRUE)
  fixture <- readRDS(test_path("fixtures", "hash-v2-r453.rds"))
  fresh <- hash_fixture_tables()

  expect_identical(fixture$r_version, "4.5.3")
  expect_identical(
    vapply(fixture$tables, st_hash_obj, character(1)),
    fixture$obj_v2
  )
  expect_identical(vapply(fresh, st_hash_obj, character(1)), fixture$obj_v2)
  if (getRversion() != "4.5.3") {
    current <- vapply(fresh, st_hash_obj, character(1), method = "obj-v1")
    expect_true(all(current != fixture$obj_v1))
  }
})

test_that("character values and metadata hash the same across encodings", {
  text <- "caf\u00e9"
  latin1 <- iconv(text, from = "UTF-8", to = "latin1")
  make_table <- function(label) {
    x <- data.frame(a = factor(label), b = I(list(label)))
    names(x)[1L] <- label
    attr(x, "label") <- label
    x
  }

  expect_identical(st_hash_obj(make_table(text)), st_hash_obj(make_table(latin1)))
})

test_that("older hashes still support unchanged saves, loads, and receipts", {
  root <- local_alias("legacy-hash")
  local_st_opts(
    meta_format = "json",
    versioning = "content",
    retain_versions = Inf,
    verify_on_load = TRUE,
    warn_missing_pk_on_load = FALSE
  )
  alias <- "legacy-hash"
  file <- "values.rds"
  path <- as.character(fs::path(root, file))
  x <- list(value = 1L)
  request <- list(
    schema = 1L,
    path = path,
    root = TRUE,
    parents = list(),
    required_components = "calculation",
    components = list(
      calculation = list(
        hash = "0123456789abcdef",
        algorithm = "siphash13",
        schema = "v1"
      )
    ),
    semantic_schema = NULL,
    semantic = list(),
    format = "rds"
  )
  saved <- st_save(x, path, request = request, alias = alias, verbose = FALSE)

  # Recreate the old metadata in both the current and retained sidecars.
  legacy_hash <- st_hash_obj(x, method = "obj-v1")
  current <- stamp:::.st_sidecar_path(file, ext = "json", alias = alias)
  retained <- fs::path(
    stamp:::.st_version_dir(file, saved$version_id, alias = alias),
    "sidecar.json"
  )
  for (sidecar in c(current, retained)) {
    metadata <- jsonlite::read_json(sidecar)
    metadata$content_hash <- legacy_hash
    metadata$hash_method <- NULL
    jsonlite::write_json(metadata, sidecar, auto_unbox = TRUE, digits = NA)
  }
  catalog <- stamp:::.st_catalog_read(alias = alias)
  catalog$versions$content_hash <- legacy_hash
  catalog$versions$hash_method <- NULL
  stamp:::.st_catalog_write(catalog, alias = alias)

  before <- st_versions(path, alias = alias)
  again <- st_save(x, path, alias = alias, verbose = FALSE)
  expect_true(again$skipped)
  expect_identical(again$version_id, saved$version_id)
  expect_equal(nrow(st_versions(path, alias = alias)), nrow(before))
  expect_null(st_read_sidecar(path, alias = alias)$hash_method)
  changed <- st_changed(path, x = x, mode = "content", alias = alias)
  expect_false(changed$changed)
  expect_false(changed$details$content_changed)

  loaded <- expect_no_warning(suppressMessages(st_load(path, alias = alias)))
  expect_identical(loaded, x)
  historical <- expect_no_warning(suppressMessages(
    st_load_version(path, saved$version_id, alias = alias)
  ))
  expect_identical(historical, x)

  receipt <- stamp:::.st_execution_success(path, request, again, alias = alias)
  expect_identical(receipt$output$hash_method, "obj-v1")
  expect_identical(receipt$output$content_hash, legacy_hash)
  recorded <- st_execution_info(path, receipt_id = receipt$id, alias = alias)
  expect_identical(recorded$receipt$output$hash_method, "obj-v1")
})

test_that("new hashes skip identical saves and record changed objects", {
  local_alias("current-hash")
  local_st_opts(
    meta_format = "json",
    versioning = "content",
    retain_versions = Inf
  )
  alias <- "current-hash"
  path <- "values.rds"
  x <- list(value = 1L)

  first <- st_save(x, path, alias = alias, verbose = FALSE)
  again <- st_save(x, path, alias = alias, verbose = FALSE)
  expect_true(again$skipped)
  expect_identical(again$version_id, first$version_id)
  expect_identical(st_versions(path, alias = alias)$hash_method, "obj-v2")
  expect_identical(st_read_sidecar(path, alias = alias)$hash_method, "obj-v2")

  changed <- st_save(list(value = 2L), path, alias = alias, verbose = FALSE)
  expect_type(changed$version_id, "character")
  expect_false(identical(changed$version_id, first$version_id))
  versions <- st_versions(path, alias = alias)
  expect_setequal(versions$version_id, c(first$version_id, changed$version_id))
  expect_identical(versions$hash_method, rep("obj-v2", 2L))
})

test_that("hash matching without a method checks both supported methods", {
  x <- list(value = 1L)
  other <- list(value = 2L)

  for (method in c("obj-v1", "obj-v2")) {
    expect_true(st_hash_matches(x, st_hash_obj(x, method)))
    expect_false(st_hash_matches(x, st_hash_obj(other, method)))
  }
})
