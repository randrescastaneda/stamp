#' Rebuild a damaged or missing catalog from saved versions
#'
#' The catalog lists the files in a store, their versions and their parents.
#' Preview the repair first. A readable catalog is never replaced.
#'
#' @param alias Store name registered with [st_init()]. `NULL` means
#'   `"default"`.
#' @param dry_run If `TRUE`, report what would be recovered without writing
#'   anything. Set to `FALSE` to write the catalog.
#'
#' @details
#' **No other process may use the store during the repair.** The catalog lock
#' may not work on a network drive. Finish any open batch for this store first.
#'
#' A version needs a data file and a readable note with a save time and a
#' matching file location. A complete version left by an interrupted save
#' can appear for the first time. The repair leaves version folders alone.
#' It checks committed execution records to recover the store ID. Conflicting
#' IDs or a failed record checksum stop the repair.
#'
#' **The repair does not check the data.** Damaged data stays listed so that
#' an older version cannot silently take its place. Execution checks reject
#' changed data. Ordinary reads may only warn, or say nothing with
#' `verbose = FALSE`.
#'
#' The old save numbers are lost. The current note identifies the newest
#' version by save time and content. Ties favor identical notes, then the
#' highest version ID. If no version matches, the clock decides. `uncertain`
#' names the files with an unresolved tie, no match, or a match that is not
#' the latest by the clock. That happens when a clock moved back, but also
#' when somebody put back an old note. A match gets save number 1. The next
#' save gets 2, or 1 if there was no match.
#'
#' A folder inside the store that is the root of another alias, or has a folder
#' called `.stamp` or like the state folder of this store, counts as another
#' store. If it holds versions, `left_out` names it. A catalog in any other
#' folder stops the repair until that store is registered with [st_init()]. A
#' store that is not registered, has its own name for the state folder and
#' lost its catalog cannot be recognized: register it first. Folders reached
#' through a symbolic link are not read and not reported.
#'
#' Older positions depend on the clock. After a clock change, a request for
#' the previous version may return a different save. Older releases of stamp
#' use the clock for every position, although [st_catalog_query()] shows them
#' the last save. Check the order before pruning, as
#' [st_prune_versions()] could delete the wrong older version.
#'
#' When replacing a damaged catalog, stamp first copies it to
#' `catalog.qs2.damaged-<UTC time>` in the same folder. If the copy is
#' readable, the repair stops. To undo a replacement, stop all use of the
#' store and copy the file named by `backup` back over `catalog.qs2`. This
#' restores the original damaged file. A missing catalog has no backup.
#'
#' @return Invisibly, a list with `written` (whether the catalog was written),
#'   counts of `files`, `versions` and `parents` (parent links), `store_id`
#'   (or `NULL`), `backup` (path or `NA`), and three data tables. File names
#'   are relative to the store.
#'   * `left_out` gives the file, version ID and reason for each omission. For
#'     another store inside this one it gives the folder and no version ID.
#'   * `uncertain` gives the file and reason when the newest save is uncertain.
#'   * `parents_differ` gives the file and version ID when `parents.json`
#'     disagrees with the note or one of them is damaged. The repair uses
#'     `parents.json` unless it is missing or damaged. If both are damaged, it
#'     keeps the parents that can still be read.
#' @examples
#' \dontrun{
#' preview <- st_rebuild_catalog()
#' preview$left_out
#' preview$uncertain
#' preview$parents_differ
#' # After checking the preview and stopping other use of the store
#' repair <- st_rebuild_catalog(dry_run = FALSE)
#' repair$backup
#' }
#' @export
st_rebuild_catalog <- function(alias = NULL, dry_run = TRUE) {
  alias <- alias %||% "default"
  if (is.null(.st_alias_get(alias))) {
    cli::cli_abort("Unknown alias {.val {alias}}.")
  }
  if (!is.logical(dry_run) || length(dry_run) != 1L || is.na(dry_run)) {
    cli::cli_abort("{.arg dry_run} must be TRUE or FALSE.")
  }
  .st_batch_refuse(alias = alias)
  # Taking the lock creates folders: a drive that is away would look empty.
  root <- .st_alias_get(alias)$root
  if (!dir.exists(root)) {
    cli::cli_abort("Cannot find the folder of the store, {.file {root}}.")
  }
  path <- .st_catalog_path(alias)
  rebuild <- function() {
    present <- !.st_is_absent(path)
    if (present && .st_catalog_readable(path)) {
      cli::cli_abort("The catalog is readable. Rebuilding would lose save order.")
    }
    result <- .st_catalog_from_folders(alias)
    result$backup <- NA_character_
    if (dry_run) return(result)

    if (present) {
      backup <- paste0(path, ".damaged-", gsub(":", "", .st_now_utc()))
      if (!.st_is_absent(backup)) cli::cli_abort("Backup already exists.")
      .st_copy_file(path, backup)
      if (.st_catalog_readable(backup)) {
        fs::file_delete(backup)
        cli::cli_abort("The copy is readable. Check the drive and try again.")
      }
      result$backup <- backup
    }
    .st_catalog_write(result$catalog, alias)
    .st_catalog_read_disk(path, missing = cli::cli_abort("Catalog missing."))
    result
  }

  # Taking the lock can itself create a file.
  result <- if (dry_run) {
    rebuild()
  } else {
    .st_with_lock(file.path(dirname(path), "catalog.lock"), rebuild())
  }
  catalog <- result$catalog
  files <- nrow(catalog$artifacts)
  versions <- nrow(catalog$versions)
  parents <- nrow(catalog$parents_index)
  action <- if (dry_run) "Preview" else "Rebuilt catalog"
  cli::cli_inform(c(
    "{action} - {files} file{?s}, {versions} version{?s}, {parents} parent link{?s}."
  ))
  if (nrow(result$left_out)) {
    cli::cli_warn("Some versions were left out. See {.field left_out}.")
  }
  if (nrow(result$uncertain)) {
    cli::cli_warn("The newest version is uncertain. See {.field uncertain}.")
  }
  if (nrow(result$parents_differ)) {
    cli::cli_warn("Parent lists differ. See {.field parents_differ}.")
  }
  invisible(list(written = !dry_run, files = files, versions = versions,
    parents = parents, store_id = catalog$store_id, left_out = result$left_out,
    uncertain = result$uncertain, parents_differ = result$parents_differ,
    backup = result$backup))
}

.st_catalog_readable <- function(path) {
  tryCatch({
    .st_read_qs2(path)
    TRUE
  }, error = function(e) FALSE)
}

# Only committed records can identify the store, even for a file with no saves.
.st_recover_store_id <- function(markers) {
  id <- NULL
  for (marker in markers) {
    receipt <- file.path(dirname(marker), "receipt.json")
    if (!identical(readLines(marker, warn = FALSE), st_hash_file(receipt))) {
      cli::cli_abort("Invalid checksum for {.file {receipt}}.")
    }
    record <- jsonlite::read_json(receipt, simplifyVector = FALSE)
    if (identical(record$schema, 1L)) next
    store <- record$artifact$store
    if (!identical(record$schema, 2L) || !.st_proof_string(store) ||
        (!is.null(id) && !identical(store, id))) {
      cli::cli_abort("Missing or conflicting store ID in {.file {receipt}}.")
    }
    id <- store
  }
  id
}

# A drive fault must stop the repair, a damaged note must not. Bytes that make
# no sense are damage only when all of them arrived.
.st_recover_note <- function(path) {
  if (is.na(path)) return(NULL)
  input <- file(path, "rb")
  on.exit(close(input))
  bytes <- raw()
  repeat {
    chunk <- readBin(input, "raw", 65536L)
    bytes <- c(bytes, chunk)
    if (length(chunk) < 65536L) break
  }
  note <- tryCatch({
    meta <- if (endsWith(tolower(path), ".json")) {
      jsonlite::parse_json(rawToChar(bytes))
    } else {
      qs2::qs_deserialize(bytes)
    }
    # A vector in a scalar field would turn one version into several rows.
    for (field in c("content_hash", "code_hash", "format", "size_bytes")) {
      if (length(meta[[field]]) > 1L) stop("Not one value.")
      if (!length(meta[[field]])) meta[[field]] <- NULL
    }
    list(meta = .st_sidecar_decode(meta), bytes = bytes)
  }, error = function(e) NULL)
  if (is.null(note) && !identical(as.numeric(length(bytes)),
      as.numeric(file.size(path)))) {
    cli::cli_abort("Cannot read {.file {path}}.")
  }
  note
}

# The parents as the catalog records them, and whether the list was whole. The
# usual reader drops broken entries, so count them before.
.st_recover_parents <- function(parents, meta, norm) {
  usable <- .st_parents_normalize(parents)
  entries <- if (is.data.frame(parents)) {
    nrow(parents)
  } else if (is.list(parents) && !is.null(parents$path) &&
             !is.null(parents$version_id)) {
    1L
  } else {
    length(parents)
  }
  usable <- lapply(usable, function(parent) parent[c("path", "version_id")])
  single <- vapply(usable, function(parent) {
    all(vapply(parent, function(x) {
      is.atomic(x) && length(x) == 1L && !is.na(x)
    }, logical(1)))
  }, logical(1))
  meta$parents <- lapply(usable[single], lapply, as.character)
  list(parents = .st_execution_parents(meta, norm),
    whole = sum(single) == entries)
}

# Use one inventory for live notes, version notes and all presence checks.
.st_catalog_from_folders <- function(alias) {
  cfg <- .st_alias_get(alias)
  if (is.null(cfg)) cli::cli_abort("Unknown alias {.val {alias}}.")
  # The listing gives full addresses, so `~` must be written out.
  expand <- function(path) {
    sub("/+$", "", as.character(fs::path_norm(fs::path_expand(path))))
  }
  root <- expand(cfg$root)
  prefix <- paste0(root, "/")
  paths <- as.character(fs::dir_ls(root, all = TRUE, recurse = TRUE))
  # Drop what is inside a folder, and say whether it held any version.
  drop <- function(folder) {
    inside <- startsWith(.st_fold_path(paste0(paths, "/")),
      paste0(.st_fold_path(folder), "/"))
    held <- any(grepl("/versions/", substring(paths[inside], nchar(prefix)),
      ignore.case = TRUE))
    paths <<- paths[!inside]
    held
  }
  state <- expand(cfg$stamp_path)
  if (!identical(state, root)) drop(state)
  states <- paths[.st_fold_path(basename(paths)) %in%
    .st_fold_path(c(".stamp", cfg$state_dir))]
  others <- unique(c(dirname(states), expand(st_alias_list()$root)))
  others <- others[startsWith(.st_fold_path(others), .st_fold_path(prefix))]
  others <- others[vapply(others, drop, logical(1))]
  others <- data.table(file = substring(others, nchar(prefix) + 1L),
    version_id = NA_character_, reason = "inside another store")
  # Any other catalog belongs to a store whose root is not known: its state
  # folder can have any name and depth. Taking its files into this store
  # would let a pruning here delete them.
  catalogs <- paths[.st_fold_path(basename(paths)) == "catalog.qs2" &
    .st_fold_path(basename(dirname(paths))) != "catalog.qs2" &
    !paths %in% dirname(paths)]
  known <- file.path(expand(st_alias_list()$stamp_path), "catalog.qs2")
  catalogs <- catalogs[!.st_fold_path(catalogs) %in% .st_fold_path(known)]
  if (length(catalogs)) {
    cli::cli_abort(c(
      "There is another store inside this one, with its list in {.file {catalogs}}.",
      "i" = "Register it first with {.fn st_init}, with its own alias, root and
             {.arg state_dir}, so that its files are left aside. If it is only
             a copy of a list, move it out of the store."
    ))
  }
  # One name can have capitals in one place and not in another. Return the
  # spelling of the drive, or NA when the file is absent.
  known <- .st_fold_path(paths)
  found <- function(path) paths[match(.st_fold_path(path), known)]
  catalog <- .st_catalog_empty()
  relative <- substring(paths, nchar(prefix) + 1L)
  markers <- paths[grepl("/executions/[^/]+/COMMITTED$", relative,
    ignore.case = TRUE)]
  markers <- markers[!dir.exists(markers)]
  catalog$store_id <- .st_recover_store_id(markers)
  dirs <- paths[grepl("/versions/[^/]+$", relative, ignore.case = TRUE)]
  # A version folder has something in it. A stray file has not.
  dirs <- dirs[dirs %in% dirname(paths) &
    is.na(found(file.path(dirs, "stmeta")))]
  storage <- dirname(dirname(dirs))
  files <- unique(storage)
  index <- match(storage, files)
  relative <- substring(files, nchar(prefix) + 1L)
  norms <- lapply(relative, .st_execution_path, alias = alias)
  ids <- vapply(norms, function(norm) {
    .st_artifact_id(norm$logical_path, alias, catalog)
  }, character(1))

  notes <- function(base) {
    json <- found(paste0(base, ".json"))
    qs <- found(paste0(base, ".qs2"))
    has_qs <- !is.na(qs)
    list(json = json, qs = qs,
      mode = fifelse(!is.na(json), fifelse(has_qs, "both", "json"), "qs2"))
  }
  # The JSON note counts, unless only the qs2 one says when and where.
  read <- function(notes, i, norm) {
    usable <- function(note) {
      .st_proof_string(note$meta$created_at) &&
        .st_same_artifact_location(note$meta$path, norm)
    }
    json <- .st_recover_note(notes$json[i])
    if (usable(json)) return(json)
    qs <- .st_recover_note(notes$qs[i])
    if (is.null(json) || usable(qs)) qs else json
  }
  live <- notes(file.path(files, "stmeta", paste0(basename(files), ".stmeta")))
  saved <- notes(file.path(dirs, "sidecar"))
  data <- !is.na(found(file.path(dirs, "artifact")))
  parents <- found(file.path(dirs, "parents.json"))

  # Compare the bytes only to resolve ties. Editing a key can change the
  # live note without changing the time or the contents of the last save.
  rows <- vector("list", length(dirs))
  links <- vector("list", length(dirs))
  for (group in split(seq_along(dirs), index)) {
    k <- index[group[1L]]
    norm <- norms[[k]]
    current <- read(live, k, norm)
    for (i in group) {
      note <- if (data[i]) read(saved, i, norm)
      meta <- note$meta
      reason <- if (!data[i]) {
        "missing data file"
      } else if (is.na(saved$json[i]) && is.na(saved$qs[i])) {
        "missing note"
      } else if (is.null(meta)) {
        "damaged note"
      } else if (!.st_proof_string(meta$created_at)) {
        "missing save time"
      } else if (!.st_same_artifact_location(meta$path, norm)) {
        "wrong location"
      }
      row <- list(file = relative[k], version_id = basename(dirs[i]),
        reason = reason %||% NA_character_)
      rows[[i]] <- row
      if (!is.null(reason)) next

      # Use the other list when one is damaged. With both damaged, keep what
      # can be read, as a save does with an incomplete list.
      original <- .st_recover_parents(meta$parents, meta, norm)
      written <- original
      if (!is.na(parents[i])) {
        file <- .st_recover_note(parents[i])
        written <- if (is.null(file)) {
          list(parents = list(), whole = FALSE)
        } else .st_recover_parents(file$meta, meta, norm)
      }
      different <- !original$whole || !identical(original, written)
      use_note <- !written$whole &&
        (original$whole || !length(written$parents))
      selected <- if (use_note) original$parents else written$parents
      if (length(selected)) {
        links[[i]] <- list(
          parent_artifact_id = vapply(selected, function(p) {
            .st_artifact_id(p$path, alias, catalog)
          }, character(1)),
          parent_version_id = vapply(selected, `[[`, character(1), "version_id"),
          child_artifact_id = ids[k], child_version_id = row$version_id)
      }
      mode <- if (.st_sidecar_is_modern(meta)) {
        meta$attrs$stamp$sidecars
      } else saved$mode[i]
      rows[[i]] <- c(row, list(artifact_id = ids[k], path = norm$logical_path,
        format = as.character(meta$format %||% NA_character_),
        content_hash = as.character(meta$content_hash %||% NA_character_),
        code_hash = as.character(meta$code_hash %||% NA_character_),
        size_bytes = as.numeric(meta$size_bytes %||% NA_real_),
        created_at = meta$created_at, sidecar_format = mode,
        save_number = NA_integer_, different = different,
        matches = .st_proof_string(meta$content_hash) &&
          identical(meta$created_at, current$meta$created_at) &&
          identical(meta$content_hash, current$meta$content_hash),
        exact = identical(note$bytes, current$bytes)))
    }
  }
  .st_recovered_catalog(catalog, rows, links, others)
}

.st_recovered_catalog <- function(catalog, rows, links, others) {
  empty <- data.table(file = character(), version_id = character(),
    reason = character())
  versions <- rbindlist(c(list(empty), rows), fill = TRUE)
  left_out <- rbind(others,
    versions[!is.na(versions$reason), names(empty), with = FALSE])
  good <- versions[is.na(versions$reason)]
  uncertain <- empty[, .(file, reason)]
  different <- empty[, .(file, version_id)]
  if (nrow(good)) {
    different <- good[which(good$different), .(file, version_id)]
    # A number counts only after the last unnumbered row of its file.
    setorderv(good, c("file", "matches", "exact", "version_id"))
    matches <- exact <- reason <- NULL
    last <- good[, {
      count <- sum(matches & (exact == exact[.N]))
      why <- if (!count) "no matching live note" else if (count > 1L) {
        "several matching notes"
      } else if (max(created_at) > created_at[.N]) {
        "the clock disagrees with the live note"
      } else NA_character_
      list(row = .I[.N], found = count > 0L, reason = why)
    }, by = file]
    uncertain <- last[!is.na(reason), .(file, reason)]
    set(good, last$row[last$found], "save_number", 1L)
    catalog$versions <- good[, names(catalog$versions), with = FALSE]
    newest <- good[.st_newest_first(catalog$versions)]
    catalog$artifacts <- newest[, .(path = path[1L], format = format[1L],
      latest_version_id = version_id[1L], n_versions = .N), by = artifact_id]
    catalog$parents_index <- rbindlist(c(list(catalog$parents_index), links))
  }
  list(catalog = catalog, left_out = left_out, uncertain = uncertain,
    parents_differ = different)
}
