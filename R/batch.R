# Batches: many saves, one update of each catalog.
#
# Every save reads and rewrites the catalog of its store (the list of all
# files and versions). On a network drive those two steps, and the wait for
# each other file operation, add up to many seconds per save, and two
# processes that rewrite one catalog at the same time would lose a version.
# In a batch, each save writes its own files and only notes what the catalog
# must say. Processes started from the session that opened the batch can
# therefore save different files at the same time; that session alone then
# adds every note to the catalogs, in one write per store.

#' Save many files with one catalog update
#'
#' Between `st_batch_start()` and `st_batch_finish()`, [st_save()] writes the
#' file, its sidecar and its version snapshot as usual, but does not touch
#' the catalog of the stores in the batch. It keeps a note of the new
#' version, which `st_batch_take()` returns. `st_batch_finish()` adds the
#' notes to the catalogs, one write per store, and closes the batch.
#'
#' The notes are plain lists, so a process forked from the session that
#' opened the batch (for example with [parallel::mclapply()]) can save files,
#' call `st_batch_take()` and return the notes with its result. Two processes
#' must not save the same file in one batch.
#'
#' Until the batch is finished:
#'
#' * the catalogs of its stores are read once, when it starts; a save sees
#'   those, plus what the same process has saved;
#' * no other session should save to these stores;
#' * if the session ends, the new versions are not recorded. Their files are
#'   there, and the next save of the same object records them, as after any
#'   save that stopped half way.
#'
#' A batch needs the default retention policy (`retain_versions = Inf`),
#' because pruning rewrites the catalog.
#'
#' @param alias Character vector of the aliases of the stores in the batch.
#' @param entries List of notes returned by `st_batch_take()`, from this and
#'   any other process, in one flat list. By default, those of this process.
#' @return `st_batch_start()` and `st_batch_finish()` return, invisibly, the
#'   aliases and the number of versions recorded. `st_batch_take()` returns
#'   the notes of this process since the last call, as a list, and forgets
#'   them.
#' @family version-store
#' @examples
#' local({
#'   root <- tempfile("stamp-batch-")
#'   old_opts <- st_opts_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, alias = "batch_example", verbose = FALSE)
#'   st_batch_start("batch_example")
#'   for (i in 1:3) {
#'     st_save(i, sprintf("value-%d.rds", i), alias = "batch_example",
#'             verbose = FALSE)
#'   }
#'   st_batch_finish()
#'   nrow(st_catalog_query("batch_example"))
#' })
#' @export
st_batch_start <- function(alias) {
  if (!is.null(st_state_get("batch"))) {
    cli::cli_abort("A batch is already open. Finish it first.")
  }
  if (!is.character(alias) || !length(alias) || anyNA(alias)) {
    cli::cli_abort("{.arg alias} must name the stores of the batch.")
  }
  policy <- .st_normalize_policy(st_opts("retain_versions", .get = TRUE) %||% Inf)
  if (!identical(policy$kind, "all")) {
    cli::cli_abort("A batch needs {.code retain_versions = Inf}.")
  }

  alias <- unique(alias)
  catalogs <- lapply(alias, function(one) .st_catalog_read(alias = one))
  names(catalogs) <- vapply(
    alias,
    function(one) as.character(.st_catalog_path(alias = one)),
    character(1)
  )
  st_state_set(batch = list(catalogs = catalogs, entries = list()))

  invisible(alias)
}

#' @rdname st_batch_start
#' @export
st_batch_take <- function() {
  batch <- st_state_get("batch")
  if (is.null(batch)) {
    return(list())
  }
  entries <- batch$entries
  batch$entries <- list()
  st_state_set(batch = batch)

  return(entries)
}

#' @rdname st_batch_start
#' @export
st_batch_finish <- function(entries = st_batch_take()) {
  force(entries)
  if (is.null(st_state_get("batch"))) {
    cli::cli_abort("No batch is open.")
  }
  # Closed first: from here on the catalogs are read from the store.
  st_state_set(batch = NULL)

  recorded <- 0L
  by_alias <- split(
    entries,
    vapply(entries, function(entry) entry$alias, character(1))
  )
  for (alias in names(by_alias)) {
    catalog_path <- .st_catalog_path(alias = alias)
    lock_path <- fs::path(fs::path_dir(catalog_path), "catalog.lock")
    .st_with_lock(lock_path, {
      cat <- .st_catalog_read(alias = alias)
      known <- cat$versions$version_id
      for (entry in by_alias[[alias]]) {
        if (!entry$version$version_id %in% known) {
          cat <- .st_catalog_add_entry(cat, entry)
          recorded <- recorded + 1L
        }
      }
      .st_catalog_write(cat, alias = alias)
    })
  }

  invisible(recorded)
}

# The catalog a batch read when it started, plus this process's saves. NULL
# when no batch is open or the store is not part of it.
.st_batch_catalog <- function(catalog_path) {
  batch <- st_state_get("batch")
  if (is.null(batch)) {
    return(NULL)
  }
  return(batch$catalogs[[as.character(catalog_path)]])
}

# Note one new version in the open batch.
.st_batch_note <- function(entry, catalog_path) {
  batch <- st_state_get("batch")
  key <- as.character(catalog_path)
  batch$catalogs[[key]] <- .st_catalog_add_entry(batch$catalogs[[key]], entry)
  batch$entries <- c(batch$entries, list(entry))
  st_state_set(batch = batch)

  invisible(NULL)
}

# Is this the path of a file of a store in the open batch? The catalog and
# the other files in the store's state folder do not count.
.st_batch_holds <- function(path) {
  batch <- st_state_get("batch")
  if (is.null(batch)) {
    return(FALSE)
  }
  states <- dirname(names(batch$catalogs))
  path <- as.character(path)
  any(startsWith(path, paste0(dirname(states), "/"))) &&
    !any(startsWith(path, paste0(states, "/")))
}
