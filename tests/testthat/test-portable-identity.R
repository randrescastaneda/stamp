# An artifact is identified by its location inside the alias root, so a store
# on a shared drive is the same store from every machine and mount name.

# Save two versions of one artifact in a new store under `parent`.
make_store_with_two_versions <- function(parent, file = "Values.rds") {
  root <- fs::path(parent, "mount-a")
  fs::dir_create(root)
  st_init(root, alias = "first_address", verbose = FALSE)

  st_save(data.frame(x = 1), file, alias = "first_address", verbose = FALSE)
  st_save(data.frame(x = 2), file, alias = "first_address", verbose = FALSE)

  root
}

# Reach the same store through another address, as with another mount name.
reach_through_another_address <- function(root) {
  moved <- fs::path(fs::path_dir(root), "mount-b")
  fs::file_move(root, moved)
  st_init(moved, alias = "second_address", verbose = FALSE)

  moved
}

# Rewrite the catalog the way an earlier stamp wrote it: identifiers derived
# from the absolute path as recorded by the machine that saved.
as_saved_by_earlier_stamp <- function(alias, recorded_root, lower = TRUE) {
  catalog <- stamp:::.st_catalog_read(alias = alias)
  root <- stamp:::.st_normalize_path(stamp:::.st_root_dir(alias = alias))

  for (i in seq_len(nrow(catalog$artifacts))) {
    rel_path <- fs::path_rel(catalog$artifacts$path[[i]], start = root)
    recorded <- paste0(recorded_root, "/", rel_path)
    if (lower) {
      recorded <- tolower(recorded)
    }
    old_id <- catalog$artifacts$artifact_id[[i]]
    new_id <- secretbase::siphash13(recorded)

    data.table::set(catalog$artifacts, i, "path", recorded)
    data.table::set(catalog$artifacts, i, "artifact_id", new_id)
    catalog$versions[artifact_id == old_id, artifact_id := new_id]
  }

  stamp:::.st_catalog_write(catalog, alias = alias)
  invisible(catalog)
}

test_that("versions follow the store to another address", {
  local_stamp_state()
  parent <- withr::local_tempdir()
  root <- make_store_with_two_versions(parent)

  reach_through_another_address(root)

  expect_equal(nrow(st_versions("Values.rds", alias = "second_address")), 2L)
  expect_equal(
    st_load("Values.rds", alias = "second_address", verbose = FALSE)$x,
    2
  )

  st_save(
    data.frame(x = 3),
    "Values.rds",
    alias = "second_address",
    verbose = FALSE
  )
  catalog <- stamp:::.st_catalog_read(alias = "second_address")

  expect_equal(nrow(catalog$artifacts), 1L)
  expect_equal(catalog$artifacts$n_versions, 3L)
  expect_equal(nrow(st_versions("Values.rds", alias = "second_address")), 3L)
})

test_that("an artifact saved by an earlier stamp elsewhere is found", {
  local_stamp_state()
  parent <- withr::local_tempdir()
  root <- make_store_with_two_versions(parent)
  earlier <- as_saved_by_earlier_stamp(
    "first_address",
    recorded_root = "\\\\server/share/Store"
  )

  reach_through_another_address(root)

  versions <- st_versions("Values.rds", alias = "second_address")
  expect_equal(nrow(versions), 2L)
  expect_identical(unique(versions$artifact_id), earlier$artifacts$artifact_id)
  expect_equal(
    st_load("Values.rds", alias = "second_address", verbose = FALSE)$x,
    2
  )

  # A new version joins the existing record; nothing recorded is rewritten.
  st_save(
    data.frame(x = 3),
    "Values.rds",
    alias = "second_address",
    verbose = FALSE
  )
  catalog <- stamp:::.st_catalog_read(alias = "second_address")

  expect_equal(nrow(catalog$artifacts), 1L)
  expect_identical(catalog$artifacts$artifact_id, earlier$artifacts$artifact_id)
  expect_identical(catalog$artifacts$path, earlier$artifacts$path)
  expect_equal(catalog$artifacts$n_versions, 3L)
  expect_equal(nrow(st_versions("Values.rds", alias = "second_address")), 3L)
})

test_that("an artifact saved by an earlier stamp at this address is found", {
  local_stamp_state()
  parent <- withr::local_tempdir()
  root <- make_store_with_two_versions(parent)
  earlier <- as_saved_by_earlier_stamp(
    "first_address",
    recorded_root = stamp:::.st_normalize_path(root),
    lower = FALSE
  )

  expect_equal(nrow(st_versions("Values.rds", alias = "first_address")), 2L)

  st_save(
    data.frame(x = 3),
    "Values.rds",
    alias = "first_address",
    verbose = FALSE
  )
  catalog <- stamp:::.st_catalog_read(alias = "first_address")

  expect_equal(nrow(catalog$artifacts), 1L)
  expect_identical(catalog$artifacts$artifact_id, earlier$artifacts$artifact_id)
  expect_equal(catalog$artifacts$n_versions, 3L)
})

test_that("a recorded path that only ends alike is another artifact", {
  local_stamp_state()
  parent <- withr::local_tempdir()
  root <- make_store_with_two_versions(parent, file = "sub/Values.rds")
  as_saved_by_earlier_stamp(
    "first_address",
    recorded_root = "\\\\server/share/Store"
  )

  reach_through_another_address(root)

  expect_equal(nrow(st_versions("Values.rds", alias = "second_address")), 0L)
  expect_equal(
    nrow(st_versions("sub/Values.rds", alias = "second_address")),
    2L
  )
})

test_that("a pinned version saved elsewhere passes validation", {
  local_stamp_state()
  parent <- withr::local_tempdir()
  root <- make_store_with_two_versions(parent)
  as_saved_by_earlier_stamp(
    "first_address",
    recorded_root = "\\\\server/share/Store"
  )

  reach_through_another_address(root)
  latest <- st_latest("Values.rds", alias = "second_address")

  expect_no_error(stamp:::.st_execution_validate_pin(
    "Values.rds",
    latest,
    alias = "second_address"
  ))
})
