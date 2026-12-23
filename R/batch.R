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
#' the new version for the catalog until the batch ends. Saves with a
#' request work the same way. Finish the batch before calling [st_rebuild()],
#' [st_record_outcome()] or [st_prune_versions()] on these stores. Dry runs
#' are allowed.
#'
#' The notes are plain lists, so a process forked from the session that
#' opened the batch (for example with [parallel::mclapply()]) can save files,
#' call `st_batch_take()` and return the notes with its result. Two processes
#' must not save the same file in one batch.
#'
#' Each process sees the versions known at the start plus its own saves.
#' Until the batch finishes, [st_load()] can read a live file newer than
#' the last recorded version. No other session should save to these stores,
#' and this one should use one address for each store.
#'
#' `st_batch_finish()` checks each affected catalog against the start of
#' the batch, adds the missing versions in one write per store and closes
#' the batch. If it fails, the batch keeps the notes, even if some stores
#' were updated, and refuses new saves. Check the stores and call
#' `st_batch_finish()` again in the same session. To withdraw the notes
#' instead, call `st_batch_take()`. It reads the stores again, because a
#' version can be recorded even if the drive reported an error. If they
#' cannot be read, the batch goes on refusing new saves.
#'
#' If the session ends, pending notes are lost. After a complete live file
#' and its sidecar were written, an ordinary save of the same object can
#' record the missing version. A save with a request can refuse to proceed
#' if the live file disagrees with the retained version. Keep a copy of
#' any new data needed, use [st_restore()] with `version = 0` to put the
#' last recorded version back, then retry the save with the request.
#'
#' A batch needs the default retention policy (`retain_versions = Inf`),
#' because pruning rewrites the catalog. Automatic pruning is skipped for
#' stores in the batch.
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
    if (is.null(.st_alias_get(one))) {
      cli::cli_abort("Store {.val {one}} is not initialized.")
    }
    as.character(.st_catalog_path(alias = one))
  }, character(1)))
  if (anyDuplicated(.st_fold_path(paths))) {
    cli::cli_abort("Two stores differ only in the spelling of their address.")
  }
  catalogs <- lapply(paths, .st_catalog_read_disk, missing = NULL)
  names(catalogs) <- paths
  present <- !vapply(catalogs, is.null, logical(1))
  catalogs[!present] <- list(.st_catalog_empty())
  st_state_set(batch = list(
    start = data.table::copy(catalogs), catalogs = catalogs,
    present = present, entries = list(), saves = 0L, seen = list()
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
  if (isTRUE(batch$failed)) {
    # Withdrawn notes: this process must not see their versions any more,
    # except those on the drive. A write that reported an error can have
    # worked, so only the drive knows. Until it answers, no new saves.
    batch <- tryCatch({
      for (path in names(batch$start)) {
        batch <- .st_batch_known(batch, path, .st_batch_read(path, path))
      }
      batch$catalogs <- data.table::copy(batch$start)
      batch$failed <- FALSE
      batch
    }, error = function(e) {
      cli::cli_warn(c(
        "The stores of the batch cannot be read, so it refuses new saves.",
        "i" = "Call {.fn st_batch_take} again, or finish the batch."
      ), parent = e)
      batch
    })
  }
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
  flat <- vapply(entries, function(entry) {
    is.character(entry[["catalog_path"]])
  }, logical(1))
  if (!all(flat)) {
    cli::cli_abort("{.arg entries} must be one flat list of notes.")
  }
  batch$entries <- c(entries, batch$entries)
  # Until every store is written. st_save() refuses to add to a failed batch.
  batch$failed <- TRUE
  batch$seen <- c(batch$seen, batch$entries)
  st_state_set(batch = batch)

  # Two aliases may name the same store. Check every store before writing.
  paths <- vapply(batch$entries, `[[`, character(1), "catalog_path")
  by_store <- split(batch$entries, paths)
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
        catalog <- .st_batch_point(catalog, path, batch$seen)
        .st_catalog_write(catalog, path = path)
        recorded <- recorded + sum(missing)
      }
      batch <- .st_batch_known(batch, path, catalog)
      st_state_set(batch = batch)
    })
  }
  st_state_set(batch = NULL)
  invisible(recorded)
}

# Point each file to its last save. Notes can arrive in any order, some after
# an earlier try, and a clock can step back, so each note has its number in
# the batch. Forked processes go on from the same number, and only one
# process saves a given file.
.st_batch_point <- function(catalog, path, notes) {
  field <- function(name) vapply(notes, `[[`, character(1), name)
  versions <- function() {
    vapply(notes, function(note) note$version$version_id, character(1))
  }
  notes <- notes[field("catalog_path") == path &
    versions() %in% catalog$versions$version_id]
  notes <- notes[order(vapply(notes, `[[`, integer(1), "save"))]
  notes <- notes[!duplicated(field("artifact_id"), fromLast = TRUE)]

  files <- field("artifact_id")
  newest <- versions()
  formats <- field("format")
  catalog$artifacts[match(files, artifact_id), `:=`(
    latest_version_id = newest, format = formats
  )]

  return(catalog)
}

# What the drive holds is what the batch knows from now on.
.st_batch_known <- function(batch, path, catalog) {
  batch$present[[path]] <- batch$present[[path]] || nrow(catalog$versions) > 0L
  batch$start[[path]] <- data.table::copy(catalog)

  return(batch)
}

# A missing catalog looks like a new store. Never replace known history.
.st_batch_read <- function(path, alias) {
  batch <- st_state_get("batch")
  start <- batch$start[[path]]
  retry <- "Notes are kept. Check the store and call {.fn st_batch_finish} again."
  if (is.null(start)) {
    cli::cli_abort(c("Store {.val {alias}} is outside this batch.", "i" = retry))
  }
  catalog <- tryCatch({
    .st_catalog_read_disk(path, missing = NULL)
  }, error = function(e) {
    cli::cli_abort(c("Cannot read store {.val {alias}}.", "i" = retry),
      parent = e)
  })
  if (is.null(catalog) && !batch$present[[path]]) return(.st_catalog_empty())
  if (is.null(catalog) ||
      !all(start$versions$version_id %in% catalog$versions$version_id) ||
      (!is.null(start[["store_id"]]) &&
       !identical(start[["store_id"]], catalog[["store_id"]]))) {
    cli::cli_abort(c(
      "Store {.val {alias}} lost its catalog, earlier versions or original ID.",
      "i" = retry
    ))
  }
  catalog
}

# The catalog a batch read when it started, plus this process's saves. NULL
# when no batch is open or the store is not part of it.
.st_batch_catalog <- function(catalog_path) {
  batch <- st_state_get("batch")
  if (is.null(batch)) {
    return(NULL)
  }
  path <- as.character(catalog_path)
  known <- names(batch$catalogs)
  if (!path %in% known && .st_fold_path(path) %in% .st_fold_path(known)) {
    # Perhaps the same store, whose saves would then escape the batch.
    cli::cli_abort(c(
      "A store of the batch has another spelling of the address {.file {path}}.",
      "i" = "Use one address for each store."
    ))
  }
  return(batch$catalogs[[path]])
}

# Note one new version in the open batch.
.st_batch_note <- function(entry, catalog_path) {
  batch <- st_state_get("batch")
  key <- as.character(catalog_path)
  batch$catalogs[[key]] <- .st_catalog_add_entry(batch$catalogs[[key]], entry)
  entry$catalog_path <- key
  batch$saves <- batch$saves + 1L
  entry$save <- batch$saves
  batch$entries <- c(batch$entries, list(entry))
  st_state_set(batch = batch)

  invisible(NULL)
}

# These operations publish changes immediately, while batch saves are pending.
.st_batch_refuse <- function(path = NULL, alias = NULL, auto_switch = FALSE) {
  if (is.null(st_state_get("batch"))) return(invisible(NULL))
  aliases <- if (is.null(path) || !is.null(alias)) {
    alias %||% "default"
  } else {
    vapply(path, function(file) {
      .st_normalize_user_path(file, verbose = FALSE,
        auto_switch = auto_switch)$alias
    }, character(1))
  }
  for (one in unique(aliases)) {
    if (!is.null(.st_batch_catalog(.st_catalog_path(one)))) {
      cli::cli_abort("Finish the batch for store {.val {one}} first.")
    }
  }
  invisible(NULL)
}
