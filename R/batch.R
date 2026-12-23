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
#' file, its sidecar and its version snapshot as usual. It keeps a note of
#' the new version for the catalog. The first execution record can give the
#' store an ID on disk, but the versions stay pending until the batch ends.
#'
#' The notes are plain lists, so a process forked from the session that
#' opened the batch (for example with [parallel::mclapply()]) can save files,
#' call `st_batch_take()` and return the notes with its result. Two processes
#' must not save the same file in one batch.
#'
#' Each process sees the versions known at the start plus its own saves.
#' Until the batch finishes, [st_load()] can read a live file newer than
#' the last recorded version. No other session should save to these stores.
#'
#' `st_batch_finish()` checks each affected catalog against the start of
#' the batch, adds the missing versions in one write per store and closes
#' the batch. If it fails, the batch keeps the notes, even if some stores
#' were updated. Check the stores and call `st_batch_finish()` again in
#' the same session. To withdraw the notes, call `st_batch_take()`.
#'
#' If the session ends, pending notes are lost. After a complete live file
#' and its sidecar were written, an ordinary save of the same object can
#' record the missing version. A save with a request can refuse to proceed
#' if the live file disagrees with the retained version. Keep a copy of
#' any new data needed, use [st_restore()] with `version = 0` to put the
#' last recorded version back, then retry the save with the request.
#'
#' A batch needs the default retention policy (`retain_versions = Inf`),
#' because pruning rewrites the catalog.
#'
#' @param alias Character vector of the aliases of the stores in the batch.
#' @param entries List of notes returned by `st_batch_take()`, from this and
#'   any other process, in one flat list. Notes still held by this process
#'   are included automatically.
#' @return `st_batch_start()` and `st_batch_finish()` return, invisibly, the
#'   aliases and the number of versions newly recorded by this call.
#'   `st_batch_take()` returns the notes held by this process as a list
#'   and forgets them.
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
  paths <- unique(vapply(alias, function(one) {
    as.character(.st_catalog_path(alias = one))
  }, character(1)))
  catalogs <- lapply(paths, .st_catalog_read_disk)
  names(catalogs) <- paths
  # Forked workers inherit the same candidate even on a drive without locks.
  candidates <- lapply(catalogs, function(catalog) {
    catalog[["store_id"]] %||% .st_new_store_id()
  })
  st_state_set(batch = list(
    start = data.table::copy(catalogs), catalogs = catalogs,
    candidates = candidates, entries = list()
  ))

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
st_batch_finish <- function(entries = list()) {
  # An explicit st_batch_take() in the argument can change the batch.
  force(entries)
  batch <- st_state_get("batch")
  if (is.null(batch)) {
    cli::cli_abort("No batch is open.")
  }
  batch$entries <- c(entries, batch$entries)
  st_state_set(batch = batch)

  # Two aliases may name the same store. Check every store before writing.
  aliases <- vapply(batch$entries, function(entry) entry$alias, character(1))
  paths <- vapply(unique(aliases), function(alias) {
    as.character(.st_catalog_path(alias))
  }, character(1))
  by_store <- split(batch$entries, paths[aliases])
  for (path in names(by_store)) {
    .st_batch_read(path, by_store[[path]][[1L]]$alias)
  }

  recorded <- 0L
  for (path in names(by_store)) {
    notes <- by_store[[path]]
    alias <- notes[[1L]]$alias
    lock_path <- fs::path(fs::path_dir(path), "catalog.lock")
    .st_with_lock(lock_path, {
      catalog <- .st_batch_read(path, alias)
      ids <- vapply(notes, function(note) note$version$version_id, character(1))
      missing <- !duplicated(ids) & !ids %in% catalog$versions$version_id
      if (any(missing)) {
        for (note in notes[missing]) {
          catalog <- .st_catalog_add_entry(catalog, note)
        }
        .st_catalog_write(catalog, alias = alias)
        recorded <- recorded + sum(missing)
      }
    })
  }
  st_state_set(batch = NULL)
  invisible(recorded)
}

# A missing catalog looks like a new store. Never replace known history.
.st_batch_read <- function(path, alias) {
  start <- st_state_get("batch")$start[[path]]
  retry <- "Notes are kept. Check the store and call {.fn st_batch_finish} again."
  if (is.null(start)) {
    cli::cli_abort(c("Store {.val {alias}} is outside this batch.", "i" = retry))
  }
  catalog <- tryCatch(.st_catalog_read_disk(path), error = function(e) {
    cli::cli_abort(c("Cannot read store {.val {alias}}.", "i" = retry),
      parent = e)
  })
  if (!all(start$versions$version_id %in% catalog$versions$version_id) ||
      (!is.null(start[["store_id"]]) &&
       !identical(start[["store_id"]], catalog[["store_id"]]))) {
    cli::cli_abort(c(
      "Store {.val {alias}} is missing earlier versions or its original ID.",
      "i" = retry
    ))
  }
  .st_batch_know_id(path, catalog[["store_id"]])
  catalog
}

# A store can get its ID during the batch: from then on, it must be there.
.st_batch_know_id <- function(path, id) {
  batch <- st_state_get("batch")
  batch$start[[path]]$store_id <- id
  st_state_set(batch = batch)
  invisible(NULL)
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
