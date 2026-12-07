test_that("a save runs unlocked when the file system cannot lock files", {
  skip_if_not_installed("filelock")
  rlang::reset_warning_verbosity("stamp_lock_unsupported")

  # What filelock reports on a network share mounted on macOS.
  local_mocked_bindings(
    lock = function(path, ...) {
      stop("Cannot lock file: '", path, "': Operation not supported")
    },
    .package = "filelock"
  )
  target <- withr::local_tempfile(fileext = ".qs2")
  result <- NULL

  expect_warning(
    .st_with_lock(target, {
      result <- "saved"
    }),
    "File locking is not supported"
  )
  expect_identical(result, "saved")
})

test_that("any other lock failure still stops the save", {
  skip_if_not_installed("filelock")

  local_mocked_bindings(
    lock = function(path, ...) {
      stop("Cannot lock file: '", path, "': Permission denied")
    },
    .package = "filelock"
  )
  target <- withr::local_tempfile(fileext = ".qs2")
  result <- NULL

  expect_error(
    .st_with_lock(target, {
      result <- "saved"
    }),
    "Permission denied"
  )
  expect_null(result)
})

test_that("a lock held by another process still times out", {
  skip_if_not_installed("filelock")

  local_mocked_bindings(
    lock = function(path, ...) NULL,
    .package = "filelock"
  )
  target <- withr::local_tempfile(fileext = ".qs2")

  expect_error(
    .st_with_lock(target, "saved"),
    "Could not acquire lock"
  )
})
