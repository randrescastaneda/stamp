# ---- st_init -----------------------------------------------------------------
#' Initialize stamp project structure
#' @param root project root (default ".")
#' @param state_dir directory name for internal state (default ".stamp")
#' @description
#' Initialize a stamp folder under `root` using `state_dir` and optionally
#' register it under an `alias`. Aliases allow multiple independent stamp
#' folders to be managed in a single R session without changing any
#' on-disk path structures.
#' @param alias Optional character alias to identify this stamp folder.
#'   If `NULL`, uses "default" for backwards compatibility.
#' @param verbose logical; if `FALSE`, suppress informational messages and
#'   warnings (default `TRUE`). Errors are never suppressed.
#' @return Invisibly, the absolute path to the state directory.
#' @examples
#' local({
#'   root <- tempfile("stamp-init-")
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   state_dir <- st_init(root, verbose = FALSE)
#'   dir.exists(state_dir)
#'   st_alias_get()
#' })
#' @export
st_init <- function(
  root = ".",
  state_dir = ".stamp",
  alias = NULL,
  verbose = TRUE
) {
  # Input validation for verbose
  stopifnot(is.logical(verbose), length(verbose) == 1L, !is.na(verbose))
  root_abs <- fs::path_abs(root)
  alias0 <- alias %||% "default" # Backwards-compatible default alias
  if (!is.character(alias0) || length(alias0) != 1L) {
    cli::cli_abort("Alias must be a non-empty character scalar.")
  }
  alias_trim <- trimws(alias0)
  if (!identical(alias_trim, alias0)) {
    if (isTRUE(verbose)) {
      cli::cli_warn(c(
        "!" = "Alias had leading/trailing whitespace; using {.val {alias_trim}}."
      ))
    }
  }
  alias <- alias_trim
  if (!nzchar(alias)) {
    cli::cli_abort("Alias must be a non-empty character scalar.")
  }

  # Physical state directory (no alias embedded in filesystem paths)
  sd <- fs::path(root_abs, state_dir)
  sd_abs <- fs::path_abs(sd)

  # Enforce: same alias cannot map to different folders
  existing <- .st_alias_get(alias)
  if (!is.null(existing) && !identical(existing$stamp_path, sd_abs)) {
    if (identical(alias, "default")) {
      # For backward compatibility, allow re-basing the default alias
      # to a new folder rather than erroring.
      if (isTRUE(verbose)) {
        cli::cli_inform(c(
          "i" = "Rebasing default alias to new folder.",
          " " = paste0("Existing: ", existing$stamp_path),
          " " = paste0("Requested: ", sd_abs)
        ))
      }
    } else {
      cli::cli_abort(c(
        "x" = "Alias {.val {alias}} is already registered for a different folder.",
        "i" = paste0(
          "Existing: ",
          existing$stamp_path,
          "; Requested: ",
          sd_abs,
          ". Use a different alias or remove the conflict."
        )
      ))
    }
  }

  # Warn: different aliases pointing to the same folder
  for (nm in rlang::env_names(.stamp_aliases)) {
    if (identical(nm, alias)) {
      next
    }
    cfg <- rlang::env_get(.stamp_aliases, nm, default = NULL)
    if (!is.null(cfg) && identical(cfg$stamp_path, sd_abs)) {
      if (isTRUE(verbose)) {
        cli::cli_warn(c(
          "!" = "Alias {.val {alias}} points to the same folder as existing alias {.val {nm}}.",
          "i" = "They will share the same catalog and versions."
        ))
      }
    }
  }

  # Maintain legacy single-folder state for default alias (back-compat)
  if (identical(alias, "default")) {
    st_state_set(root_dir = root_abs, state_dir = state_dir)
  }

  # Ensure directories exist (idempotent)
  .st_dir_create(sd)
  .st_dir_create(fs::path(sd, "temp"))
  .st_dir_create(fs::path(sd, "logs"))

  # Register alias configuration for multi-folder management
  .st_alias_register(
    alias,
    root = root_abs,
    state_dir = state_dir,
    stamp_path = sd_abs
  )

  if (isTRUE(verbose)) {
    cli::cli_inform(c(
      "v" = "stamp initialized",
      " " = paste0("alias: ", alias),
      " " = paste0("root: ", root_abs),
      " " = paste0("state: ", sd_abs)
    ))
  }
  invisible(sd_abs)
}


# ---- st_path (S3-ish lightweight) -------------------------------------------

#' Declare a path (with optional format)
#'
#' Not currently consumed by [st_save()] or [st_load()]; kept internal until it
#' is wired through every path-taking function.
#'
#' @param path file or directory path
#' @param format optional explicit format ("qs2","rds","csv","fst","json")
#' @return list with class 'st_path'
#' @keywords internal
st_path <- function(path, format = NULL) {
  stopifnot(is.character(path), length(path) == 1L)

  structure(
    list(
      path = path,
      format = format %||% .st_guess_format(path)
    ),
    class = "st_path"
  )
}

#' @export
print.st_path <- function(x, ...) {
  cli::cli_inform(
    "<{.field st_path}> {.field {x$path}} [format={.field {x$format}}]"
  )
  invisible(x)
}

# ---- format inference --------------------------------------------------------

.st_guess_format <- function(path) {
  ext <- tolower(fs::path_ext(path))
  if (!nzchar(ext)) {
    return(NULL)
  }
  if (rlang::env_has(.st_formats_env, ext)) {
    return(ext)
  }
  if (rlang::env_has(.st_extmap_env, ext)) {
    return(rlang::env_get(.st_extmap_env, ext))
  }
  NULL
}


# ---- Load and Save -----------------------------------------------------------

#' Save an R object to disk with metadata & versioning (atomic move)
#'
#' Native RDS/QS2 saves record an original data.table's ordered key columns in
#' reserved sidecar metadata under `attrs$stamp_data_table`, not in the content
#' hash or sanitized payload. Unkeyed inputs stay unkeyed; keys are never inferred
#' from primary-key annotations, column names or sorted rows. Key-only changes
#' can create a metadata version even when the content hash is unchanged.
#' Legacy snapshots without a descriptor cannot recover a lost key.
#' If a copied or moved folder leads to another file's history, the save
#' stops before writing, even when the contents are unchanged.
#'
#' The limited pilot `st_opts(reference_copy_on_save = TRUE)` copies a root
#' environment once before metadata capture, sanitization, and the existing
#' save sequence. Its default is `FALSE`, which keeps legacy behavior. Only the
#' native RDS writer and ordinary unclassed environment graphs with NULL/atomic
#' binding values and recursively atomic attributes are supported. Classed/R6
#' environments, promises, active bindings, lists, closures, S4 objects, and
#' opaque resources are declined before save side effects. Graphs are bounded
#' to 10000 inspected values/bindings and 64 levels. Special environments are
#' declined as roots or binding values; recognized special parents stay shared,
#' uninspected serialization boundaries. List-valued attributes are unsupported.
#' Unrecognized environments with namespace/package markers are rejected before
#' copying, without evaluating marker bindings.
#' Non-environment roots (including lists, data.frames, data.tables, and NULL)
#' and direct calls to `st_hash_obj()` or change-detection APIs are unchanged.
#' This is not a generic reference-object copy or isolation guarantee.
#'
#' @param x Object to save, including `NULL` when supported by the format. Use
#'   RDS or QS2 to round-trip `NULL` as an R value. `NULL` does not mean delete
#'   or omit the save; CSV, FST and Parquet reject it rather than store an empty
#'   table.
#' @param file destination path. Can be:
#'   - A bare filename (e.g., `"data.qs2"`) → saved to `<alias_root>/data.qs2/data.qs2`
#'   - A path with directory (e.g., `"results/model.rds"`) → saved to `<alias_root>/results/model.rds/model.rds`
#'   When using a path with directory and an explicit `alias`, the alias root must be
#'   a parent of the path, otherwise an error is raised.
#' @param format Optional registered format identifier. With a request, NULL
#'   uses its exact, case-sensitive identifier; a different explicit format
#'   errors. Without a request, legacy extension/default precedence applies.
#' @param metadata Named list of extra metadata. Modern saves require unique,
#'   nonempty names and reject stamp-owned keys. Declared semantic fields must
#'   match the request exactly; other descriptive fields do not affect equality.
#' @param code Optional function/expression/character whose hash is stored as `code_hash`.
#' @param parents Optional list of parent descriptors:
#'   `list(list(path = "<path>", version_id = "<id>"), ...)`.
#' @param code_label Optional short label/description of the producing code (for humans).
#' @param pk optional character vector of primary-key columns (for tables)
#' @param domain optional character scalar or vector label(s) for the dataset
#' @param unique logical; enforce uniqueness of pk at save time (default TRUE)
#' @param ... forwarded to format writer
#' @param request Optional complete execution request. Exact-name-only after
#'   `...`; its registered physical format and semantic proof must match the
#'   save. See [st_plan_rebuild()] for the record schema. Exact parent pins must
#'   have persisted valid byte checksums. A raw save never publishes a receipt.
#' @param semantic_schema Optional named semantic field descriptors. Changes to
#'   declared types, shapes or values create a new immutable version even when
#'   data are equal. Descriptive-only edits on unchanged saves are ignored.
#'   Each descriptor has exactly `type` (`logical`, `integer`, `double` or
#'   `character`), `shape` (`scalar` or `vector`), and nonmissing logical scalar
#'   flags `required`, `nullable`, `allow_na`. Scalars have length one; vectors
#'   may be empty. No type coercion, classed/nested values, NaN or infinities are
#'   accepted. Optional absence, explicit NULL, typed NA and empty vectors are
#'   distinct. NULL preserves legacy/descriptive behavior unless a request
#'   supplies the schema. This argument is also exact-name-only after `...`.
#' @param verbose logical; if `FALSE`, suppress informational messages and package-generated
#'   warnings (default TRUE). When `FALSE`, messages about skipped saves or save
#'   failures emitted by `st_save()` will not be shown.
#' @param alias Optional stamp alias to target a specific stamp folder.
#'   If `NULL` (default), uses the default alias. If the default alias does not
#'   exist, an error is raised. Use aliases to operate across multiple stamp folders.
#' @return Invisibly, a new-save list with `path`, `metadata` and `version_id`.
#'   An unchanged save returns `path`, `skipped = TRUE`, `reason` and a validated
#'   retained `version_id`, with no receipt or descriptive metadata rewrite.
#'   Without a request or semantic schema, an unchanged object is saved again
#'   when no retained version matches current storage (for example after a save
#'   that stopped before its version was recorded), so the version is recorded.
#'   Request-aware and
#'   semantic-schema-enabled save failures propagate; the legacy write-error
#'   route may return NULL metadata/version_id rather than a successful save.
#'   That result then also has `error`, the message of the failure, whatever
#'   the value of `verbose`.
#' @examples
#' local({
#'   root <- tempfile("stamp-save-")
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
#'   df <- data.frame(id = 1:3, value = c(10, 20, 30))
#'   saved <- st_save(df, "table.rds", pk = "id", verbose = FALSE)
#'   saved$version_id
#'   st_load("table.rds", verbose = FALSE)
#'   st_save(df, "table.rds", pk = "id", verbose = FALSE)$skipped
#' })
#' @export
st_save <- function(
  x,
  file,
  format = NULL,
  metadata = list(),
  code = NULL,
  parents = NULL,
  code_label = NULL,
  pk = NULL,
  domain = NULL,
  unique = TRUE,
  verbose = TRUE,
  alias = NULL,
  ...,
  request = NULL,
  semantic_schema = NULL
) {
  # Input validation for verbose
  stopifnot(is.logical(verbose), length(verbose) == 1L, !is.na(verbose))

  # Normalize and validate user path
  norm <- .st_normalize_user_path(
    file,
    alias = alias,
    must_exist = FALSE,
    verbose = verbose
  )

  # Use logical path for catalog, storage path for actual file operations
  logical_path <- norm$logical_path
  storage_path <- norm$storage_path
  versioning_alias <- norm$alias
  rel_path <- norm$rel_path

  modern <- !is.null(request) || !is.null(semantic_schema)
  semantic <- NULL
  if (modern) {
    inputs <- .st_save_inputs(
      norm, request, semantic_schema, metadata, format, parents
    )
    request <- inputs$request
    semantic <- inputs$semantic
    semantic_schema <- semantic$schema
    format <- inputs$format
    if (!is.null(request)) parents <- request$parents
  }

  # Primary-key handling for tabular objects
  if (!is.null(pk)) {
    if (!is.data.frame(x) ||
        (is.environment(x) &&
         isTRUE(st_opts("reference_copy_on_save", .get = TRUE)))) {
      cli::cli_abort("{.arg pk} supplied but object is not a data.frame.")
    }
    x <- st_set_pk(x, pk = pk, domain = domain, unique = unique)
  } else {
    # Do not inspect attributes on unsupported classed pilot environments.
    if (is.data.frame(x) &&
        !(is.environment(x) &&
          isTRUE(st_opts("reference_copy_on_save", .get = TRUE)))) {
      st_assert_pk(x)
    }
  }

  # Determine format
  fmt <- format %||%
    .st_guess_format(logical_path) %||%
    st_opts("default_format", .get = TRUE)

  h <- rlang::env_get(.st_formats_env, fmt, default = NULL)
  if (is.null(h)) {
    cli::cli_abort(
      "Unknown format {.field {fmt}}. See {.fn st_formats} or {.fn st_register_format}."
    )
  }

  if (is.environment(x) &&
      isTRUE(st_opts("reference_copy_on_save", .get = TRUE))) {
    x <- .st_reference_copy_for_save(x, fmt, h)
  }

  attrs <- metadata$attrs %||% list()
  if (is.list(attrs)) attrs$stamp_data_table <- NULL
  if (fmt %in% c("rds", "qs2") && .st_is_dt(x)) {
    if (!is.list(attrs)) {
      cli::cli_abort("{.arg metadata$attrs} must be a list for data.table restoration metadata.")
    }
    attrs$stamp_data_table <- list(version = 1L, key = .st_data_table_key(x))
  }

  # Prepare sanitized object (content-only for tabular data) for hashing & storage
  x_sanitized <- st_sanitize_for_hash(x)

  # Only this store's batch promises one writer per file.
  in_batch <- !is.null(.st_batch_catalog(.st_catalog_path(versioning_alias)))

  # Check before creating a folder or skipping an unchanged save. A shared
  # history always stops the save. Drive errors follow the usual save policy.
  refusal <- tryCatch({
    .st_refuse_shared_history(norm, .st_catalog_read(alias = versioning_alias))
    NULL
  }, error = function(e) e)
  if (!is.null(refusal)) {
    if (modern || inherits(refusal, "stamp_shared_history")) stop(refusal)
    if (isTRUE(verbose)) {
      cli::cli_warn(c(
        "x" = "Save failed for {.file {logical_path}}: {conditionMessage(refusal)}"
      ))
    }
    return(invisible(list(
      path = logical_path,
      metadata = NULL,
      version_id = NULL,
      error = conditionMessage(refusal)
    )))
  }

  # Ensure storage directory exists (idempotent)
  .st_dir_create(fs::path_dir(storage_path))

  with_lock <- if (in_batch) function(path, expr) force(expr) else .st_with_lock
  decision_error <- NULL
  save_error <- NULL
  out <- tryCatch(
    with_lock(storage_path, {
      # Change detection reads the live payload; serialize it with replacement.
      dec <- tryCatch({
        if (!modern && isTRUE(verbose)) {
          st_should_save(rel_path, x = x, code = code,
                         alias = versioning_alias)
        } else if (!modern) {
          suppressWarnings(st_should_save(
            rel_path, x = x, code = code, alias = versioning_alias
          ))
        } else if (isTRUE(verbose)) {
          st_should_save(rel_path, x = x, code = code,
                         alias = versioning_alias, request = request,
                         semantic_schema = semantic_schema, metadata = metadata)
        } else {
          suppressWarnings(st_should_save(
            rel_path, x = x, code = code, alias = versioning_alias,
            request = request, semantic_schema = semantic_schema,
            metadata = metadata
          ))
        }
      }, error = function(e) {
        decision_error <<- e
        stop(e)
      })
      if (modern && !dec$save &&
          !identical(st_read_sidecar(rel_path, alias = versioning_alias)$format,
                     fmt)) {
        dec <- list(save = TRUE, reason = "format_changed")
      }
      # An unchanged object is skipped only when stamp can name the retained
      # version that current storage belongs to. An earlier save may have
      # stopped after it wrote the file and its sidecar and before it recorded
      # the version: the content then looks unchanged, yet no version holds
      # it. Record that version now; otherwise every later save of the same
      # object would be skipped and then fail in the same way.
      retained_pin <- NULL
      if (!modern && !dec$save) {
        retained_pin <- tryCatch(
          .st_save_retained_pin(rel_path, versioning_alias),
          error = function(e) NULL
        )
        if (is.null(retained_pin)) {
          dec <- list(save = TRUE, reason = "unrecorded_version")
          if (isTRUE(verbose)) {
            cli::cli_inform(c(
              "i" = "No retained version matches {.file {logical_path}}; saving it again to record one."
            ))
          }
        }
      }
      if (!dec$save) {
        if (isTRUE(verbose)) {
          cli::cli_inform(c(
            "v" = "Skip save (reason: {.field {dec$reason}}) for {.file {logical_path}}"
          ))
        }
        list(
          path = logical_path, skipped = TRUE, reason = dec$reason,
          version_id = retained_pin %||%
            .st_save_retained_pin(rel_path, versioning_alias)
        )
      } else {
      # 1) Atomic artifact write (overwrite-in-place policy lives here)
      .st_write_atomic(
        obj = x_sanitized,
        path = storage_path,
        writer = function(obj, pth) {
          # Forward writer args including verbose to the concrete writer.
          # Filter out st_save-specific args (e.g. pk, domain) that format
          # writers don't expect.
          args_local <- list(...)
          writer_formals <- names(formals(h$write))

          # Filter to named args that writer accepts
          if (!is.null(writer_formals) && length(args_local) > 0) {
            arg_names <- names(args_local)
            if (!is.null(arg_names)) {
              if ("..." %in% writer_formals) {
                keep <- arg_names != ""
              } else {
                keep <- arg_names != "" & arg_names %in% writer_formals
              }
              args_local <- args_local[keep]
            } else {
              args_local <- list() # Discard unnamed args
            }
          }

          # Always call with base args + filtered extras
          do.call(h$write, c(list(obj, pth, verbose = verbose), args_local))
        },
        overwrite = TRUE
      )

      # 2) Assemble sidecar metadata (needs size/file hash after the move)
      sidecars <- .st_sidecar_formats()
      size_bytes <- unname(fs::file_info(storage_path)$size)
      if (is.na(size_bytes)) {
        cli::cli_abort("The size of {.file {storage_path}} is unknown.")
      }
      meta <- c(
        list(
          path = as.character(logical_path), # Store logical path in metadata
          format = fmt,
          created_at = .st_now_utc(),
          size_bytes = size_bytes,
          content_hash = st_hash_obj(x_sanitized),
          code_hash = if (
            isTRUE(st_opts("code_hash", .get = TRUE)) && !is.null(code)
          ) {
            st_hash_code(code)
          } else {
            NA_character_
          },
          file_hash = if (modern ||
                          isTRUE(st_opts("store_file_hash", .get = TRUE))) {
            st_hash_file(storage_path)
          } else {
            NA_character_
          },
          code_label = code_label %||% NA_character_,
          parents = parents %||% list(),
          attrs = attrs
        ),
        metadata[names(metadata) != "attrs"]
      )
      if (modern && !is.null(semantic$schema)) {
        meta$semantic <- list(
          schema = 1L,
          definition = .st_proof_encode(semantic$schema),
          values = .st_proof_encode(semantic$values)
        )
      }
      if (!is.null(request)) {
        meta$execution <- list(
          schema = 1L,
          request = .st_proof_encode(.st_request_places(request,
            inputs$norm$artifact$root))
        )
      }
      if (modern) {
        meta$attrs$stamp <- list(
          protocol = "stamp-sidecar-v1",
          semantic = !is.null(semantic$schema), execution = !is.null(request),
          sidecars = sidecars$format
        )
      }

      # Mirror PK/domain from the object into sidecar when applicable
      if (is.data.frame(x_sanitized)) {
        pk_keys <- st_get_pk(x_sanitized)
        if (length(pk_keys)) {
          meta$pk <- list(keys = pk_keys)
        }
        dom <- attr(x_sanitized, "stamp_domain", exact = TRUE)
        if (!is.null(dom)) meta$domain <- as.character(dom)
      }

      # 3) Sidecar write (should be atomic inside the helper)
      .st_write_sidecar(rel_path, meta, alias = versioning_alias,
        formats = sidecars)

      # Allocate the immutable ID and finish its snapshot under the catalog
      # lock before publishing the pointer, including same-clock collisions.
      vid <- .st_catalog_record_version(
        artifact_path = logical_path,
        format = fmt,
        size_bytes = meta$size_bytes,
        content_hash = meta$content_hash,
        code_hash = meta$code_hash,
        created_at = meta$created_at,
        sidecar_format = sidecars$format,
        alias = versioning_alias,
        parents = parents,
        commit_files = function(version_id) {
          .st_version_commit_files(
            rel_path, version_id, parents = parents, alias = versioning_alias,
            formats = sidecars, size_bytes = meta$size_bytes
          )
        }
      )
      if (!is.character(vid) || length(vid) != 1L || is.na(vid) || !nzchar(vid)) {
        cli::cli_abort("Save did not return a valid committed version ID.")
      }

      # 5) Optional retention for this artifact
      if (!in_batch) .st_apply_retention(rel_path, alias = versioning_alias)
      if (modern &&
          !identical(.st_save_retained_pin(rel_path, versioning_alias), vid)) {
        cli::cli_abort("Saved version is not available after retention.")
      }

      if (isTRUE(verbose)) {
        cli::cli_inform(c(
          "v" = "Saved [{.field {fmt}}] \u2192 {.file {logical_path}} @ version {.field {vid}}"
        ))
      }
      list(path = logical_path, metadata = meta, version_id = vid)
      }
    }),
    error = function(e) {
      if (modern) stop(e)
      # Decision errors propagated before locking; retain that error policy.
      if (!is.null(decision_error)) stop(decision_error)
      # Best-effort: surface a warning and allow the function to fall back
      # to a safe return value rather than failing the whole process.
      if (isTRUE(verbose)) {
        cli::cli_warn(c(
          "x" = "Save failed for {.file {logical_path}}: {conditionMessage(e)}",
          "i" = "Returning fallback result (no metadata/version)."
        ))
      }
      # The warning is shown only when verbose. Keep the reason in the result
      # so that a quiet caller can still report why nothing was saved.
      save_error <<- conditionMessage(e)
      NULL
    }
  )

  invisible(
    out %||% list(
      path       = logical_path,
      metadata   = NULL,
      version_id = NULL,
      error      = save_error
    )
  )
}


#' Load an object from disk (format auto-detected; optional integrity checks)
#' @param file path. Can be:
#'   - A bare filename (e.g., `"data.qs2"`) → loaded from `<alias_root>/data.qs2/data.qs2`
#'   - A path with directory (e.g., `"results/model.rds"`) → loaded from `<alias_root>/results/model.rds/model.rds`
#'   When using a path with directory and an explicit `alias`, the alias root must be
#'   a parent of the path, otherwise an error is raised.
#' @param format optional format override
#' @param version An integer or a quoted directive. Retrieve a specific version
#'   of an artifact. See details.
#' @param ... forwarded to format reader
#' @param verbose logical; if FALSE, suppress informational messages and package-generated
#'   warnings (default TRUE). When `FALSE`, warnings about file/content hash
#'   mismatches and a missing primary key recorded by `st_load()` will not be shown.
#' @param alias Optional stamp alias to target a specific stamp folder.
#'   If `NULL` (default), uses the default alias. If the default alias does not
#'   exist, an error is raised. Use aliases to operate across multiple stamp folders.
#' @return the loaded object
#' @details
#' Native RDS/QS2 loads restore only an original data.table key recorded in the
#' selected sidecar. The descriptor must have valid columns and agree with the
#' existing row order; invalid metadata aborts rather than sorting the result.
#' An absent legacy descriptor does not imply or create a key. This does not
#' promise key fidelity for projected/combined partitions or arbitrary classes.
#'
#' The `version` argument allows you to load specific versions:
#'   * `NULL` (default): loads the current live artifact.
#'   * Zero (`0`): loads the latest committed snapshot, which can differ from an
#'     edited or uncommitted live file.
#'   * Negative integer: loads that many retained snapshots before the latest;
#'     `-1` is previous, `-2` is two retained versions back, and so on.
#'   * Positive numbers: Error.
#'   * Character: treated as a specific version ID (e.g., "20250801T162739Z-d86e8").
#'   * Interactive selection (e.g., `"select"`, `"pick"`, `"choose"`) is supported
#'     and only non-interactive sessions must pass a concrete version id or negative
#'     integer for relative selection.
#' @examples
#' local({
#'   root <- tempfile("stamp-load-")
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
#'   st_load("values.rds", verbose = FALSE)
#'   st_load("values.rds", version = -1, verbose = FALSE)
#'   st_load("values.rds", version = first$version_id, verbose = FALSE)
#' })
#' @export
st_load <- function(
  file,
  format = NULL,
  version = NULL,
  verbose = TRUE,
  alias = NULL,
  ...
) {
  # Input validation for verbose
  stopifnot(is.logical(verbose), length(verbose) == 1L, !is.na(verbose))

  # Normalize and validate user path
  norm <- .st_normalize_user_path(
    file,
    alias = alias,
    must_exist = FALSE,
    verbose = verbose
  )

  logical_path <- norm$logical_path
  storage_path <- norm$storage_path
  loading_alias <- norm$alias
  rel_path <- norm$rel_path

  # If a specific version is requested, resolve it and delegate to st_load_version
  if (!is.null(version)) {
    version_id <- .st_resolve_version(rel_path, version, alias = loading_alias)
    if (is.na(version_id)) {
      cli::cli_abort(
        "Could not resolve version {.val {version}} for {.file {logical_path}}"
      )
    }
    return(st_load_version(
      rel_path,
      version_id,
      ...,
      verbose = verbose,
      alias = loading_alias
    ))
  }

  # Existence check - file should exist in storage location
  if (!fs::file_exists(storage_path)) {
    cli::cli_abort("File does not exist: {.file {logical_path}}")
  }

  # Resolve format
  fmt <- format %||%
    .st_guess_format(logical_path) %||%
    st_opts("default_format", .get = TRUE)

  # Lookup format handlers
  h <- rlang::env_get(.st_formats_env, fmt, default = NULL)
  if (is.null(h)) {
    cli::cli_abort("Unknown format {.field {fmt}}. See {.fn st_formats}.")
  }

  # Read sidecar once (we'll reuse it for verify, pk/schema, etc.)
  meta <- tryCatch(
    if (isTRUE(verbose)) {
      st_read_sidecar(rel_path, alias = loading_alias)
    } else {
      suppressWarnings(st_read_sidecar(rel_path, alias = loading_alias))
    },
    error = function(e) NULL
  )

  # (1) Optional FILE integrity check: sidecar$file_hash vs current file hash
  if (isTRUE(st_opts("verify_on_load", .get = TRUE))) {
    if (
      is.list(meta) && is.character(meta$file_hash) &&
        length(meta$file_hash) == 1L && !is.na(meta$file_hash) &&
        nzchar(meta$file_hash)
    ) {
      now <- tryCatch(st_hash_file(storage_path), error = function(e) {
        NA_character_
      })
      if (!is.na(now) && !identical(now, meta$file_hash)) {
        if (isTRUE(verbose)) {
          cli::cli_warn(c(
            "File hash mismatch for {.file {logical_path}} (sidecar vs disk).",
            "i" = "The file may have changed outside {.pkg stamp}."
          ))
        }
      }
    }
  }

  # Read the artifact with the registered reader from storage location
  res <- h$read(storage_path, verbose = verbose, ...)

  # (2) Optional CONTENT integrity check: sidecar$content_hash vs rehash of loaded object
  if (isTRUE(st_opts("verify_on_load", .get = TRUE))) {
    if (
      is.list(meta) &&
        is.character(meta$content_hash) &&
        length(meta$content_hash) == 1L && !is.na(meta$content_hash) &&
        nzchar(meta$content_hash)
    ) {
      h_now <- tryCatch(st_hash_obj(res), error = function(e) NA_character_)
      if (!is.na(h_now) && !identical(h_now, meta$content_hash)) {
        if (isTRUE(verbose)) {
          cli::cli_warn(
            "Loaded object hash mismatch for {.file {norm$logical_path}} (content hash differs from sidecar)."
          )
        }
      }
    }
  }

  # Restore original object attributes (data.table class, row.names, etc.)
  res <- .st_restore_sanitized_object(res)

  #  pk presence check on load (warn or error depending on options) \
  pk_keys <- character(0)
  if (is.list(meta) && !is.null(meta$pk)) {
    # expect meta$pk$keys
    if (!is.null(meta$pk$keys)) {
      pk_keys <- as.character(meta$pk$keys)
    }
    pk_keys <- pk_keys[nzchar(pk_keys)]
  }

  if (!length(pk_keys)) {
    if (isTRUE(st_opts("require_pk_on_load", .get = TRUE))) {
      cli::cli_abort(c(
        "No primary key recorded for {.file {logical_path}}.",
        "i" = "Record it with {.code st_add_pk({.file {logical_path}}, keys = c('...'))}."
      ))
    } else if (isTRUE(st_opts("warn_missing_pk_on_load", .get = TRUE))) {
      if (isTRUE(verbose)) {
        cli::cli_warn(c(
          "No primary key recorded for {.file {logical_path}}.",
          "i" = "You can add one with {.fn st_add_pk}."
        ))
      }
    }
  } else if (is.data.frame(res)) {
    # Attach pk keys as a convenience attribute
    attr(res, "stamp_pk") <- list(keys = pk_keys)
  }

  # Reattach schema if present and not already attached
  if (
    !is.null(meta$schema) &&
      is.data.frame(res) &&
      is.null(attr(res, "stamp_schema"))
  ) {
    attr(res, "stamp_schema") <- meta$schema
  }

  # Reattach domain if present and not already attached
  if (
    !is.null(meta$domain) &&
      is.data.frame(res) &&
      is.null(attr(res, "stamp_domain"))
  ) {
    attr(res, "stamp_domain") <- meta$domain
  }

  res <- .st_restore_data_table_key(res, meta, fmt)

  if (isTRUE(verbose)) {
    cli::cli_inform(c(
      "v" = "Loaded [{.field {fmt}}] \u2190 {.file {logical_path}}"
    ))
  }
  res
}


#' Inspect an artifact's current status (sidecar + catalog + snapshot location)
#' @param path Artifact path
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return A named list with fields:
#'   - sidecar: sidecar list (or NULL)
#'   - catalog: list(latest_version_id, n_versions)
#'   - snapshot_dir: absolute path to latest version dir (or NA)
#'   - parents: list(...) parsed from latest version's parents.json (if any)
#' @examples
#' local({
#'   root <- tempfile("stamp-info-")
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
#'   info <- st_info("values.rds")
#'   info$catalog
#'   info$sidecar$content_hash
#' })
#' @export
st_info <- function(path, alias = NULL) {
  # Normalize path using new helper
  norm <- .st_normalize_user_path(path, alias = alias, must_exist = FALSE)
  logical_path <- norm$logical_path
  rel_path <- norm$rel_path
  versioning_alias <- norm$alias

  sc <- st_read_sidecar(rel_path, alias = versioning_alias)
  cat <- .st_catalog_read(alias = versioning_alias)
  aid <- .st_artifact_id(logical_path, alias = versioning_alias, catalog = cat)

  latest <- st_latest(logical_path, alias = versioning_alias)
  artrow <- cat$artifacts[artifact_id == aid]
  nvers <- if (nrow(artrow)) artrow$n_versions[[1L]] else 0L

  vdir <- .st_version_dir_latest(rel_path, alias = versioning_alias)
  # Prefer committed snapshot parents (parents.json) when available.
  # If no snapshot exists, fall back to the artifact sidecar's quick parents
  # metadata so users can still inspect lineage even when a snapshot was not created.
  parents <- if (is.na(vdir)) {
    sc$parents %||% list()
  } else {
    .st_version_read_parents(vdir)
  }

  list(
    sidecar = sc,
    catalog = list(latest_version_id = latest, n_versions = nvers),
    snapshot_dir = vdir,
    parents = parents
  )
}


# ---- Alias utilities --------------------------------------------------------

#' List registered stamp aliases in the current session
#' @return data.frame with columns: alias, root, state_dir, stamp_path
#' @examples
#' st_alias_list()
#' @export
st_alias_list <- function() {
  ns <- rlang::env_names(.stamp_aliases)
  if (!length(ns)) {
    return(data.frame(
      alias = character(),
      root = character(),
      state_dir = character(),
      stamp_path = character(),
      stringsAsFactors = FALSE
    ))
  }
  rows <- lapply(ns, function(a) {
    cfg <- rlang::env_get(.stamp_aliases, a, default = NULL)
    if (is.null(cfg)) {
      return(data.frame(
        alias = a,
        root = NA_character_,
        state_dir = NA_character_,
        stamp_path = NA_character_,
        stringsAsFactors = FALSE
      ))
    }
    data.frame(
      alias = a,
      root = as.character(cfg$root),
      state_dir = as.character(cfg$state_dir),
      stamp_path = as.character(cfg$stamp_path),
      stringsAsFactors = FALSE
    )
  })
  do.call(rbind, rows)
}

#' Get a registered alias configuration
#' @param alias Optional alias; if NULL, uses "default"
#' @return A list with `root`, `state_dir` and `stamp_path`, or `NULL` if the
#'   alias is not registered.
#' @examples
#' st_alias_get()
#' @export
st_alias_get <- function(alias = NULL) {
  .st_alias_get(alias)
}

#' Switch the session's default alias
#'
#' Rebase the session "default" alias to the configuration stored under
#' `alias`. This does not modify any on-disk paths; it only affects which
#' stamp folder is used when functions are called without an explicit
#' `alias` argument.
#'
#' @param alias Character alias to make the session default.
#' @return Invisibly returns the alias.
#' @examples
#' local({
#'   root <- tempfile("stamp-switch-")
#'   old_alias <- st_alias_get()
#'   on.exit({
#'     if (!is.null(old_alias)) {
#'       st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
#'     }
#'     unlink(root, recursive = TRUE)
#'   }, add = TRUE)
#'   alias <- basename(root)
#'   st_init(root, alias = alias, verbose = FALSE)
#'   st_switch(alias)
#'   st_alias_get()
#' })
#' @export
st_switch <- function(alias) {
  stopifnot(is.character(alias), length(alias) == 1L, nzchar(alias))
  cfg <- .st_alias_get(alias)
  if (is.null(cfg)) {
    cli::cli_abort("Alias not found: {.val {alias}}")
  }
  .st_alias_register(
    "default",
    root = cfg$root,
    state_dir = cfg$state_dir,
    stamp_path = cfg$stamp_path
  )
  # Keep legacy state in sync for callers that still rely on st_state_get()
  st_state_set(root_dir = cfg$root, state_dir = cfg$state_dir)
  invisible(alias)
}

#' Restore artifact to a previous version
#'
#' Replaces the current artifact file with a specified historical version.
#' This is a convenience wrapper around \code{\link{st_load_version}} and
#' \code{\link{st_save}} that restores an artifact in-place.
#'
#' @param file Character path to the artifact to restore. Can be:
#'   \itemize{
#'     \item Bare filename (e.g., "data.qs2") - stored in `<root>/data.qs2/`
#'     \item Relative path with subdirs (e.g., "results/model.rds") - stored in `<root>/results/model.rds/`
#'     \item Absolute path under project root - converted to relative for versioning
#'   }
#' @param version Version identifier to restore to. Can be:
#'   \itemize{
#'     \item A specific version_id string
#'     \item "latest" - latest committed snapshot, equivalent to 0
#'     \item "oldest" - oldest retained snapshot (the default)
#'     \item Non-positive integer offset (0 = latest, -1 = previous,
#'       -2 = two retained versions back, etc.)
#'     \item Deprecated positive position (1 = latest, 2 = previous, etc.).
#'       These retain their old meaning with a deprecation warning.
#'   }
#' @param verbose Logical; if TRUE, prints informative messages.
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @param ... Additional arguments passed to format reader/writer.
#'
#' @return Invisibly returns the restored object.
#'
#' @details
#' The function:
#' \enumerate{
#'   \item Loads the specified version from version history
#'   \item Overwrites the current artifact file with that version
#'   \item Creates a new version entry for the restoration
#' }
#'
#' This allows you to revert changes by restoring to any previous version.
#' The restoration itself becomes a new version in the history, so you can
#' always go forward again if needed.
#' A failed save is reported as a restore error rather than a successful restore.
#'
#' Numeric offsets count through retained history in the order returned by
#' \code{st_versions()}. Zero selects the latest committed snapshot, which may
#' differ from an edited or uncommitted live file. Positive positions are
#' deprecated and will be removed in a future release. Replace a positive
#' position \code{p} with \code{1 - p} to select the same snapshot. Deprecation
#' warnings are not suppressed by \code{verbose = FALSE}. The default remains
#' \code{version = "oldest"}.
#'
#' @examples
#' local({
#'   root <- tempfile("stamp-restore-")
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
#'   restored <- st_restore("values.rds", version = -1, verbose = FALSE)
#'   restored
#'   st_load("values.rds", verbose = FALSE)
#' })
#'
#' @seealso \code{\link{st_load_version}}, \code{\link{st_versions}}, \code{\link{st_save}}
#' @export
st_restore <- function(
  file,
  version = "oldest",
  verbose = TRUE,
  alias = NULL,
  ...
) {
  # Normalize the file path
  norm <- .st_normalize_user_path(file, alias = alias, must_exist = FALSE)
  rel_path <- norm$rel_path
  versioning_alias <- norm$alias

  # Fetch versions once (reused for all resolution methods)
  versions_df <- st_versions(rel_path, alias = versioning_alias)
  if (nrow(versions_df) == 0) {
    cli::cli_abort("No versions found for {.field {file}}.")
  }

  # Resolve version identifier using helper (optimized: single fetch)
  version_id <- .st_resolve_version_identifier(version, versions_df, file)

  # Load the specified version
  obj <- st_load_version(
    rel_path,
    version_id = version_id,
    verbose = FALSE,
    alias = versioning_alias,
    ...
  )

  # Use the snapshot's recorded writer, not a potentially changed default.
  vdir <- .st_version_dir(rel_path, version_id, alias = versioning_alias)
  json <- fs::path(vdir, "sidecar.json")
  qs2 <- fs::path(vdir, "sidecar.qs2")
  meta <- tryCatch({
    if (fs::file_exists(json)) {
      jsonlite::read_json(json, simplifyVector = TRUE)
    } else if (fs::file_exists(qs2)) {
      .st_read_qs2(qs2)
    } else {
      NULL
    }
  }, error = function(e) NULL)
  if (!is.list(meta)) meta <- NULL
  save_args <- list(...)
  if (is.null(save_args$format)) save_args$format <- meta$format
  saved <- do.call(st_save, c(list(
    x = obj, file = file, verbose = FALSE, alias = versioning_alias
  ), save_args))
  if (!isTRUE(saved$skipped) && is.null(saved$version_id)) {
    cli::cli_abort("Restore failed while saving {.file {file}}.")
  }

  if (isTRUE(verbose)) {
    cli::cli_inform(c(
      "v" = "Restored {.field {file}} to version {.field {version_id}}"
    ))
  }

  invisible(obj)
}

#' Resolve a version identifier to a version_id (internal)
#'
#' Helper function for st_restore() that handles multiple version specification formats.
#' Centralizes identifier resolution logic for clarity and testability.
#'
#' @param version Version to restore. Can be specified as:
#'   \itemize{
#'     \item Non-positive integer offset (0 = latest, -1 = previous, etc.)
#'     \item Deprecated positive position (1 = latest, 2 = previous, etc.)
#'     \item Character string "latest" for the most recent version
#'     \item Character string "oldest" for the oldest retained version
#'     \item Version ID string from the version history
#'   }
#' @note Offsets count through retained snapshots, newest first. Positive
#'   positions retain their old meaning with a deprecation warning; replace
#'   position \code{p} with offset \code{1 - p}. The public restore default is
#'   unchanged. No stored version IDs or snapshots are modified by resolution.
#' @param versions_df data.frame from st_versions() with version_id column
#' @param file Original file path for error messages
#' @return Character scalar version_id
#' @keywords internal
#' @importFrom utils head
.st_resolve_version_identifier <- function(version, versions_df, file) {
  n_versions <- nrow(versions_df)
  if (n_versions == 0L) {
    cli::cli_abort("No versions found for {.file {file}}.")
  }

  if (is.numeric(version)) {
    if (length(version) != 1L || is.na(version) ||
        !is.finite(version) || version != trunc(version)) {
      cli::cli_abort("Numeric version must be a single finite integer offset.")
    }
    legacy <- version > 0
    index <- if (legacy) version else 1 - version
    if (index < 1 || index > n_versions) {
      cli::cli_abort(
        c(
          "Version offset {.val {version}} out of range for {n_versions} retained version{?s}.",
          "i" = "Use offsets from {.val {1 - n_versions}} to {.val {0}}; see {.fn st_versions}."
        )
      )
    }
    if (legacy) {
      cli::cli_warn(c(
        "Positive numeric restore selectors are deprecated.",
        "i" = "Use {.code version = {1 - version}} to select the same snapshot.",
        "i" = "Positive selectors retain their old meaning until removal in a future release."
      ), class = c("stamp_deprecated_positive_version", "deprecatedWarning"))
    }
    return(versions_df$version_id[index])
  }

  # Character: keywords or specific version_id
  if (!is.character(version) || length(version) != 1L || is.na(version)) {
    cli::cli_abort(
      "Version must be a single value: integer, 'latest', 'oldest', or version_id string."
    )
  }

  # Handle keywords
  if (version == "latest") {
    return(versions_df$version_id[1]) # First row (ordered newest first)
  }
  if (version == "oldest") {
    return(versions_df$version_id[nrow(versions_df)]) # Last row (oldest)
  }

  # Assume it's a specific version_id; validate it exists before returning
  if (!version %in% versions_df$version_id) {
    available <- head(versions_df$version_id, 3)
    more_msg <- if (nrow(versions_df) > 3) {
      paste("...and", nrow(versions_df) - 3, "more")
    } else {
      NULL
    }
    cli::cli_abort(
      c(
        "Version ID {.field {version}} not found for {.field {file}}.",
        "i" = "Available: {.val {available}}",
        if (!is.null(more_msg)) more_msg
      )
    )
  }

  version
}


# -------- Helpers --------------
#' Explain why an artifact would change
#' @inheritParams st_changed
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @return Character scalar: "no_change", "missing_artifact", "missing_meta",
#'   "metadata" for an original data.table key change, or a combined reason.
#' @examples
#' local({
#'   root <- tempfile("stamp-reason-")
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
#'   st_changed_reason("values.rds", x = 1:3)
#'   st_changed_reason("values.rds", x = 4:6)
#' })
#' @export
st_changed_reason <- function(
  path,
  x = NULL,
  code = NULL,
  mode = c("any", "content", "code", "file"),
  alias = NULL
) {
  mode <- match.arg(mode)
  # Delegate directly to st_changed(), which normalizes the path internally
  res <- if (missing(x)) {
    st_changed(path, code = code, mode = mode, alias = alias)
  } else {
    st_changed(path, x = x, code = code, mode = mode, alias = alias)
  }
  res$reason
}

#' Decide if a save should proceed given current st_opts()
#' Uses versioning policy and code-change rule.
#' @inheritParams st_changed
#' @param alias Optional stamp alias to target a specific stamp folder.
#' @param request Optional complete requested proof for the supplied result.
#'   Invalid or incomparable proof raises `stamp_blocked_request` before writes.
#'   This is a save comparator, not permission to skip builder execution or a
#'   replacement for durable failure gates in [st_rebuild()].
#' @param semantic_schema Optional named semantic field descriptors.
#' @param metadata Named metadata list supplying declared semantic values.
#' @return A list with `save` and `reason`. Request-aware results additionally
#'   contain `latest_version_id` (a validated character pin on skip, otherwise
#'   a character pin or `NA_character_`) and `decision` (`"run"` or `"skip"`).
#'   Blocked requests raise `stamp_blocked_request` carrying `decision =
#'   "blocked"` and `reason`, never a successful result/output pin. NULL request
#'   preserves the legacy return shape.
#' @examples
#' local({
#'   root <- tempfile("stamp-should-save-")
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
#'   st_should_save("values.rds", x = 1:3)
#'   st_save(1:3, "values.rds", verbose = FALSE)
#'   st_should_save("values.rds", x = 1:3)
#'   st_should_save("values.rds", x = 4:6)
#' })
#' @export
# Returns list(save, reason)
st_should_save <- function(path, x = NULL, code = NULL, alias = NULL,
                           request = NULL, semantic_schema = NULL,
                           metadata = list()) {
  # Normalize path
  norm <- .st_normalize_user_path(path, alias = alias, must_exist = FALSE)
  storage_path <- norm$storage_path
  rel_path <- norm$rel_path
  versioning_alias <- norm$alias

  if (!is.null(request) || !is.null(semantic_schema)) {
    inputs <- .st_save_inputs(norm, request, semantic_schema, metadata)
    request <- inputs$request
    result <- function(save, reason, pin = NA_character_) {
      out <- list(save = save, reason = reason)
      if (!is.null(request)) {
        out$latest_version_id <- pin
        out$decision <- if (save) "run" else "skip"
      }
      return(out)
    }
    if (!fs::file_exists(storage_path)) {
      previous <- st_latest(rel_path, alias = versioning_alias)
      if (!is.na(previous)) {
        tryCatch(
          .st_execution_validate_pin(rel_path, previous, versioning_alias),
          error = function(e) {
            if (!is.null(request)) {
              .st_save_block("invalid_state", conditionMessage(e))
            }
            stop(e)
          }
        )
      }
      return(result(TRUE, "missing_artifact"))
    }
    meta <- tryCatch(
      st_read_sidecar(rel_path, alias = versioning_alias),
      error = function(e) {
        if (!is.null(request)) {
          .st_save_block("invalid_state", conditionMessage(e))
        }
        stop(e)
      }
    )
    if (is.na(st_latest(rel_path, alias = versioning_alias))) {
      return(result(TRUE, "missing_saved_proof"))
    }
    pin <- tryCatch(
      .st_save_retained_pin(rel_path, versioning_alias),
      error = function(e) {
        if (!is.null(request)) {
          .st_save_block("invalid_state", conditionMessage(e))
        }
        stop(e)
      }
    )
    if (is.null(meta)) {
      if (!is.null(request)) {
        .st_save_block("invalid_state", "Required current metadata are absent.")
      }
      cli::cli_abort("Required current metadata are absent.")
    }
    old_semantic <- if (!.st_sidecar_is_modern(meta) ||
                         !meta$attrs$stamp$semantic) {
      list(schema = NULL, values = list())
    } else {
      list(schema = .st_proof_decode(meta$semantic$definition),
           values = .st_proof_decode(meta$semantic$values))
    }
    saved <- NULL
    if (!is.null(request) && .st_sidecar_is_modern(meta) &&
        meta$attrs$stamp$execution) {
      saved <- tryCatch(
        .st_request_normalize(
          .st_proof_decode(meta$execution$request), alias = versioning_alias
        ),
        error = function(e) .st_save_block("invalid_state", conditionMessage(e))
      )
      root <- inputs$norm$artifact$root
      recorded <- list(path = norm$logical_path,
        parents = .st_execution_parents(meta, inputs$norm))
      recorded <- .st_request_places(recorded, root, fold = TRUE)
      paths <- vapply(recorded$parents, `[[`, character(1L), "path")
      recorded$parents <- recorded$parents[order(paths, method = "radix")]
      core <- .st_request_core(saved, root)
      if (!identical(core$path, recorded$path) ||
          !identical(saved$format, meta$format) ||
          !identical(saved$semantic_schema, old_semantic$schema) ||
          !identical(saved$semantic, old_semantic$values) ||
          !identical(core$parents, recorded$parents)) {
        .st_save_block("invalid_state", "Saved request and sidecar disagree.")
      }
      common <- intersect(names(saved$components), names(request$components))
      for (name in common) {
        old <- saved$components[[name]]
        new <- request$components[[name]]
        if (!identical(old$algorithm, new$algorithm) ||
            !identical(old$schema, new$schema)) {
          .st_save_block("incomparable_proof", "Component proofs disagree.")
        }
      }
    }
    if (!identical(inputs$semantic, old_semantic)) {
      return(result(TRUE, "semantic_changed", pin))
    }
    if (!is.null(request)) {
      if (!identical(meta$format, request$format)) {
        return(result(TRUE, "format_changed", pin))
      }
      if (is.null(saved)) {
        return(result(TRUE, "missing_saved_proof", pin))
      }
      if (!identical(saved$components, request$components) ||
          !identical(saved$required_components, request$required_components)) {
        return(result(TRUE, "request_changed", pin))
      }
    }
    changed <- if (missing(x)) {
      st_changed(path, code = code, mode = "any", alias = versioning_alias)
    } else {
      st_changed(path, x = x, code = code, mode = "any",
                 alias = versioning_alias)
    }
    if (changed$changed) return(result(TRUE, changed$reason, pin))
    if (identical(st_opts("versioning", .get = TRUE), "timestamp")) {
      return(result(TRUE, "policy_timestamp", pin))
    }
    return(result(FALSE, "no_change_policy", pin))
  }

  # First write always allowed
  if (!fs::file_exists(storage_path)) {
    return(list(save = TRUE, reason = "missing_artifact"))
  }
  # No sidecar? write to re-materialize metadata
  meta <- tryCatch(
    st_read_sidecar(rel_path, alias = versioning_alias),
    error = function(e) NULL
  )
  if (is.null(meta)) {
    return(list(save = TRUE, reason = "missing_meta"))
  }

  # Policy: by default write when content OR code changed
  # (per earlier decision; no extra option needed)
  res <- if (missing(x)) {
    st_changed(path, code = code, mode = "any", alias = versioning_alias)
  } else {
    st_changed(path, x = x, code = code, mode = "any", alias = versioning_alias)
  }
  if (res$changed) {
    return(list(save = TRUE, reason = res$reason))
  }

  # Respect versioning = "timestamp" (always write), "off" (never write)
  vers <- st_opts("versioning", .get = TRUE) %||% "content"
  if (identical(vers, "timestamp")) {
    return(list(save = TRUE, reason = "policy_timestamp"))
  }
  if (identical(vers, "off")) {
    return(list(save = FALSE, reason = "no_change_policy"))
  }

  # default: no change → skip
  list(save = FALSE, reason = "no_change_policy")
}

.st_save_block <- function(reason, message) {
  cli::cli_abort(message, class = "stamp_blocked_request",
                 decision = "blocked", reason = reason)
}

.st_save_retained_pin <- function(path, alias) {
  pin <- st_latest(path, alias = alias)
  if (!is.character(pin) || length(pin) != 1L || is.na(pin) || !nzchar(pin)) {
    cli::cli_abort("No validated retained version is available.")
  }
  binding <- .st_execution_validate_pin(path, pin, alias = alias)
  if (!.st_execution_current(binding)) {
    cli::cli_abort("Current storage disagrees with the retained version.")
  }
  return(pin)
}

.st_save_inputs <- function(norm, request, semantic_schema, metadata,
                            format = NULL, parents = NULL) {
  if (!is.null(request)) {
    normalized <- .st_request_normalize(request, alias = norm$alias,
      with_norm = TRUE)
    request <- normalized$request
    if (!identical(.st_fold_path(request$path),
        .st_fold_path(norm$logical_path))) {
      .st_save_block("invalid_request", "Request path differs from save path.")
    }
    if (!is.null(format) && !identical(format, request$format)) {
      .st_save_block("invalid_request", "Save format differs from request.")
    }
    norm <- normalized$norm
    format <- request$format
    if (!is.null(parents)) {
      root <- norm$artifact$root
      explicit <- request
      explicit$parents <- parents
      explicit$root <- length(parents) == 0L
      explicit <- .st_request_normalize(explicit, alias = norm$alias)
      if (!identical(.st_request_core(explicit, root)$parents,
          .st_request_core(request, root)$parents)) {
        .st_save_block("invalid_request", "Save parents differ from request.")
      }
    }
    if (!is.null(semantic_schema)) {
      declared <- .st_semantic_validate(semantic_schema, metadata)
      if (!identical(declared$schema, request$semantic_schema)) {
        .st_save_block("invalid_request", "Save semantic schema differs.")
      }
    }
    semantic_schema <- request$semantic_schema
  }
  semantic <- .st_semantic_validate(semantic_schema, metadata)
  if (!is.null(request)) {
    if (!identical(semantic$values, request$semantic)) {
      .st_save_block("invalid_request", "Save semantic values differ.")
    }
    for (parent in request$parents) {
      tryCatch(
        .st_execution_validate_pin(parent$path, parent$version_id,
                                   alias = norm$alias, require_checksum = TRUE),
        error = function(e) .st_save_block("missing_parent", conditionMessage(e))
      )
    }
  }
  return(list(request = request, semantic = semantic, format = format,
    norm = norm))
}

#' @keywords internal
.st_write_atomic <- function(obj, path, writer, overwrite = FALSE) {
  .st_dir_create(fs::path_dir(path))

  # st_load() can read a live file before the catalog names it.
  tmp <- paste0(
    path,
    ".tmp-",
    sprintf("%08x", sample.int(.Machine$integer.max, 1))
  )
  moved <- FALSE
  on.exit(
    if (!moved) try(fs::file_delete(tmp), silent = TRUE),
    add = TRUE
  )

  writer(obj, tmp) # e.g., qs::qsave / saveRDS / jsonlite::write_json ...

  if (!isTRUE(overwrite) && fs::file_exists(path)) {
    stop("Destination exists and overwrite = FALSE: ", path, call. = FALSE)
  }
  # Same-filesystem rename replaces the destination.
  tryCatch(
    fs::file_move(tmp, path),
    error = function(cnd) {
      if (!fs::file_exists(tmp)) {
        stop("Temp file not created: ", tmp, call. = FALSE)
      }
      stop(cnd)
    }
  )
  moved <- TRUE
  invisible(path)
}


#' @keywords internal
.st_with_lock <- function(path, expr) {
  # Best-effort lock: use filelock if available; otherwise just run expr.
  # Evaluate the provided expression in the caller's environment so that
  # assignments using `<<-` inside the block affect variables in the
  # calling function (important for code that captures results by
  # side-effect, e.g. `result <<- ...` inside a lock block).
  eval_env <- parent.frame()

  base <- normalizePath(path, winslash = "/", mustWork = FALSE)
  lockfile <- if (grepl("\\.lock$", base)) base else paste0(base, ".lock")
  .st_dir_create(dirname(lockfile))
  if (requireNamespace("filelock", quietly = TRUE)) {

    # The answer is the same for every file of one disk, and each attempt
    # writes a file, so a disk that cannot lock is asked once per session.
    disk <- as.character(fs::file_info(dirname(lockfile))$device_id)
    if (disk %in% st_state_get("disks_without_lock")) {
      return(eval(substitute(expr), envir = eval_env))
    }

    # Some file systems cannot lock files at all (for example a network
    # share mounted on macOS). The lock is best effort, so run unlocked
    # there, as when filelock is not installed. Any other failure stops.
    lock_supported <- TRUE
    lock <- tryCatch(
      filelock::lock(lockfile, timeout = 5000), # 5s
      error = function(cnd) {
        if (!.st_lock_is_unsupported(cnd)) {
          stop(cnd)
        }
        lock_supported <<- FALSE
        NULL
      }
    )

    if (!lock_supported) {
      st_state_set(
        disks_without_lock = c(st_state_get("disks_without_lock"), disk)
      )
      cli::cli_warn(
        c(
          "File locking is not supported where {.file {path}} is stored.",
          "i" = "Saving without a lock. Use one writer at a time."
        ),
        .frequency    = "once",
        .frequency_id = "stamp_lock_unsupported"
      )
      return(eval(substitute(expr), envir = eval_env))
    }

    if (is.null(lock)) {
      cli::cli_abort("Could not acquire lock for {.file {path}} (timeout).")
    }
    on.exit(try(filelock::unlock(lock), silent = TRUE), add = TRUE)
    eval(substitute(expr), envir = eval_env)
  } else {
    eval(substitute(expr), envir = eval_env) # advisory fallback
  }
}

# TRUE when a lock failed because the file system has no file locking,
# not because another process holds the lock.
#' @keywords internal
.st_lock_is_unsupported <- function(cnd) {
  grepl("not supported", conditionMessage(cnd), ignore.case = TRUE)
}
