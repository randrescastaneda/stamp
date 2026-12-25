# ---- Version store & catalog -------------------------------------------------

#' Normalize a path for use as an identifier (internal)
#'
#' Convert a path to an absolute, canonical character representation
#' suitable for deterministic hashing and use as an identifier.
#'
#' @param p Character path.
#' @return Character scalar absolute path.
#' @keywords internal
.st_norm_path <- function(p) as.character(fs::path_abs(p))

#' Location of an artifact inside its alias root (internal)
#'
#' The path of an artifact relative to the root of its alias. Unlike the
#' absolute path, it does not change with the machine, the drive letter or
#' the mount name through which a shared store is reached.
#'
#' @param path Character path to the artifact (absolute logical path).
#' @param alias Optional alias whose root is the reference.
#' @return Character scalar relative path, or `NA_character_` when `path` is
#'   not inside the alias root.
#' @keywords internal
.st_artifact_rel_path <- function(path, alias = NULL) {
  root <- .st_normalize_path(.st_root_dir(alias = alias))
  root_slash <- paste0(sub("/+$", "", root), "/")
  absolute <- .st_normalize_path(.st_norm_path(path))

  if (!startsWith(absolute, root_slash)) {
    return(NA_character_)
  }

  return(substring(absolute, nchar(root_slash) + 1L))
}

#' Artifact identifier recorded by an earlier stamp (internal)
#'
#' Earlier versions of stamp derived the identifier from the absolute path,
#' so the same artifact got another identifier on another machine or under
#' another mount name. This finds such a row for the artifact at `rel_path`:
#' a row saved from this same address, or a row whose recorded path ends in
#' `rel_path` and whose latest version folder exists at this location.
#'
#' @param artifacts The `artifacts` table of the alias catalog.
#' @param path Character absolute logical path of the artifact.
#' @param rel_path Character path of the artifact relative to the alias root.
#' @param alias Optional alias of the catalog.
#' @return Character scalar identifier, or `NA_character_` when no earlier
#'   row belongs to this artifact.
#' @keywords internal
.st_artifact_id_legacy <- function(artifacts, path, rel_path, alias = NULL) {
  # Windows records paths in lower case and may use backslashes.
  recorded <- tolower(gsub(
    "\\",
    "/",
    as.character(artifacts$path),
    fixed = TRUE
  ))

  # Saved from this same address.
  own <- tolower(.st_normalize_path(.st_norm_path(path)))
  same_address <- which(recorded == own)
  if (length(same_address)) {
    return(as.character(artifacts$artifact_id[[max(same_address)]]))
  }

  # Saved through another address. A recorded path that only ends like this
  # one could be another artifact (`sub/a.qs2` against `a.qs2`), so the row
  # counts only when its latest version is stored at this location.
  same_ending <- which(endsWith(recorded, paste0("/", tolower(rel_path))))
  for (i in rev(same_ending)) {
    version_dir <- .st_version_dir(
      rel_path,
      as.character(artifacts$latest_version_id[[i]]),
      alias = alias
    )
    if (!.st_is_absent(version_dir)) {
      return(as.character(artifacts$artifact_id[[i]]))
    }
  }

  return(NA_character_)
}

# Reads can follow a history to a copied folder or an old store address.
# Before writing, look for a different folder that holds that history.
# The identifier names the owner within the store. For older identifiers
# only the recorded address is available. If the owner has no versions
# left, the file or the store may have moved.
#
# Only a proven shared history may stop a write. Most places below are parts of
# an address on another computer: too long, a broken link, or not a folder.
# Each question is asked twice, because a network drive can miss one look. One
# that still has no answer proves nothing, and the write goes on as without it.
.st_history_elsewhere <- function(norm, catalog) {
  rel_path <- .st_artifact_rel_path(norm$logical_path, alias = norm$alias)
  if (is.na(rel_path) || !NROW(catalog$artifacts)) return(NA_character_)
  id <- .st_ask_twice(function() {
    .st_artifact_id(norm$logical_path, alias = norm$alias, catalog = catalog)
  }, unknown = NA_character_)
  row <- match(id, catalog$artifacts$artifact_id)
  if (is.na(row)) return(NA_character_)

  path <- as.character(catalog$artifacts$path[[row]])
  path <- gsub("\\", "/", path, fixed = TRUE)
  places <- substring(path, gregexpr("/", path, fixed = TRUE)[[1L]] + 1L)
  hashes <- vapply(tolower(c(rel_path, places)), secretbase::siphash13, "")
  named <- c(rel_path, places)[hashes == id]
  own_address <- tolower(.st_normalize_path(norm$logical_path))
  owner <- if (length(named)) {
    identical(tolower(named[[1L]]), tolower(rel_path))
  } else {
    identical(tolower(path), own_address)
  }

  known <- catalog$versions$version_id[catalog$versions$artifact_id == id]
  latest <- as.character(catalog$artifacts$latest_version_id[[row]])
  # Plain text: fs::path() ends R for an address exactly at the longest length.
  folder <- function(place) {
    paste0(.st_root_dir(norm$alias), "/", place, "/versions")
  }
  holds <- function(place) {
    !.st_is_absent(folder(place)) &&
      any(basename(fs::dir_ls(folder(place))) %in% known)
  }
  if (owner) {
    # The newest version is enough, and quicker than the whole list. When a
    # damaged row does not name it, the list decides.
    holds_own <- .st_ask_twice(function() {
      newest_here <- !is.na(latest) && nzchar(latest) &&
        !.st_is_absent(.st_version_dir(rel_path, latest, norm$alias))
      newest_here || holds(rel_path)
    }, unknown = TRUE)
    if (holds_own) return(NA_character_)
  }

  # A link in the store can lead back to this folder. That is one folder with
  # two addresses, not another folder.
  same_folder <- function(place) {
    if (.st_is_absent(folder(rel_path))) return(FALSE)
    real <- .st_fold_path(fs::path_real(folder(c(rel_path, place))))
    identical(real[[1L]], real[[2L]])
  }
  # Check the named place first, then possible destinations of a move.
  places <- unique(c(named, places))
  places <- places[tolower(places) != tolower(rel_path) &
                     !startsWith(places, "/")]
  for (place in places) {
    elsewhere <- .st_ask_twice(function() {
      holds(place) && !same_folder(place)
    }, unknown = FALSE)
    if (elsewhere) return(place)
  }
  return(NA_character_)
}

# The answer of a question to the drive, or `unknown` when it fails twice. R
# warns about an address that is too long; that is no news for the user here.
.st_ask_twice <- function(question, unknown) {
  suppressWarnings(tryCatch(question(), error = function(e) {
    tryCatch(question(), error = function(e) unknown)
  }))
}

.st_refuse_shared_history <- function(norm, catalog) {
  # A store whose list cannot be read is for the caller to report.
  force(catalog)
  place <- .st_history_elsewhere(norm, catalog)
  if (is.na(place)) return(invisible(NULL))
  cli::cli_abort(c(
    "{.file {norm$rel_path}} was not changed: it leads to the history of {.file {place}}.",
    "i" = "A folder of this store was copied or moved by hand, and two files would mix.",
    "i" = "Save under another name. If one folder is a copy, you can also move it out of the store."
  ), class = "stamp_shared_history")
}

#' Compute artifact identifier (internal)
#'
#' The identifier groups the versions of one artifact in the alias catalog.
#' It is a stable SipHash of the artifact's location inside the alias root
#' (its relative path, in lower case), so every machine that reaches the same
#' store computes the same identifier, whatever the drive letter or mount
#' name. Lower case is used because Windows paths are not case sensitive.
#'
#' An artifact that an earlier stamp recorded under an identifier derived
#' from its absolute path keeps that identifier: the catalog row is found by
#' [.st_artifact_id_legacy()] and nothing is rewritten. A path outside the
#' alias root has no location in it and keeps the absolute-path identifier.
#'
#' @param path Character path to the artifact (absolute logical path).
#' @param alias Optional alias whose catalog holds the artifact.
#' @param catalog Optional catalog of `alias`, when the caller has already
#'   read it.
#' @return Character scalar identifier.
#' @keywords internal
.st_artifact_id <- function(path, alias = NULL, catalog = NULL) {
  rel_path <- .st_artifact_rel_path(path, alias = alias)
  if (is.na(rel_path)) {
    return(secretbase::siphash13(.st_norm_path(path)))
  }

  portable_id <- secretbase::siphash13(tolower(rel_path))

  if (is.null(catalog)) {
    catalog <- .st_catalog_read(alias = alias)
  }
  artifacts <- catalog$artifacts
  if (NROW(artifacts) == 0L || portable_id %in% artifacts$artifact_id) {
    return(portable_id)
  }

  legacy_id <- .st_artifact_id_legacy(artifacts, path, rel_path, alias = alias)
  if (is.na(legacy_id)) {
    return(portable_id)
  }

  return(legacy_id)
}

#' Does a recorded path point at this artifact? (internal)
#'
#' A path recorded by another machine, or under another mount name, differs
#' from the local absolute path but ends in the same location inside the
#' alias root.
#'
#' @param recorded Character scalar path as recorded in a catalog or sidecar.
#' @param norm Normalized path list with `logical_path` and `rel_path`.
#' @return Logical scalar.
#' @keywords internal
.st_same_artifact_location <- function(recorded, norm) {
  if (!is.character(recorded) || length(recorded) != 1L || is.na(recorded)) {
    return(FALSE)
  }
  if (identical(recorded, norm$logical_path)) {
    return(TRUE)
  }

  recorded <- tolower(gsub("\\", "/", recorded, fixed = TRUE))

  return(endsWith(recorded, paste0("/", tolower(norm$rel_path))))
}

# Root/state helpers -----------------------------------------------------------
#' Project root directory recorded by st_init() (internal)
#'
#' Return the absolute project root directory previously recorded by
#' `st_init()`. If not set, defaults to the current working directory.
#'
#' @return Character scalar absolute path to project root.
#' @keywords internal
.st_root_dir <- function(alias = NULL) {
  # Resolve project root via alias config; fall back to legacy state.
  cfg <- .st_alias_get(alias)
  if (!is.null(cfg)) {
    return(cfg$root)
  }
  st_state_get("root_dir", fs::path_abs("."))
}

#' Absolute state directory path (internal)
#'
#' Compute the absolute path to the package state directory. This is
#' constructed as `<root>/<state_dir>` where `root` is from
#' `st_init()` and `state_dir` is an option stored in the package state.
#'
#' @return Character scalar absolute path to the state directory.
#' @keywords internal
.st_state_dir_abs <- function(alias = NULL) {
  # Compute absolute state dir; alias only selects configuration.
  cfg <- .st_alias_get(alias)
  if (!is.null(cfg)) {
    return(cfg$stamp_path)
  }
  fs::path(.st_root_dir(), st_state_get("state_dir", ".stamp"))
}

#' Versions root directory (internal, deprecated)
#'
#' @description
#' **DEPRECATED**: This function returns the old centralized versions directory.
#' In the current architecture, versions are stored per-artifact in
#' `<artifact_folder>/versions/` rather than in a central location.
#'
#' For compatibility with old vignettes and examples, this still returns
#' `<root>/<state_dir>/versions`, but this location is no longer used
#' for storing new versions.
#'
#' @return Character scalar path to the (legacy) versions root directory.
#' @keywords internal
.st_versions_root <- function(alias = NULL) {
  .Deprecated(msg = "Versions are now stored per-artifact in <artifact_folder>/versions/")
  fs::path(.st_state_dir_abs(alias), "versions")
}

#' Version directory for an artifact (internal)
#'
#' Compute the version directory path for a file.
#' New structure: `<data_folder>/<rel_path>/versions/<version_id>`
#'
#' @param rel_path Relative path from alias root (includes filename).
#' @param version_id Version identifier (character).
#' @param alias Optional alias
#' @return Character scalar path to the version directory, or NA if version_id is NA/empty.
#' @keywords internal
.st_version_dir <- function(rel_path, version_id, alias = NULL) {
  if (is.na(version_id) || !length(version_id) || !nzchar(version_id)) {
    return(NA_character_)
  }

  # Get file storage directory in .st_data structure
  storage_dir <- .st_file_storage_dir(rel_path, alias = alias)

  # Version directory: <storage_dir>/versions/<version_id>
  fs::path(storage_dir, "versions", version_id)
}

# Catalog paths & IO -----------------------------------------------------------

#' Catalog file path (internal)
#'
#' Return the path to the on-disk catalog file under the package state
#' directory: `<root>/<state_dir>/catalog.qs2`
#'
#' @return Character scalar path to the catalog file.
#' @keywords internal
.st_catalog_path <- function(alias = NULL) {
  # Catalog remains centralized at alias root for efficient querying
  fs::path(.st_state_dir_abs(alias), "catalog.qs2")
}

#' Empty catalog template (internal)
#'
#' Create an empty catalog structure used when no catalog file exists on
#' disk. The structure contains `artifacts` and `versions` tables and will
#' use `data.table` if available, otherwise base `data.frame`.
#'
#' @return A list with elements `artifacts` and `versions` (data.frame or data.table).
#' @keywords internal
.st_catalog_empty <- function() {
  list(
    artifacts = data.table(
      artifact_id = character(),
      path = character(),
      format = character(),
      latest_version_id = character(),
      n_versions = integer()
    ),
    versions = data.table(
      version_id = character(),
      artifact_id = character(),
      content_hash = character(),
      code_hash = character(),
      size_bytes = numeric(),
      created_at = character(),
      sidecar_format = character(),
      save_number = integer()
    ),
    parents_index = data.table(
      parent_artifact_id = character(),
      parent_version_id = character(),
      child_artifact_id = character(),
      child_version_id = character()
    )
  )
}

#' Read catalog from disk (internal)
#'
#' Read the persisted catalog from the on-disk catalog file. If the file
#' does not exist, an empty catalog template is returned.
#'
#' @return A list with elements `artifacts` and `versions`.
#' @keywords internal
.st_catalog_read <- function(alias = NULL) {
  p <- .st_catalog_path(alias = alias)
  in_batch <- .st_batch_catalog(p)
  if (!is.null(in_batch)) {
    # A copy: callers change their catalog in place.
    in_batch$artifacts <- data.table::copy(in_batch$artifacts)
    in_batch$versions <- data.table::copy(in_batch$versions)
    return(in_batch)
  }
  .st_catalog_read_disk(p)
}

# Batch checks and the first execution record need the published versions.
.st_catalog_read_disk <- function(p, missing = .st_catalog_empty()) {
  if (.st_is_absent(p)) return(missing)
  cat <- .st_read_qs2(p)
  # Coerce to data.table invariant if loaded catalog used older data.frame layout
  if (!is.data.table(cat$artifacts)) {
    cat$artifacts <- as.data.table(cat$artifacts)
  }
  if (!is.data.table(cat$versions)) {
    cat$versions <- as.data.table(cat$versions)
  }
  if (is.null(cat$parents_index)) {
    cat$parents_index <- as.data.table(.st_catalog_empty()$parents_index)
  } else if (!is.data.table(cat$parents_index)) {
    cat$parents_index <- as.data.table(cat$parents_index)
  }
  cat
}

#' Write catalog to disk (internal)
#'
#' Persist the catalog list to disk using a QS2-backed format. The write
#' is performed atomically by writing to a temporary file in the same
#' directory and then moving it into place.
#'
#' @param cat Catalog list to persist (with `artifacts` and `versions`).
#' @param alias Store alias used when `path` is omitted.
#' @param path Catalog address captured at save time for a batch.
#' @return Invisible path to the catalog file.
#' @keywords internal
.st_catalog_write <- function(cat, alias = NULL, path = .st_catalog_path(alias)) {
  .st_write_atomic(cat, path, .st_write_qs2, overwrite = TRUE)
}

# Public API -------------------------------------------------------------------

#' List versions for an artifact path
#'
#' Return a table of recorded versions for the artifact identified by
#' `path` from the catalog. When `data.table` is available the result is a
#' `data.table`; otherwise a base `data.frame` is returned. The table contains
#' one row per recorded version, newest first.
#'
#' Stamp numbers saves separately for each file, so a clock that stops or
#' moves back does not change their order. Older versions of stamp saved
#' without numbers. For a file with such saves, rows added after the last
#' unnumbered row come first, in reverse save order. The rest follow in
#' descending order of `created_at`, then `version_id`.
#'
#' @inheritParams st_path
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return A `data.frame` or `data.table` with columns:
#'   \item{version_id}{Character version identifier.}
#'   \item{artifact_id}{Character artifact identifier (hashed).}
#'   \item{content_hash}{Character content hash for the version (may be NA).}
#'   \item{code_hash}{Character code hash for the version (may be NA).}
#'   \item{size_bytes}{Numeric size of the stored artifact in bytes.}
#'   \item{created_at}{Character ISO8601 timestamp when the version was recorded.}
#'   \item{sidecar_format}{Character sidecar format present: "json", "qs2", "both", or "none".}
#' An empty table is returned when no versions exist for the given path.
#' @examples
#' local({
#'   root <- tempfile("stamp-versions-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   st_save(1:3, "values.rds", verbose = FALSE)
#'   st_save(4:6, "values.rds", verbose = FALSE)
#'   versions <- st_versions("values.rds")
#'   versions[, c("version_id", "size_bytes", "created_at"), with = FALSE]
#' })
#' @export
st_versions <- function(path, alias = NULL) {
  .st_versions(path, alias)
}

.st_versions <- function(path, alias, catalog = NULL) {
  # Normalize to get logical_path for artifact_id computation
  # Don't auto-switch: we want to query the specified alias's catalog
  norm <- .st_normalize_user_path(
    path,
    alias = alias,
    must_exist = FALSE,
    auto_switch = FALSE
  )
  logical_path <- norm$logical_path
  versioning_alias <- norm$alias

  cat <- catalog %||% .st_catalog_read(alias = versioning_alias)
  aid <- .st_artifact_id(logical_path, alias = versioning_alias, catalog = cat)
  ver <- cat$versions

  required_cols <- c(
    "version_id",
    "artifact_id",
    "content_hash",
    "code_hash",
    "size_bytes",
    "created_at",
    "sidecar_format"
  )
  miss <- setdiff(required_cols, names(ver))
  if (length(miss)) {
    cli::cli_abort(
      c(
        "Catalog schema mismatch in versions table.",
        "x" = "Missing columns: {toString(miss)}"
      )
    )
  }

  # Subset first so coercion and sorting only modify the selected copy.
  out <- ver[which(ver$artifact_id == aid)]

  # created_at coercion (handle accidental list columns)
  if (is.list(out$created_at)) {
    out[,
      created_at := vapply(
        created_at,
        function(x) {
          if (is.null(x) || !length(x)) {
            return(NA_character_)
          }
          as.character(if (is.list(x) && length(x) == 1L) x[[1L]] else x)
        },
        character(1L)
      )
    ]
  } else {
    out[, created_at := as.character(created_at)]
  }

  # Drop corrupt rows
  bad <- .st_no_time(out$created_at)
  if (any(bad)) {
    dropped <- sum(bad)
    cli::cli_warn(c(
      "Dropped {dropped} corrupt version row{?s} with invalid created_at.",
      "i" = "Recreate versions if needed; catalog retained."
    ))
    out <- out[!bad]
  }
  if (nrow(out)) {
    out <- out[.st_newest_first(out)]
  }
  # Keep the save number internal, even for an empty result.
  if ("save_number" %in% names(out)) {
    set(out, j = "save_number", value = NULL)
  }
  out
}

# Return catalog row positions, newest first within each file. Older stamps
# append rows without numbers. Only saves after the last such row are known
# to be newer, so keep the time order through that row. Pruning it can make
# earlier save numbers count again. A corrupt row, without a time, is not a
# version to read: it goes last and does not affect the other rows.
.st_newest_first <- function(versions) {
  number <- versions[["save_number"]] %||% integer(nrow(versions))
  rows <- data.table(
    artifact_id = versions$artifact_id,
    position = seq_len(nrow(versions)),
    number = number,
    created_at = as.character(versions$created_at),
    version_id = versions$version_id
  )
  rows[, corrupt := .st_no_time(created_at)]
  if (anyNA(rows$number)) {
    rows[, number := {
      last_missing <- max(0L, which(is.na(number) & !corrupt))
      fifelse(seq_len(.N) > last_missing, number, 0L)
    }, by = artifact_id]
  }
  setorder(rows, artifact_id, corrupt, -number, -created_at, -version_id)
  return(rows$position)
}

# Versions without a time are corrupt catalog rows.
.st_no_time <- function(created_at) {
  is.na(created_at) | !nzchar(created_at)
}

#' Get the latest version_id for an artifact path
#' @inheritParams st_path
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return A character version ID, or `NA_character_` if no version is recorded.
#' @examples
#' local({
#'   root <- tempfile("stamp-latest-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   st_latest("values.rds")
#'   st_save(1:3, "values.rds", verbose = FALSE)
#'   st_latest("values.rds")
#' })
#' @export
st_latest <- function(path, alias = NULL) {
  .st_latest(path, alias)
}

.st_latest <- function(path, alias, catalog = NULL) {
  # Derive latest from the versions table ordering to avoid relying on
  # artifacts.latest_version_id, which may be stale if a prior write failed.
  vers <- .st_versions(path, alias, catalog)
  if (nrow(vers) == 0L) {
    return(NA_character_)
  }
  as.character(vers$version_id[[1L]])
}

#' Resolve version specification to a concrete version_id (internal)
#'
#' @param path artifact path
#' @param version NULL (latest), 0 (latest), negative integer (versions back),
#'   character (specific version ID),
#'   or "select"/"pick"/"choose" to show interactive menu
#' @return character version_id or NA_character_
#' @keywords internal
.st_resolve_version <- function(path, version = NULL, alias = NULL) {
  if (is.numeric(version) && (
    length(version) != 1L || is.na(version) ||
      !is.finite(version) || version != trunc(version)
  )) {
    cli::cli_abort("Invalid numeric version specification: must be a single finite integer")
  }
  # NULL or 0 -> latest
  if (is.null(version) || (is.numeric(version) && version == 0)) {
    return(st_latest(path, alias = alias))
  }

  # Positive integers are not allowed
  if (is.numeric(version) && length(version) == 1L && version > 0) {
    cli::cli_abort(c(
      "x" = "Positive version numbers are not allowed.",
      "i" = "Use 0 for the latest committed snapshot, or negative integers for relative versions."
    ))
  }

  # Negative integers: relative to latest
  if (is.numeric(version)) {
    if (length(version) != 1L || is.na(version)) {
      cli::cli_abort(
        "Invalid numeric version specification: must be a single non-NA value"
      )
    }
    if (version < 0) {
      vers <- st_versions(path, alias = alias)
      if (nrow(vers) == 0L) {
        cli::cli_abort("No versions found for {.file {path}}")
      }

      # st_versions() lists the newest save first.
      idx <- abs(version) + 1
      if (idx > nrow(vers)) {
        cli::cli_abort(c(
          "x" = "Version index {version} goes beyond available versions.",
          "i" = "Only {nrow(vers)} version{?s} available for {.file {path}}"
        ))
      }

      return(as.character(vers$version_id[idx]))
    }
    # If numeric and non-negative (handled earlier for >0 and 0), treat as invalid
    cli::cli_abort("Invalid numeric version specification: {.val {version}}")
  }

  # Character: check for interactive menu request or specific version ID
  if (is.character(version)) {
    if (length(version) != 1L || is.na(version)) {
      cli::cli_abort(
        "Invalid character version specification: must be a single non-NA value"
      )
    }
    vers <- st_versions(path, alias = alias)
    if (nrow(vers) == 0L) {
      cli::cli_abort("No versions found for {.file {path}}")
    }

    # Interactive menu on explicit request
    if (tolower(version) %in% c("select", "pick", "choose")) {
      return(.st_prompt_select_version(path, alias = alias))
    }

    # Specific version ID
    if (!version %in% vers$version_id) {
      cli::cli_abort(c(
        "x" = "Version {.val {version}} not found for {.file {path}}",
        "i" = "Use {.fn st_versions} to see available versions or 'select' for a menu."
      ))
    }

    return(as.character(version))
  }

  cli::cli_abort("Invalid version specification: {.val {version}}")
}

# Internal: interactive version picker (explicit opt-in only)
.st_prompt_select_version <- function(path, alias = NULL) {
  vers <- st_versions(path, alias = alias)
  if (nrow(vers) == 0L) {
    cli::cli_abort("No versions found for {.file {path}}")
  }
  if (!interactive()) {
    cli::cli_abort(c(
      "x" = "Interactive selection is not supported (not interactive).",
      "i" = "Pass a specific version id (character) or a negative integer for relative selection (e.g., -1)."
    ))
  }

  # Build menu labels: created_at, size_bytes, version_id
  labels <- vapply(
    seq_len(nrow(vers)),
    function(i) {
      ts <- as.character(vers$created_at[[i]])
      sz <- vers$size_bytes[[i]] %||% NA_real_
      id <- as.character(vers$version_id[[i]])
      paste0(
        "[",
        i,
        "] ",
        ts,
        "  ",
        format(sz, digits = 4, big.mark = ","),
        " bytes  ",
        id
      )
    },
    character(1L)
  )

  choice <- utils::menu(labels, title = sprintf("Select version for %s", path))
  if (choice < 1L || choice > nrow(vers)) {
    cli::cli_abort("No selection made.")
  }
  as.character(vers$version_id[[choice]])
}


#' Load a specific version of an artifact
#'
#' Load a previously committed snapshot for an artifact identified by
#' `path` and `version_id`. The artifact file for the requested version is
#' read from the version snapshot directory using the format-specific
#' read handler registered in the package. This is useful for inspecting or
#' restoring historical versions of artifacts.
#'
#' The function will abort if the requested version snapshot does not
#' exist or if there is no registered format handler for the artifact's
#' format. When available, snapshot sidecar metadata selects the reader
#' independently of the current default format. With
#' `st_opts(verify_on_load = TRUE)`, recorded file and content hashes are
#' checked and mismatches warn when `verbose = TRUE`. This does not apply
#' the live loader's mutable PK/schema/domain annotations. If no readable
#' metadata identifies a modern snapshot, unavailable or unreadable metadata
#' permits data recovery using the path extension or default format. This does
#' not certify execution proof or repair historical metadata; exact pinned
#' metadata and execution-proof readers still fail closed on damaged proof.
#' Any readable modern marker requires strict exact snapshot metadata validation.
#' Live metadata updates from [st_add_pk()] do not modify previously committed
#' snapshots.
#'
#' @param path Character path to the artifact (same value used with `st_save`/`st_load`).
#' @param version_id Character version identifier (as returned by `st_save` or present in the catalog).
#' @param ... Additional arguments forwarded to the format's read function (e.g. `read` options).
#' @param verbose Logical; if TRUE (default), print informational messages.
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return The object produced by the format-specific read handler (typically an R object loaded from disk).
#' @details Native RDS/QS2 snapshots use only their own recorded original
#'   data.table key descriptor. No key is inferred from live metadata, PKs or
#'   sorted rows. Invalid or row-order-inconsistent descriptors abort without
#'   reordering the returned data; legacy snapshots without descriptors retain
#'   their previous behavior.
#' @examples
#' local({
#'   root <- tempfile("stamp-load-version-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   first <- st_save(1:3, "values.rds", verbose = FALSE)
#'   st_save(4:6, "values.rds", verbose = FALSE)
#'   st_load_version("values.rds", first$version_id, verbose = FALSE)
#' })
#' @export
st_load_version <- function(
  path,
  version_id,
  verbose = TRUE,
  ...,
  alias = NULL
) {
  # Normalize path to get rel_path for version operations
  norm <- .st_normalize_user_path(path, alias = alias, must_exist = FALSE)
  rel_path <- norm$rel_path
  versioning_alias <- norm$alias

  vdir <- .st_version_dir(rel_path, version_id, alias = versioning_alias)
  art <- fs::path(vdir, "artifact")
  if (!fs::file_exists(art)) {
    cli::cli_abort(
      "Version {.field {version_id}} not found for {.field {path}}."
    )
  }

  # Inspect both copies so an unreadable/legacy preferred copy cannot hide a
  # readable modern marker. Raw data recovery is not proof certification.
  meta_json <- fs::path(vdir, "sidecar.json")
  meta_qs2 <- fs::path(vdir, "sidecar.qs2")
  json <- tryCatch({
    if (fs::file_exists(meta_json)) {
      jsonlite::read_json(meta_json, simplifyVector = TRUE)
    } else NULL
  }, error = function(e) NULL)
  qs <- tryCatch({
    if (fs::file_exists(meta_qs2)) .st_read_qs2(meta_qs2) else NULL
  }, error = function(e) NULL)
  if (!is.list(json)) json <- NULL
  if (!is.list(qs)) qs <- NULL
  if (.st_sidecar_is_modern(json) || .st_sidecar_is_modern(qs)) {
    meta <- st_read_sidecar(rel_path, alias = versioning_alias,
      version_id = version_id)
  } else {
    meta <- json %||% qs
  }
  fmt <- meta$format
  if (is.null(fmt)) {
    if (.st_sidecar_is_modern(meta)) {
      cli::cli_abort("Modern snapshot is missing its physical format.")
    }
    fmt <- .st_guess_format(path) %||% st_opts("default_format", .get = TRUE)
  }
  if (!is.character(fmt) || length(fmt) != 1L || is.na(fmt) || !nzchar(fmt)) {
    cli::cli_abort("Invalid saved physical format for version load.")
  }
  h <- rlang::env_get(.st_formats_env, fmt, default = NULL)
  if (is.null(h)) {
    cli::cli_abort("Unknown format {.field {fmt}} for version load.")
  }

  if (isTRUE(st_opts("verify_on_load", .get = TRUE)) &&
      is.character(meta$file_hash) && length(meta$file_hash) == 1L &&
      !is.na(meta$file_hash) && nzchar(meta$file_hash)) {
    now <- tryCatch(st_hash_file(art), error = function(e) NA_character_)
    if (!is.na(now) && !identical(now, meta$file_hash) && isTRUE(verbose)) {
      cli::cli_warn("File hash mismatch for historical version {.field {version_id}} (sidecar vs disk).")
    }
  }

  # Read the artifact with the registered reader
  res <- h$read(art, verbose = verbose, ...)

  if (isTRUE(st_opts("verify_on_load", .get = TRUE)) &&
      is.character(meta$content_hash) && length(meta$content_hash) == 1L &&
      !is.na(meta$content_hash) && nzchar(meta$content_hash)) {
    now <- tryCatch(st_hash_obj(res), error = function(e) NA_character_)
    if (!is.na(now) && !identical(now, meta$content_hash) && isTRUE(verbose)) {
      cli::cli_warn("Loaded object hash mismatch for historical version {.field {version_id}} (content hash differs from sidecar).")
    }
  }

  # Restore original object attributes (data.table class, row.names, etc.)
  res <- .st_restore_sanitized_object(res)
  res <- .st_restore_data_table_key(res, meta, fmt)

  if (isTRUE(verbose)) {
    cli::cli_inform(c(
      "v" = "Loaded \u2190 {.field {path}} @ {.field {version_id}} [{.field {fmt}}]"
    ))
  }
  res
}

#' Show immediate or recursive parents for an artifact
#' @param path Artifact path (child)
#' @param depth Integer depth >= 1. Use Inf to walk recursively.
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return A data.frame with columns `level`, `child_path`, `child_version`,
#'   `parent_path` and `parent_version`. It is empty if no parents are recorded.
#' @examples
#' local({
#'   root <- tempfile("stamp-lineage-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   parent <- st_save(1:3, "input.rds", verbose = FALSE)
#'   st_save(6L, "total.rds", verbose = FALSE,
#'           parents = list(list(path = parent$path,
#'                               version_id = parent$version_id)))
#'   st_lineage("total.rds")
#' })
#' @export
st_lineage <- function(path, depth = 1L, alias = NULL) {
  stopifnot(is.numeric(depth), depth >= 1)
  norm <- .st_normalize_user_path(
    path, alias = alias, must_exist = FALSE, auto_switch = FALSE
  )
  path <- norm$logical_path
  alias <- norm$alias
  visited <- list()
  rows <- list()

  walk <- function(child_path, child_vid, level) {
    if (level > depth) {
      return(invisible(NULL))
    }

    # Convert child_path to rel_path for version operations
    child_norm <- .st_normalize_user_path(
      child_path, must_exist = FALSE, auto_switch = FALSE
    )
    child_rel_path <- child_norm$rel_path
    vdir <- .st_version_dir(child_rel_path, child_vid,
                           alias = child_norm$alias)
    # Prefer committed parents.json in the version snapshot. If not present
    # and we're at the first level, fall back to the artifact sidecar parents
    # for convenience. Recursive walking beyond level 1 will only use
    # snapshot-backed parents to preserve reproducible lineage traversal.
    parents <- .st_version_read_parents(vdir)
    if (!length(parents) && level == 1L) {
      sc <- tryCatch(
        st_read_sidecar(child_rel_path, alias = child_norm$alias),
        error = function(e) NULL
      )
      if (is.list(sc) && length(sc$parents)) {
        parents <- .st_parents_normalize(sc$parents)
      }
    }

    if (!length(parents)) {
      return(invisible(NULL))
    }
    for (p in parents) {
      rows[[length(rows) + 1L]] <<- data.frame(
        level = level,
        child_path = .st_norm_path(child_path),
        child_version = child_vid,
        parent_path = .st_norm_path(p$path),
        parent_version = p$version_id,
        stringsAsFactors = FALSE
      )
      key <- paste(.st_norm_path(p$path), p$version_id, sep = "@")
      if (!isTRUE(visited[[key]])) {
        visited[[key]] <<- TRUE
        walk(p$path, p$version_id, level + 1L)
      }
    }
  }

  vid <- st_latest(path, alias = alias)
  if (is.na(vid)) {
    return(data.frame(
      level = integer(),
      child_path = character(),
      child_version = character(),
      parent_path = character(),
      parent_version = character(),
      stringsAsFactors = FALSE
    ))
  }

  visited[[paste(.st_norm_path(path), vid, sep = "@")]] <- TRUE
  walk(path, vid, 1L)
  if (!length(rows)) {
    return(data.frame(
      level = integer(),
      child_path = character(),
      child_version = character(),
      parent_path = character(),
      parent_version = character(),
      stringsAsFactors = FALSE
    ))
  }
  out <- do.call(rbind, rows)
  out[order(out$level), , drop = FALSE]
}


# ---- Catalog update & version commit helpers ---------------------------------

#' Construct a compact version id (internal)
#' @noRd
.st_version_id <- function(
  created_at,
  content_hash = NA_character_,
  code_hash = NA_character_
) {
  # Remove dashes, colons, and periods to create compact timestamp
  # E.g., "2025-10-30T15:42:07.123456Z" -> "20251030T154207123456Z"
  ts <- gsub("[-:.]", "", created_at, fixed = FALSE)
  ts <- gsub("Z$", "Z", ts)
  h <- if (!is.na(content_hash) && nzchar(content_hash)) {
    content_hash
  } else if (!is.na(code_hash) && nzchar(code_hash)) {
    code_hash
  } else {
    ""
  }
  if (nzchar(h)) sprintf("%s-%s", ts, substr(h, 1L, 8L)) else ts
}

#' Which sidecar formats exist for a path (internal)
#' @noRd
.st_sidecar_present <- function(rel_path, alias = NULL) {
  scj <- .st_sidecar_path(rel_path, "json", alias = alias)
  scq <- .st_sidecar_path(rel_path, "qs2", alias = alias)
  has_j <- fs::file_exists(scj)
  has_q <- fs::file_exists(scq)
  if (has_j && has_q) {
    return("both")
  }
  if (has_j) {
    return("json")
  }
  if (has_q) {
    return("qs2")
  }
  "none"
}

#' Commit artifact and sidecars into a version snapshot (internal)
#'
#' Copy all selected sidecars and write the parents snapshot before giving
#' the complete data file its final name in the version directory.
#'
#' @param rel_path Relative path from alias root (includes filename).
#' @param version_id Version identifier for the snapshot.
#' @param parents Optional list of parent descriptors to write into parents.json.
#' @param alias Optional alias.
#' @param formats Sidecar format and extensions selected for this save.
#' @param size_bytes Size recorded for the data file: the copy must have it.
#' @return Invisibly returns the version directory path.
#' @keywords internal
.st_version_commit_files <- function(
  rel_path,
  version_id,
  parents = NULL,
  alias = NULL,
  formats = .st_sidecar_formats(),
  size_bytes = file.size(.st_artifact_path(rel_path, alias = alias))
) {
  # Compute version directory using rel_path
  vdir <- .st_version_dir(rel_path, version_id, alias = alias)
  if (dir.exists(vdir)) {
    cli::cli_abort("Version snapshot {.field {version_id}} already exists; snapshots are immutable.")
  }
  # A folder left by a crash is never reused (see .st_catalog_new_entry()).
  .st_dir_create(dirname(vdir))
  .st_dir_create(vdir)
  complete <- FALSE
  on.exit(if (!complete) unlink(vdir, recursive = TRUE), add = TRUE)

  for (ext in formats$extensions) {
    from <- .st_sidecar_path(rel_path, ext, alias = alias)
    .st_copy_file(from, fs::path(vdir, paste0("sidecar.", ext)))
  }
  .st_version_write_parents(vdir, parents)

  # Readers with an exact version ID can bypass the catalog.
  temporary <- fs::path(vdir, "artifact.tmp")
  .st_copy_file(
    .st_artifact_path(rel_path, alias = alias), temporary, size = size_bytes
  )
  fs::file_move(temporary, fs::path(vdir, "artifact"))
  complete <- TRUE

  invisible(vdir)
}

.st_version_dir_latest <- function(rel_path, alias = NULL) {
  vid <- st_latest(rel_path, alias = alias)
  # vid may be NA or empty; guard accordingly
  if (is.null(vid) || is.na(vid) || !nzchar(as.character(vid))) {
    return(NA_character_)
  }
  vdir <- .st_version_dir(rel_path, as.character(vid), alias = alias)
  if (is.na(vdir) || !nzchar(vdir)) {
    return(NA_character_)
  }
  if (fs::dir_exists(vdir)) vdir else NA_character_
}


#' Upsert artifact row in catalog (internal)
#' @noRd
.st_catalog_upsert_artifact <- function(
  cat,
  artifact_id,
  path,
  format,
  latest_version_id
) {
  a <- cat$artifacts
  # Use base indexing to avoid data.table NSE shadowing of argument names
  idx <- which(as.character(a$artifact_id) == as.character(artifact_id))
  if (!length(idx)) {
    a <- rbindlist(
      list(
        a,
        data.table(
          artifact_id = as.character(artifact_id),
          path = as.character(path),
          format = as.character(format),
          latest_version_id = as.character(latest_version_id),
          n_versions = 1L
        )
      ),
      use.names = TRUE,
      fill = TRUE
    )
  } else {
    # Capture argument in a local variable to avoid data.table NSE shadowing
    # the function argument with the same-named column on the RHS of :=.
    new_vid <- as.character(latest_version_id)
    new_format <- as.character(format)
    a[
      idx,
      `:=`(
        format = new_format,
        latest_version_id = new_vid,
        n_versions = as.integer(n_versions) + 1L
      )
    ]
  }
  cat$artifacts <- a
  cat
}

#' Append a version row to the catalog (internal)
#' @noRd
.st_catalog_append_version <- function(cat, row) {
  v <- cat$versions
  v <- rbindlist(list(v, as.data.table(row)), use.names = TRUE, fill = TRUE)
  cat$versions <- v
  cat
}

#' Record a new version in the catalog (internal)
#'
#' Adds a new version row to the catalog for the given artifact, updating the artifact's
#' latest version id and incrementing its version count. Uses a catalog-level lock to
#' serialize concurrent updates. Returns the computed version id.
#'
#' @param artifact_path Character path to the artifact file.
#' @param format Character format name (e.g. "rds", "qs2").
#' @param size_bytes Numeric size of the artifact in bytes.
#' @param content_hash Character content hash of the artifact.
#' @param code_hash Character code hash (if available).
#' @param created_at Character ISO8601 timestamp of creation.
#' @param sidecar_format Character sidecar format present ("json", "qs2", "both", "none").
#' @param commit_files Optional function called with the allocated version ID
#'   under the catalog lock, before publishing the catalog entry.
#' @return Character collision-safe version identifier.
#' @noRd
.st_catalog_record_version <- function(
  artifact_path,
  format,
  size_bytes,
  content_hash,
  code_hash,
  created_at,
  sidecar_format,
  alias = NULL,
  parents = NULL,
  commit_files = NULL
) {
  catalog_path <- .st_catalog_path(alias = alias)
  new_entry <- function(cat) {
    .st_catalog_new_entry(
      cat,
      artifact_path = artifact_path,
      format = format,
      size_bytes = size_bytes,
      content_hash = content_hash,
      code_hash = code_hash,
      created_at = created_at,
      sidecar_format = sidecar_format,
      alias = alias,
      parents = parents
    )
  }

  # In a batch versions are published only when the batch is finished.
  if (!is.null(.st_batch_catalog(catalog_path))) {
    entry <- new_entry(.st_catalog_read(alias = alias))
    if (!is.null(commit_files)) commit_files(entry$version$version_id)
    .st_batch_note(entry, catalog_path)
    return(entry$version$version_id)
  }

  lock_path <- fs::path(fs::path_dir(catalog_path), "catalog.lock")
  vid <- NULL

  .st_with_lock(lock_path, {
    cat <- .st_catalog_read(alias = alias)
    entry <- new_entry(cat)
    vid <- entry$version$version_id

    # Allocate the immutable ID under this lock, but publish its snapshot
    # before the catalog pointer. Failed snapshot writes must not be indexed.
    if (!is.null(commit_files)) commit_files(vid)
    .st_catalog_write(.st_catalog_add_entry(cat, entry), alias = alias)
  })

  vid
}

# What the catalog must say about one new version: the artifact, its version
# row and its parents. Allocate the identifier and save number together
# from the versions already recorded for this artifact.
.st_catalog_new_entry <- function(
  cat,
  artifact_path,
  format,
  size_bytes,
  content_hash,
  code_hash,
  created_at,
  sidecar_format,
  alias,
  parents
) {
  aid <- .st_artifact_id(artifact_path, alias = alias, catalog = cat)
  base_vid <- secretbase::siphash13(
    paste(
      aid,
      content_hash %||% "",
      code_hash %||% "",
      created_at %||% "",
      sep = "|"
    )
  )

  # Equal-content semantic versions may share the clock's timestamp.
  vid <- base_vid
  suffix <- 1L
  rel_path <- as.character(fs::path_rel(
    artifact_path, start = .st_normalize_path(.st_root_dir(alias = alias))
  ))
  while (vid %in% cat$versions$version_id ||
         dir.exists(.st_version_dir(rel_path, vid, alias = alias))) {
    suffix <- suffix + 1L
    vid <- paste0(base_vid, sprintf("-%010d", suffix))
  }

  known <- cat$versions[["save_number"]][cat$versions$artifact_id == aid]

  parent_rows <- lapply(.st_parents_normalize(parents), function(p) {
    data.table(
      # The same identifier as for the child. A parent outside this alias
      # root keeps the absolute-path identifier.
      parent_artifact_id = .st_artifact_id(
        p$path, alias = alias, catalog = cat
      ),
      parent_version_id = as.character(p$version_id),
      child_artifact_id = aid,
      child_version_id = vid
    )
  })

  list(
    alias = alias %||% "default",
    artifact_id = aid,
    path = artifact_path,
    format = format,
    version = data.table(
      version_id = vid,
      artifact_id = aid,
      content_hash = content_hash %||% NA_character_,
      code_hash = code_hash %||% NA_character_,
      size_bytes = as.numeric(size_bytes),
      created_at = as.character(created_at),
      sidecar_format = sidecar_format,
      save_number = max(0L, known, na.rm = TRUE) + 1L
    ),
    parents = rbindlist(parent_rows, use.names = TRUE, fill = TRUE)
  )
}

# The catalog with one more version.
.st_catalog_add_entry <- function(cat, entry) {
  cat <- .st_catalog_upsert_artifact(
    cat,
    artifact_id = entry$artifact_id,
    path = entry$path,
    format = entry$format,
    latest_version_id = entry$version$version_id
  )
  cat <- .st_catalog_append_version(cat, entry$version)
  if (nrow(entry$parents)) {
    cat$parents_index <- rbindlist(
      list(cat$parents_index, entry$parents),
      use.names = TRUE,
      fill = TRUE
    )
  }
  cat
}


# Return the latest version row (or NULL) for an artifact path
# (Removed unused `.st_catalog_latest_version_row()` helper; left here as
# plain comments to avoid generating orphaned Rd documentation.)

# --- Provenance snapshot files inside each version dir ------------------------

# parents is a list of parent descriptors:
#   list(list(path = "<abs-or-rel>", version_id = "<id>"), ...)
# We'll store it as JSON for readability + diffs.

#' Write parents metadata for a version (internal)
#'
#' Persist the list of parent descriptors for a version as JSON inside the
#' version directory. The function performs an atomic write to avoid
#' partial files on disk.
#'
#' @param version_dir Path to the version directory where parents.json will be written.
#' @param parents List of parent descriptors (each a list with `path` and `version_id`).
#' @return Invisibly `NULL`.
#' @keywords internal
.st_version_write_parents <- function(version_dir, parents) {
  if (is.null(parents) || !length(parents)) {
    return(invisible(NULL))
  }
  .st_dir_create(version_dir)
  pfile <- fs::path(version_dir, "parents.json")
  tmp <- fs::file_temp(
    tmp_dir = fs::path_dir(pfile),
    pattern = fs::path_file(pfile)
  )
  on.exit(unlink(tmp), add = TRUE)
  jsonlite::write_json(
    parents,
    tmp,
    auto_unbox = TRUE,
    pretty = TRUE,
    digits = NA
  )
  fs::file_move(tmp, pfile)
  invisible(NULL)
}

#' Read parents metadata for a version (internal)
#'
#' Read and return the parents metadata stored in `parents.json` inside the
#' given `version_dir`. If no parents file exists an empty list is returned.
#'
#' @param version_dir Path to the version directory.
#' @return List of parent descriptors, or an empty list.
#' @keywords internal
.st_version_read_parents <- function(version_dir) {
  if (is.na(version_dir) || !nzchar(version_dir)) {
    return(list())
  }
  pfile <- fs::path(version_dir, "parents.json")
  if (!fs::file_exists(pfile)) {
    return(list())
  }
  obj <- tryCatch(
    jsonlite::read_json(pfile, simplifyVector = FALSE),
    error = function(e) {
      cli::cli_warn(
        "Could not parse parents.json at {.field {pfile}}: {conditionMessage(e)}"
      )
      NULL
    }
  )
  if (is.null(obj)) {
    return(list())
  }
  .st_parents_normalize(obj)
}


# Normalize "parents" into list(list(path=..., version_id=...))
.st_parents_normalize <- function(parents) {
  if (is.null(parents) || !length(parents)) {
    return(list())
  }

  # Case: data.frame with columns path, version_id
  if (is.data.frame(parents)) {
    if (!all(c("path", "version_id") %in% names(parents))) {
      return(list())
    }
    return(lapply(seq_len(nrow(parents)), function(i) {
      as.list(parents[i, , drop = FALSE])
    }))
  }

  # Case: singleton object with fields
  if (
    is.list(parents) && !is.null(parents$path) && !is.null(parents$version_id)
  ) {
    return(list(list(path = parents$path, version_id = parents$version_id)))
  }

  # Case: list-of-lists already
  if (is.list(parents) && length(parents) && is.list(parents[[1]])) {
    # Be defensive: keep only entries that have both fields
    keep <- vapply(
      parents,
      function(z) is.list(z) && !is.null(z$path) && !is.null(z$version_id),
      logical(1)
    )
    return(parents[keep])
  }

  list()
}


# ---- Reverse lineage (children) ----------------------------------------------

# Map artifact_id -> current canonical path (from catalog)
.st_artifact_path_from_id <- function(aid, cat = NULL) {
  if (is.null(cat)) {
    cat <- .st_catalog_read()
  }
  i <- which(cat$artifacts$artifact_id == aid)
  if (!length(i)) {
    return(NA_character_)
  }
  as.character(cat$artifacts$path[[i[1L]]])
}

#' Normalize parents structure (internal)
#'
#' Ensure the `parents` object has the canonical shape: a list of lists
#' each containing `path` and `version_id`. Accepts data.frames, singleton
#' lists, or list-of-lists.
#'
#' @param parents Object representing parents (data.frame, list, etc.)
#' @return A list of parent descriptors (each a list with `path` and `version_id`).
#' @keywords internal
.st_parents_normalize <- .st_parents_normalize

# Return immediate children (artifacts that list `path` as a parent)
# If `version_id` is provided, match only that parent version.
# Otherwise, accept any version of `path` appearing as a parent.
# Result columns: child_path, child_version, parent_path, parent_version
.st_children_once <- function(path, version_id = NULL, alias = NULL) {
  cat <- .st_catalog_read(alias)
  # Prefer parents_index when available; fall back to scanning if empty
  # Old indices can contain case-sensitive parent IDs that do not resolve to
  # canonical artifact IDs on Windows. Read their snapshots, without rewriting
  # persisted identities, rather than returning an incomplete indexed result.
  index_resolves <- all(cat$parents_index$parent_artifact_id %in%
                          cat$artifacts$artifact_id)
  if (NROW(cat$parents_index) > 0L && index_resolves) {
    pai <- .st_artifact_id(path, alias = alias, catalog = cat)
    idx <- if (!is.null(version_id) && nzchar(version_id)) {
      cat$parents_index[
        parent_artifact_id == pai &
          parent_version_id == as.character(version_id)
      ]
    } else {
      cat$parents_index[parent_artifact_id == pai]
    }
    if (NROW(idx) == 0L) {
      return(data.frame(
        child_path = character(),
        child_version = character(),
        parent_path = character(),
        parent_version = character(),
        stringsAsFactors = FALSE
      ))
    }
    rows <- lapply(seq_len(NROW(idx)), function(i) {
      c_aid <- idx$child_artifact_id[[i]]
      c_vid <- idx$child_version_id[[i]]
      cpth <- .st_artifact_path_from_id(c_aid, cat = cat)
      # cpth is already the absolute logical path from the artifact record
      data.frame(
        child_path = cpth,
        child_version = as.character(c_vid),
        # Same form as the snapshot scan below, so both routes agree (on
        # Windows the normalized path is in lower case).
        parent_path = .st_normalize_path(.st_norm_path(path)),
        parent_version = as.character(idx$parent_version_id[[i]]),
        stringsAsFactors = FALSE
      )
    })
    return(do.call(rbind, rows))
  }

  # Fallback: scan committed parents.json files (legacy behavior)
  if (NROW(cat$versions) == 0L) {
    return(data.frame(
      child_path = character(),
      child_version = character(),
      parent_path = character(),
      parent_version = character(),
      stringsAsFactors = FALSE
    ))
  }
  target_path_abs <- .st_normalize_path(.st_norm_path(path))

  rows <- list()
  for (k in seq_len(NROW(cat$versions))) {
    vrow <- cat$versions[k]
    aid <- vrow$artifact_id[[1L]]
    cvid <- vrow$version_id[[1L]]
    cpth <- .st_artifact_path_from_id(aid, cat = cat)
    if (is.na(cpth) || !nzchar(cpth)) {
      next
    }

    # Convert cpth (logical path) to rel_path for version operations
    root <- .st_root_dir(alias = alias)
    c_rel_path <- as.character(fs::path_rel(
      .st_normalize_path(cpth), start = .st_normalize_path(root)
    ))

    vdir <- .st_version_dir(c_rel_path, cvid, alias = alias)
    parents <- .st_version_read_parents(vdir)
    if (!length(parents)) {
      next
    }
    for (p in parents) {
      p_path_abs <- .st_normalize_path(.st_norm_path(p$path))
      if (!identical(p_path_abs, target_path_abs)) {
        next
      }
      if (!is.null(version_id) && nzchar(version_id)) {
        if (!identical(as.character(p$version_id), as.character(version_id))) {
          next
        }
      }
      rows[[length(rows) + 1L]] <- data.frame(
        child_path = cpth,
        child_version = cvid,
        parent_path = p_path_abs,
        parent_version = as.character(p$version_id),
        stringsAsFactors = FALSE
      )
    }
  }
  if (!length(rows)) {
    return(data.frame(
      child_path = character(),
      child_version = character(),
      parent_path = character(),
      parent_version = character(),
      stringsAsFactors = FALSE
    ))
  }
  do.call(rbind, rows)
}

#' List children (reverse lineage) of an artifact (internal helper)
#'
#' Internal helper that finds immediate children that list `path` as a parent
#' in their committed parents.json snapshots. Returned columns: child_path,
#' child_version, parent_path, parent_version.
#'
#' @param path Character path to the parent artifact.
#' @param version_id Optional version id to match; if provided, only children
#'   listing that exact parent version are returned.
#' @return A data.frame of matching children (may be empty).
#' @keywords internal
.st_children_once <- .st_children_once

#' List children (reverse lineage) of an artifact
#'
#' Finds artifacts that depend on \code{path} (i.e., that record it in their
#' \code{parents.json} snapshots). If \code{version_id} is given, matches only
#' that specific parent version; otherwise, any parent version of \code{path}.
#'
#' @param path Character path to the parent artifact.
#' @param version_id Optional version id of \code{path} to match. Default: any.
#' @param depth Integer depth >= 1. Use \code{Inf} to recurse fully.
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return \code{data.frame} with columns:
#'   \code{level}, \code{child_path}, \code{child_version},
#'   \code{parent_path}, \code{parent_version}.
#' @examples
#' local({
#'   root <- tempfile("stamp-children-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   parent <- st_save(1:3, "input.rds", verbose = FALSE)
#'   st_save(6L, "total.rds", verbose = FALSE,
#'           parents = list(list(path = parent$path,
#'                               version_id = parent$version_id)))
#'   st_children("input.rds", version_id = parent$version_id)
#' })
#' @export
st_children <- function(path, version_id = NULL, depth = 1L, alias = NULL) {
  stopifnot(is.numeric(depth), depth >= 1)
  norm <- .st_normalize_user_path(
    path, alias = alias, must_exist = FALSE, auto_switch = FALSE
  )
  target_path_abs <- norm$logical_path
  alias <- norm$alias

  out_rows <- list()
  seen <- new.env(parent = emptyenv()) # to avoid cycles
  expanded <- new.env(parent = emptyenv())

  add_rows <- function(df, level) {
    if (!NROW(df)) {
      return()
    }
    df$level <- level
    # de-dup at row level (child_path@child_version)
    for (i in seq_len(NROW(df))) {
      key <- paste(df$child_path[[i]], df$child_version[[i]], sep = "@")
      if (!isTRUE(rlang::env_has(seen, key))) {
        rlang::env_poke(seen, key, TRUE)
        out_rows[[length(out_rows) + 1L]] <<- df[i, , drop = FALSE]
      }
    }
  }

  recurse <- function(p_path_abs, p_vid, level) {
    if (level > depth) {
      return(invisible(NULL))
    }
    key <- paste(p_path_abs, p_vid %||% "*", sep = "@")
    if (exists(key, envir = expanded, inherits = FALSE) &&
        get(key, envir = expanded, inherits = FALSE) <= level) {
      return(invisible(NULL))
    }
    assign(key, level, envir = expanded)
    kids <- .st_children_once(p_path_abs, version_id = p_vid, alias = alias)
    if (!NROW(kids)) {
      return(invisible(NULL))
    }
    add_rows(kids, level)
    if (is.infinite(depth) || level < depth) {
      # Recurse from each child as the new parent (by its latest version)
      for (i in seq_len(NROW(kids))) {
        cp <- kids$child_path[[i]]
        cv <- st_latest(cp, alias = alias) # recurse from current latest of the child
        if (is.na(cv) || !nzchar(cv)) {
          next
        }
        recurse(.st_norm_path(cp), cv, level + 1L)
      }
    }
  }

  # If version_id not provided, accept any parent version at level 1
  recurse(target_path_abs, version_id %||% NULL, 1L)

  if (!length(out_rows)) {
    return(data.frame(
      level = integer(),
      child_path = character(),
      child_version = character(),
      parent_path = character(),
      parent_version = character(),
      stringsAsFactors = FALSE
    ))
  }
  out <- do.call(rbind, out_rows)
  out[order(out$level), , drop = FALSE]
}

# Is a child stale because one (or more) of its parents advanced?
# Looks only at committed parents.json of the child's latest snapshot.
# If no parents are recorded, returns FALSE (nothing to compare).
#' Inspect parent staleness or requested artifact currentness
#'
#' With no request, inspect committed parents.json for the latest snapshot and
#' determine whether any parent advanced. With a complete request, validate
#' durable proof, prerequisites and failure precedence without executing work.
#'
#' @param path Character path to the artifact to inspect.
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @param request Optional complete calculation request. NULL preserves legacy
#'   parent-only inspection. A verified matching success returns FALSE; eligible
#'   work returns TRUE; blocked proof raises `stamp_blocked_request` with
#'   `decision = "blocked"` and a precise `reason`. See [st_plan_rebuild()] for
#'   the request schema. This function neither invokes builders nor writes state.
#' @return Logical scalar. With no request, `TRUE` if any parent advanced,
#'   otherwise `FALSE`. Request-aware calls never report blocked work as current.
#' @examples
#' local({
#'   root <- tempfile("stamp-stale-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   parent <- st_save(1:3, "input.rds", verbose = FALSE)
#'   st_save(6L, "total.rds", verbose = FALSE,
#'           parents = list(list(path = parent$path,
#'                               version_id = parent$version_id)))
#'   st_is_stale("total.rds")
#'   st_save(4:6, "input.rds", verbose = FALSE)
#'   st_is_stale("total.rds")
#' })
#' @export
st_is_stale <- function(path, alias = NULL, request = NULL) {
  if (!is.null(request)) {
    norm <- .st_normalize_user_path(path, alias = alias,
      must_exist = FALSE, verbose = FALSE)
    requested <- .st_request_normalize(request, norm$alias)
    if (!identical(requested$path,
        .st_execution_path(path, norm$alias)$logical_path)) {
      .st_request_abort("invalid_request", "Request path differs from artifact.")
    }
    decision <- .st_execution_decide(requested, norm$alias)
    if (decision$decision == "blocked") {
      .st_request_abort(decision$reason, decision$msg %||% decision$reason)
    }
    return(decision$decision == "run")
  }
  # Don't normalize yet - let st_latest do it
  # We just need to find the version directory for this artifact

  # Get the latest version ID for this path
  vid <- st_latest(path, alias = alias)
  if (is.na(vid) || !nzchar(vid)) {
    return(FALSE)
  }

  # Now normalize to get rel_path for version directory construction
  norm <- .st_normalize_user_path(
    path,
    alias = alias,
    must_exist = FALSE,
    auto_switch = FALSE
  )

  vdir <- .st_version_dir(norm$rel_path, vid, alias = norm$alias)
  if (is.na(vdir) || !nzchar(vdir)) {
    return(FALSE)
  }

  if (!fs::dir_exists(vdir)) {
    return(FALSE)
  }

  parents <- .st_version_read_parents(vdir)
  if (!length(parents)) {
    return(FALSE)
  }

  for (p in parents) {
    # p$path is the parent's absolute path as recorded when the child was saved
    # Use NULL for alias to let st_latest auto-detect the correct alias
    cur <- st_latest(p$path, alias = NULL)
    # If parent has no versions now, treat as not advancing (conservative).
    if (!is.na(cur) && !identical(cur, p$version_id)) {
      return(TRUE)
    }
  }
  FALSE
}


# ---- Catalog query (public API) ----------------------------------------------

#' Query latest version metadata for all artifacts in an alias
#'
#' Return a `data.table` with one row per artifact in the catalog,
#' containing the metadata for that artifact's most recent version only.
#' This provides a snapshot of the current state of all tracked artifacts
#' without having to iterate over individual artifact paths.
#'
#' Unlike [st_versions()], which returns all historical versions for a
#' single artifact, `st_catalog_query()` returns exactly one row per
#' artifact — the latest version — across the entire alias catalog.
#'
#' @param alias Character scalar. Stamp alias to query. `NULL` (default)
#'   uses the default alias.
#' @return A `data.table` with one row per artifact and columns:
#'   \item{path}{Absolute path to the artifact file.}
#'   \item{version_id}{Latest version identifier for this artifact.}
#'   \item{content_hash}{Content hash of the latest version (may be `NA`).}
#'   \item{code_hash}{Code hash of the latest version (may be `NA`).}
#'   \item{size_bytes}{Size in bytes of the latest version artifact.}
#'   \item{created_at}{ISO8601 timestamp when the latest version was recorded.}
#'   An empty `data.table` with the same schema is returned when the catalog
#'   has no artifacts.
#' @seealso [st_versions()] to query all versions for a single artifact.
#' @family version-store
#' @examples
#' local({
#'   root <- tempfile("stamp-catalog-")
#'   old_opts <- st_opts_get()
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     suppressMessages(do.call(st_opts, old_opts))
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   st_opts_reset()
#'   st_init(root, verbose = FALSE)
#'   st_save(1:3, "values.rds", verbose = FALSE)
#'   st_save(4:6, "values.rds", verbose = FALSE)
#'   st_save(list(total = 15L), "summary.rds", verbose = FALSE)
#'   latest <- st_catalog_query()
#'   latest[, c("path", "version_id", "size_bytes"), with = FALSE]
#' })
#' @export
st_catalog_query <- function(alias = NULL) {
  # Validate that the named alias is initialised before attempting to read.
  if (!is.null(alias)) {
    cfg <- .st_alias_get(alias)
    if (is.null(cfg)) {
      cli::cli_abort(
        c(
          "Alias {.val {alias}} is not initialised.",
          i = "Run {.code st_init(..., alias = {.val {alias}})} first."
        )
      )
    }
  }
  cat <- .st_catalog_read(alias = alias)

  # Empty schema returned when no artifacts exist
  if (nrow(cat$artifacts) == 0L) {
    return(data.table(
      path         = character(),
      version_id   = character(),
      content_hash = character(),
      code_hash    = character(),
      size_bytes   = numeric(),
      created_at   = character()
    ))
  }

  # For each artifact, look up its latest version row.
  # data.table X[Y, on=...] iterates over Y — so versions[artifacts] finds
  # the one version row matching each artifact's latest_version_id.
  # Returns exactly nrow(cat$artifacts) rows in a healthy catalog.
  result <- cat$versions[
    cat$artifacts,
    on = .(artifact_id, version_id = latest_version_id),
    nomatch = 0L,
    c(
      list(path = i.path),
      .SD
    ),
    .SDcols = c("version_id", "content_hash", "code_hash", "size_bytes", "created_at")
  ]

  # Integrity check: every artifact must resolve to a version row.
  # A mismatch indicates catalog corruption (dangling latest_version_id).
  if (nrow(result) != nrow(cat$artifacts)) {
    missing_n <- nrow(cat$artifacts) - nrow(result)
    cli::cli_abort(c(
      "Catalog integrity check failed in {.fn st_catalog_query}.",
      "x" = "{missing_n} artifact{?s} reference{?s} a missing latest version.",
      "i" = "Rebuild or repair the catalog with {.fn st_rebuild} before querying."
    ))
  }

  result
}
