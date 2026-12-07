test_that("a scoped physical copy opens only the requested checked snapshot", {
  local_stamp_state()
  local_st_opts(
    default_format = "rds", meta_format = "both", versioning = "content",
    retain_versions = Inf, store_file_hash = TRUE, verify_on_load = FALSE
  )
  scratch <- withr::local_tempdir()
  source <- fs::path(scratch, "source")
  copy <- fs::path(scratch, "copy")
  st_init(source, alias = "snapshot-source", verbose = FALSE)

  old <- data.table::data.table(id = c(2L, 1L), value = c(4L, 2L))
  data.table::setkey(old, id)
  newer <- data.table::copy(old)
  data.table::set(newer, j = "value", value = c(8L, 9L))
  schema <- list(label = list(type = "character", shape = "scalar",
    required = TRUE, nullable = FALSE, allow_na = FALSE))
  pins <- lapply(c("rds", "qs2"), function(format) {
    if (format == "qs2") local_st_opts(meta_format = "qs2")
    path <- paste0("item-", format)
    first <- st_save(old, path, format = format, alias = "snapshot-source",
      semantic_schema = schema, metadata = list(label = "first"),
      verbose = FALSE)
    checksum <- st_read_sidecar(path, alias = "snapshot-source",
      version_id = first$version_id)$file_hash
    second <- st_save(newer, path, format = format, alias = "snapshot-source",
      semantic_schema = schema, metadata = list(label = "second"),
      verbose = FALSE)
    list(path = path, first = first$version_id, second = second$version_id,
      checksum = checksum)
  })
  legacy <- st_save(42L, "legacy.rds", alias = "snapshot-source",
    verbose = FALSE)
  unsupported <- st_save(list(value = 3L), "item.json", format = "json",
    alias = "snapshot-source", verbose = FALSE)
  unsupported_hash <- st_read_sidecar("item.json", alias = "snapshot-source",
    version_id = unsupported$version_id)$file_hash
  fs::dir_copy(source, copy)
  st_init(copy, alias = "snapshot-copy", verbose = FALSE)
  withr::local_options(list(stamp.execution_input_root = copy))

  read_pin <- function(pin, version_id = pin$first, checksum = pin$checksum) {
    st_load_version(pin$path, version_id, alias = "snapshot-copy",
      verbose = FALSE, snapshot_file_hash = checksum)
  }
  tree <- function() {
    files <- fs::dir_ls(copy, recurse = TRUE, all = TRUE, type = "file")
    list(files = files, hash = vapply(files, st_hash_file, character(1L)),
      modified = file.info(files)$mtime)
  }
  before <- tree()
  for (pin in pins) {
    expect_error(read_pin(pin, checksum = "0000000000000000"), "hash mismatch")
    expect_error(read_pin(pin, pin$second), "hash mismatch")
    expect_identical(read_pin(pin), old)
    expect_identical(data.table::key(read_pin(pin)), "id")
    expect_error(st_load_version(pin$path, pin$first, alias = "snapshot-copy",
      verbose = FALSE), "Unknown exact version")
    expect_error(st_read_sidecar(pin$path, version_id = pin$first,
      alias = "snapshot-copy"), "Unknown exact version")
    expect_error(withr::with_options(list(stamp.execution_input_root = NULL),
      read_pin(pin)), "execution input root")
    expect_error(st_load_version(pin$path, pin$first, alias = "snapshot-source",
      verbose = FALSE, snapshot_file_hash = pin$checksum), "physical root")
  }
  expect_identical(st_load_version("legacy.rds", legacy$version_id,
    alias = "snapshot-copy", verbose = FALSE), 42L)
  expect_error(st_load_version("item.json", unsupported$version_id,
    alias = "snapshot-copy", verbose = FALSE,
    snapshot_file_hash = unsupported_hash), "requires saved format")
  expect_identical(tree(), before)

  pin <- pins[[1L]]
  fs::file_delete(.st_catalog_path(alias = "snapshot-copy"))
  expect_identical(read_pin(pin), old)

  directory <- .st_version_dir(pin$path, pin$first, alias = "snapshot-copy")
  sidecar <- fs::path(directory, "sidecar.json")
  if (.Platform$OS.type != "windows") {
    nearby <- fs::path(scratch, "sidecar.json")
    fs::file_move(sidecar, nearby)
    fs::link_create(nearby, sidecar)
    expect_error(read_pin(pin), "physical alias root")
    fs::link_delete(sidecar)
    fs::file_move(nearby, sidecar)
  }
  writeLines("not JSON", sidecar)
  expect_error(read_pin(pin, checksum = "0000000000000000"), "hash mismatch")
  fs::file_delete(fs::path(directory, "artifact"))
  expect_error(read_pin(pin), "not found")
  expect_identical(withr::with_options(list(stamp.execution_input_root = NULL),
    st_load_version(pin$path, pin$first, alias = "snapshot-source",
      verbose = FALSE)), old)
})
