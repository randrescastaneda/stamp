test_that("a folder move that fails at first is tried again", {
  source_dir <- withr::local_tempdir()
  target_dir <- paste0(source_dir, "-moved")
  withr::defer(unlink(target_dir, recursive = TRUE))
  writeLines("x", file.path(source_dir, "artifact"))

  calls <- 0L
  real_move <- fs::file_move
  local_mocked_bindings(
    file_move = function(path, new_path) {
      calls <<- calls + 1L
      if (calls < 3L) {
        stop("[EACCES] Failed to move: permission denied")
      }
      real_move(path, new_path)
    },
    .package = "fs"
  )

  .st_move_with_retry(source_dir, target_dir, wait_seconds = 0)

  expect_identical(calls, 3L)
  expect_true(file.exists(file.path(target_dir, "artifact")))
  expect_false(dir.exists(source_dir))
})

test_that("a folder move that keeps failing raises the last failure", {
  calls <- 0L
  local_mocked_bindings(
    file_move = function(path, new_path) {
      calls <<- calls + 1L
      stop("[EACCES] Failed to move: permission denied")
    },
    .package = "fs"
  )

  expect_error(
    .st_move_with_retry("from", "to", attempts = 3L, wait_seconds = 0),
    "permission denied"
  )
  expect_identical(calls, 3L)
})

test_that("the pause doubles after each failed move, up to the cap", {
  waits <- vapply(
    1:9,
    .st_move_retry_wait,
    numeric(1L),
    wait_seconds     = 0.5,
    max_wait_seconds = 8
  )

  expect_identical(waits, c(0.5, 1, 2, 4, 8, 8, 8, 8, 8))

  # With the defaults a move is tried 10 times over about 47 seconds
  expect_identical(formals(.st_move_with_retry)$attempts, 10L)
  expect_identical(sum(waits), 47.5)
})
