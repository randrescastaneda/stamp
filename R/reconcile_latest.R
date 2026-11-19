#' Reconcile a stale catalog pointer to the already-newest retained version
#'
#' Explicitly reconcile one artifact's catalog pointer, without saving data,
#' creating a version, changing history or certifying a calculation's correctness.
#' The target must already be the unique chronological latest recorded version.
#' Missing or contradictory proof is an error, not an invitation to reconstruct it.
#'
#' @param path One artifact logical path inside the selected alias root.
#' @param version_id Exact recorded target version ID. Mutable selectors and
#'   relative version offsets are not accepted.
#' @param expected_previous_id Exact pointer value expected before the update.
#'   On a valid already-target retry, the original prior ID is accepted.
#' @param alias Optional stamp alias. Path resolution never switches aliases.
#' @param dry_run Logical scalar, default TRUE. TRUE validates without writing
#'   or acquiring locks. Its observation is advisory, not a future prestate
#'   guarantee. FALSE requires usable filelock artifact and catalog locks and
#'   repeats all checks while holding both locks, in normal writer order.
#' @return A plain list containing `artifact` (root and logical relative path),
#'   `store` (catalog path), observed `previous_id`, target `version_id`, named
#'   logical `checks`, `dry_run`, and `action`: `"would_update"`, `"updated"`,
#'   or `"noop"`. This is not an execution receipt. Errors inherit from
#'   `stamp_reconcile_error`. Every integrity gate precedes even a no-op.
#' @details Only the matching artifacts.latest_version_id cell may change.
#'   Catalog schema, count, chronological ordering, retained metadata, byte
#'   checksum, parents/index and current payload/sidecars must agree. Existing
#'   extra sidecar forms must also agree. A missing older snapshot is allowed;
#'   the target must be retained. Neither data nor metadata is repaired.
#'   Non-finite numeric metadata is refused rather than compared lossily.
#'   Existing readers, saves, defaults and automatic behavior are unchanged.
#' @seealso [st_catalog_query()], [st_latest()], [st_versions()]
#' @examples
#' local({
#'   # A separate R session keeps aliases, builders, options, cwd and graphics
#'   # unchanged in this session, including when no default alias exists yet.
#'   callr::r(function() {
#'     library(stamp)
#'     root <- tempfile("stamp-reconcile-")
#'     old_opts <- st_opts_get()
#'     old_options <- options()
#'     old_wd <- getwd()
#'     on.exit({
#'       suppressMessages(do.call(st_opts, old_opts))
#'       options(old_options)
#'       setwd(old_wd)
#'       unlink(root, recursive = TRUE)
#'     }, add = TRUE)
#'     st_opts_reset()
#'     st_opts(store_file_hash = TRUE, versioning = "content")
#'     st_init(root, verbose = FALSE)
#'     saved <- st_save(1:3, "values.rds", format = "rds", verbose = FALSE)
#'     # An already-coherent synthetic store yields a read-only no-op.
#'     st_reconcile_latest("values.rds", saved$version_id,
#'       expected_previous_id = saved$version_id)$action
#'   }, libpath = .libPaths())
#' })
#' @export
st_reconcile_latest <- function(path, version_id, expected_previous_id,
                                alias = NULL, dry_run = TRUE) {
  tryCatch({
    fail <- function(message) rlang::abort(message)
    exact_id <- function(id) {
      .st_proof_string(id) &&
        grepl("^[A-Za-z0-9][A-Za-z0-9._-]*$", id) &&
        !tolower(id) %in% c("latest", "oldest", "select", "pick", "choose")
    }
    if (!exact_id(version_id) || !exact_id(expected_previous_id) ||
        !.st_proof_string(path) || !is.logical(dry_run) ||
        length(dry_run) != 1L || is.na(dry_run)) {
      fail("Reconciliation requires exact IDs, one path and logical dry_run.")
    }
    norm <- .st_execution_path(path, alias)
    catalog_path <- as.character(.st_catalog_path(norm$alias))
    aid <- .st_artifact_id(norm$logical_path)

    inspect <- function() {
      if (!fs::file_exists(catalog_path)) fail("Catalog is missing.")
      # Read the raw schema before the compatibility reader can fill omissions.
      raw <- .st_read_qs2(catalog_path)
      template <- .st_catalog_empty()
      if (!is.list(raw) || anyDuplicated(names(raw)) ||
          !all(names(template) %in% names(raw))) {
        fail("Invalid raw catalog schema.")
      }
      for (table in names(template)) {
        value <- raw[[table]]
        shape <- template[[table]]
        if (!is.data.frame(value) || anyDuplicated(names(value)) ||
            !all(names(shape) %in% names(value))) {
          fail("Invalid raw catalog table schema.")
        }
        for (column in names(shape)) {
          x <- value[[column]]
          if (is.object(x) || !is.null(dim(x)) ||
              (is.character(shape[[column]]) && !is.character(x)) ||
              (is.numeric(shape[[column]]) && !is.numeric(x))) {
            fail("Invalid raw catalog column type.")
          }
          if (is.character(x) && column != "code_hash" &&
              (anyNA(x) || any(!nzchar(x)))) {
            fail("Missing catalog identity or metadata.")
          }
        }
      }
      catalog <- .st_catalog_read(norm$alias)
      arts <- catalog$artifacts
      versions <- catalog$versions
      index <- catalog$parents_index
      catalog_paths <- .st_catalog_binding_path(arts$path)
      requested_path <- .st_catalog_binding_path(norm$logical_path)
      if (anyDuplicated(arts$artifact_id) || anyDuplicated(catalog_paths) ||
          anyDuplicated(versions$version_id) ||
          anyDuplicated(as.data.frame(index))) {
        fail("Ambiguous artifact, version or parent index binding.")
      }
      i <- which(arts$artifact_id == aid)
      target <- which(versions$version_id == version_id)
      if (length(i) != 1L || length(target) != 1L ||
          !identical(catalog_paths[[i]], requested_path) ||
          !identical(versions$artifact_id[[target]], aid)) {
        fail("Target and artifact catalog binding is not unique.")
      }
      history <- which(versions$artifact_id == aid)
      count <- arts$n_versions[[i]]
      if (length(count) != 1L || is.na(count) || !is.finite(count) ||
          count != length(history)) {
        fail("Artifact version count disagrees with history.")
      }
      times <- versions$created_at[history]
      if (any(!grepl(paste0("^[0-9]{4}-[0-9]{2}-[0-9]{2}T",
          "[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$"), times))) {
        fail("Invalid chronological timestamp syntax.")
      }
      parsed <- as.POSIXct(strptime(times, "%Y-%m-%dT%H:%M:%OSZ", tz = "UTC"))
      if (anyNA(parsed) || any(!is.finite(as.numeric(parsed))) ||
          any(format(parsed, "%Y-%m-%dT%H:%M:%S", tz = "UTC") !=
            substr(times, 1L, 19L)) || anyDuplicated(as.numeric(parsed)) ||
          !identical(versions$version_id[history[which.max(parsed)]],
            version_id)) {
        fail("Target must be the unique valid chronological latest version.")
      }
      if (any(!versions$artifact_id %in% arts$artifact_id) ||
          any(!index$child_version_id %in% versions$version_id) ||
          any(!index$parent_version_id %in% versions$version_id) ||
          any(versions$artifact_id[match(index$child_version_id,
            versions$version_id)] != index$child_artifact_id) ||
          any(versions$artifact_id[match(index$parent_version_id,
            versions$version_id)] != index$parent_artifact_id)) {
        fail("Parent index contradicts catalog history.")
      }
      # JSON is the common representation for legacy JSON/QS2 metadata.
      check_numbers <- function(value) {
        if (is.list(value)) {
          for (item in value) check_numbers(item)
        } else if (typeof(value) %in% c("double", "complex") &&
            any(is.infinite(value) | is.nan(value))) {
          fail("Non-finite numeric metadata cannot be compared losslessly.")
        }
        invisible(NULL)
      }
      canonical <- function(meta) {
        check_numbers(meta)
        jsonlite::fromJSON(jsonlite::toJSON(meta, auto_unbox = TRUE,
          digits = NA, null = "null", na = "null"), simplifyVector = TRUE)
      }
      strict_parents <- function(value) {
        if (is.null(value)) return(list())
        if (is.data.frame(value)) {
          if (anyDuplicated(names(value)) ||
              !setequal(names(value), c("path", "version_id"))) {
            fail("Invalid metadata parent columns.")
          }
          value <- lapply(seq_len(nrow(value)), function(k) {
            as.list(value[k, , drop = FALSE])
          })
        } else if (is.list(value) &&
            setequal(names(value), c("path", "version_id"))) {
          value <- list(value)
        } else if (!is.list(value) || !is.null(names(value))) {
          fail("Invalid metadata parent structure.")
        }
        for (parent in value) {
          if (!is.list(parent) || anyDuplicated(names(parent)) ||
              !setequal(names(parent), c("path", "version_id")) ||
              !.st_proof_string(parent$path) || !exact_id(parent$version_id)) {
            fail("Invalid metadata parent descriptor.")
          }
        }
        return(value)
      }
      if (!is.finite(versions$size_bytes[[target]]) ||
          versions$size_bytes[[target]] < 0 ||
          !versions$sidecar_format[[target]] %in% c("json", "qs2", "both")) {
        fail("Invalid recorded target metadata.")
      }
      directory <- .st_version_dir(norm$rel_path, version_id, norm$alias)
      meta <- NULL
      # Check all forms before the legacy reader can prefer one or warn.
      for (ext in c("json", "qs2")) {
        file <- fs::path(directory, paste0("sidecar.", ext))
        if (!fs::file_exists(file)) next
        other <- if (ext == "json") {
          jsonlite::read_json(file, simplifyVector = TRUE)
        } else .st_read_qs2(file)
        other <- .st_sidecar_decode(other)
        strict_parents(other$parents)
        if (is.null(meta)) {
          meta <- other
        } else if (!identical(canonical(meta), canonical(other))) {
          fail("Conflicting retained sidecar forms.")
        }
      }
      if (is.null(meta)) fail("Retained target metadata is missing.")
      parents <- strict_parents(meta$parents)
      parent_file <- fs::path(directory, "parents.json")
      original <- if (fs::file_exists(parent_file)) {
        jsonlite::read_json(parent_file, simplifyVector = FALSE)
      } else list()
      if (!is.list(original) || !is.null(names(original)) ||
          !identical(canonical(parents),
            canonical(strict_parents(original)))) {
        fail("Invalid or inconsistent original parent history.")
      }
      target_pin <- .st_execution_validate_pin(norm$logical_path, version_id,
        norm$alias, require_checksum = TRUE, .normalize_catalog_separators = TRUE)
      code <- meta$code_hash
      if (is.null(code)) code <- NA_character_
      if (!identical(code, versions$code_hash[[target]]) ||
          !identical(meta$created_at, versions$created_at[[target]]) ||
          !identical(meta$format, arts$format[[i]])) {
        fail("Recorded code, created-at or target format metadata disagree.")
      }
      expected <- vapply(parents, function(parent) {
        pnorm <- .st_execution_path(parent$path, norm$alias)
        paste(.st_artifact_id(pnorm$logical_path), parent$version_id,
          aid, version_id, sep = "\n")
      }, character(1L))
      rows <- which(index$child_artifact_id == aid &
        index$child_version_id == version_id)
      actual <- vapply(rows, function(k) paste(index$parent_artifact_id[[k]],
        index$parent_version_id[[k]], index$child_artifact_id[[k]],
        index$child_version_id[[k]], sep = "\n"), character(1L))
      if (anyDuplicated(expected) || !identical(sort(expected), sort(actual))) {
        fail("Original parents and catalog index disagree.")
      }
      if (!.st_execution_current(target_pin)) {
        fail("Current payload or required sidecars disagree with target.")
      }
      for (ext in c("json", "qs2")) {
        file <- .st_sidecar_path(norm$rel_path, ext, norm$alias)
        if (!fs::file_exists(file)) next
        other <- if (ext == "json") {
          jsonlite::read_json(file, simplifyVector = TRUE)
        } else .st_read_qs2(file)
        other <- .st_sidecar_decode(other)
        strict_parents(other$parents)
        if (!identical(canonical(target_pin$metadata), canonical(other))) {
          fail("Conflicting current sidecar forms.")
        }
      }
      prior <- arts$latest_version_id[[i]]
      if (prior != version_id && prior != expected_previous_id) {
        fail("Observed catalog pointer differs from expected_previous_id.")
      }
      result <- list(artifact = norm$artifact, store = catalog_path,
        previous_id = prior, version_id = version_id,
        checks = list(schema = TRUE, chronology = TRUE, count = TRUE,
          retained = TRUE, metadata = TRUE, parents = TRUE,
          current = TRUE, prestate = TRUE), dry_run = dry_run,
        action = if (prior == version_id) "noop" else "would_update")
      list(catalog = raw, row = i, result = result)
    }

    # Dry-run performs no lock acquisition and never invokes a writer.
    if (dry_run) return(inspect()$result)
    if (!requireNamespace("filelock", quietly = TRUE)) {
      fail("Reconciliation apply requires usable filelock; no unlocked fallback.")
    }
    artifact_base <- normalizePath(norm$storage_path, winslash = "/",
      mustWork = FALSE)
    artifact_lock <- if (grepl("\\.lock$", artifact_base)) {
      artifact_base
    } else paste0(artifact_base, ".lock")
    lock <- filelock::lock(artifact_lock, timeout = 5000)
    if (is.null(lock)) fail("Could not acquire artifact lock.")
    on.exit(filelock::unlock(lock), add = TRUE)
    catalog_lock <- as.character(fs::path(dirname(catalog_path), "catalog.lock"))
    clock <- filelock::lock(catalog_lock, timeout = 5000)
    if (is.null(clock)) fail("Could not acquire catalog lock.")
    on.exit(filelock::unlock(clock), add = TRUE, after = FALSE)
    checked <- inspect()
    if (checked$result$action != "noop") {
      data.table::set(checked$catalog$artifacts, checked$row,
        "latest_version_id", version_id)
      .st_catalog_write(checked$catalog, norm$alias)
      checked$result$action <- "updated"
    }
    return(checked$result)
  }, error = function(e) {
    rlang::abort(conditionMessage(e), class = "stamp_reconcile_error", parent = e)
  })
}
