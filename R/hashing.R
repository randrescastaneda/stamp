# hashing.R — content/code/file hashing with secretbase only

#' Normalize attributes for consistent hashing
#'
#' Normalizes the order of object attributes to a canonical form by creating
#' a new object with attributes in the correct order. This is necessary because
#' R does not allow reordering attributes in-place.
#'
#' @section Problem:
#' Operations like `collapse::rowbind()` + `collapse::funique()` can leave
#' attributes in different orders even when content is identical. Since
#' `serialize()` includes attribute order, this causes different byte streams
#' and thus different hashes for logically identical objects.
#'
#' @section Solution:
#' This function reorders attributes to a canonical order:
#' 1. Priority attributes: names, row.names, class, .internal.selfref
#' 2. Additional attributes: alphabetically sorted
#'
#' @section Implementation Strategy:
#' The function creates a new object with attributes in canonical order.
#' This is a shallow copy - the actual data (columns, elements) is referenced,
#' not copied, making it efficient even for large objects.
#'
#' **For data.table objects:**
#' - Warning on the need of sanitation of the object using `st_sanitize_for_hash`
#'
#' **For regular data.frames:**
#' - Rebuilds from column list with canonical attribute order
#' - Shallow copy (column data is referenced, not copied)
#' - Preserves data.frame class
#'
#' **For lists and other objects:**
#' - Uses `unclass()` + attribute replacement
#' - Shallow copy when possible
#'
#' @section Performance:
#' - Shallow copy strategy: data is referenced, not duplicated
#' - Fast path: returns unchanged if already in canonical order
#' - Negligible overhead for most use cases (< 1% of hashing time)
#'
#' @param x A data.frame, data.table, list, or other object.
#' @return A new object with the same data but attributes in canonical order.
#'   The class is preserved.
#' @keywords internal
st_normalize_attrs <- function(x) {
  # Get attributes once
  attrs <- attributes(x)

  # Fast path: no attributes
  if (is.null(attrs) || length(attrs) == 0L) {
    return(x)
  }

  attr_names <- names(attrs)

  # Canonical priority order
  priority <- c("names", "row.names", "class")

  priority_present <- intersect(priority, attr_names)
  other_attrs <- setdiff(attr_names, priority)

  canonical_order <- c(priority_present, sort(other_attrs))

  # Rebuild only if attribute order differs from canonical

  # --- Path 1: data.tables ---
  if (inherits(x, "data.table")) {
    # Warn that sanitation is required
    cli::cli_abort(c(
      "!" = "data.table objects require sanitation before hashing.",
      "i" = "Please run `st_sanitize_for_hash()` on the object before hashing."
    ))
  }
  # --- Path 2: regular data.frames (not data.table) ---
  # Create a new object with normalized attributes
  # We don't modify in-place because data.frames don't have a safe setattr()
  if (is.data.frame(x)) {
    # Extract columns as a list (this does NOT copy column data, just references)
    cols <- as.list(x)

    # Build the canonical attributes list in the correct order
    new_attrs <- vector("list", length(canonical_order))
    names(new_attrs) <- canonical_order
    for (nm in canonical_order) {
      new_attrs[[nm]] <- attrs[[nm]]
    }

    # Create base structure using structure() which is fast and low-level
    # We use .set_row_names() to create efficient row names (integer sequence)
    n_rows <- NROW(x)
    result <- structure(cols, row.names = .set_row_names(n_rows))

    # Apply the canonical attributes all at once
    # This replaces the minimal attributes from structure() with our full set
    attributes(result) <- new_attrs

    return(result)
  }

  # --- Path 3: lists and other objects ---
  # For non-data.frame objects, we unclass and rebuild with ordered attributes

  # Short-circuit S4 objects: unclass() is not safe for S4 instances.
  # Return S4 objects unchanged (caller can handle S4-specific normalization if needed).
  if (isS4(x)) {
    cli::cli_warn(c(
      "!" = "S4 objects cannot be normalized for hashing; returning object unchanged."
    ))

    return(x)
  }

  # Build canonical attributes list
  new_attrs <- vector("list", length(canonical_order))
  names(new_attrs) <- canonical_order
  for (nm in canonical_order) {
    new_attrs[[nm]] <- attrs[[nm]]
  }

  # Create a copy by unclassing (removes class attribute) then re-adding all
  # This ensures we get a fresh attribute list in the correct order
  result <- unclass(x)
  attributes(result) <- new_attrs

  result
}

# -----------------------------------------------------------------------------
# Sanitization helpers (content-only hashing for tabular data)
# -----------------------------------------------------------------------------

#' @keywords internal
.st_is_dt <- function(x) inherits(x, "data.table")

#' Check if object has custom (non-default) row names (internal)
#'
#' R's default row.names are integer sequences stored efficiently via
#' .set_row_names(). This helper checks if an object has custom row.names
#' (e.g., character names) that differ from the default representation.
#'
#' @param x A data.frame or similar object
#' @return Logical: TRUE if custom row.names exist, FALSE otherwise
#' @keywords internal
.st_has_custom_rownames <- function(x) {
  orig_rownames <- attr(x, "row.names")
  if (is.null(orig_rownames)) {
    return(FALSE)
  }

  n <- NROW(x)
  # .set_row_names() requires integer; ensure we pass one
  default_compact <- .set_row_names(as.integer(n))

  # Check both compact form c(NA, -n) and expanded form 1:n
  if (identical(orig_rownames, default_compact)) {
    return(FALSE)
  }

  # Also check if it's the integer sequence 1:n (expanded default form)
  if (is.integer(orig_rownames) && length(orig_rownames) == n) {
    if (identical(orig_rownames, seq_len(n))) {
      return(FALSE)
    }
  }

  # Also check character representation of default sequence
  if (is.character(orig_rownames) && length(orig_rownames) == n) {
    if (identical(orig_rownames, as.character(seq_len(n)))) {
      return(FALSE)
    }
  }

  TRUE
}

#' Sanitize object prior to hashing
#'
#' For tabular data we want hashing to depend only on the data/frame content,
#' not on volatile data.table internals (e.g. `.internal.selfref`) or differing
#' row name representations. Strategy:
#' - If `x` is a data.table: coerce to plain data.frame (drops DT internals).
#' - If `x` is a data.frame (including coerced DT): enforce deterministic
#'   row.names via `.set_row_names(NROW(x))` and preserve original row.names
#'   in `st_original_rownames` attribute for later restoration.
#' - Record original class in `st_original_format` so a loader can restore it.
#'
#' Non-tabular objects are returned unchanged (attribute normalization handles
#' them subsequently).
#'
#' NOTE: The returned object is a shallow copy; column data is not duplicated.
#' @keywords internal
st_sanitize_for_hash <- function(x) {
  # NULL cannot carry attributes and has no original format to restore.
  if (is.null(x)) {
    return(x)
  }
  # Skip re-sanitization for non-data.table objects (performance optimization)
  # Note: data.tables are excluded because as.data.frame() must run each time
  # to ensure .internal.selfref and other DT internals are properly stripped
  if (isTRUE(attr(x, "stamp_sanitized")) && !.st_is_dt(x)) {
    return(x)
  }
  orig_class <- class(x)

  if (is.data.frame(x)) {
    if (.st_is_dt(x)) {
      x <- as.data.frame(x)
    }
    attr(x, "st_original_format") <- orig_class

    # Preserve original row.names before sanitization if they're non-default
    # (R's default row.names are integer sequences stored via .set_row_names)
    if (.st_has_custom_rownames(x)) {
      # Save custom row.names (e.g., character names) for restoration after load
      attr(x, "st_original_rownames") <- attr(x, "row.names")
    }
    # Normalize to integer sequence for consistent hashing
    # .set_row_names() requires integer input
    attr(x, "row.names") <- .set_row_names(as.integer(NROW(x)))
    attr(x, "stamp_sanitized") <- TRUE
    return(x)
  }

  attr(x, "st_original_format") <- orig_class
  attr(x, "stamp_sanitized") <- TRUE
  x
}

#' Stable SipHash-1-3 of an R object
#'
#' Hashes the object's serialized bytes with `secretbase::siphash13()`.
#' Both methods sanitize the object and normalize the order of its attributes.
#' The default method rebuilds vectors and standardizes character encoding
#' before serialization, then excludes the header containing the R version.
#'
#' @section Attribute Normalization:
#' Both methods put priority attributes (names, row.names, class, and
#' .internal.selfref) first and sort the other attributes by name.
#'
#' @section Why This Matters:
#' Two identical data frames can have attributes in different internal orders.
#' Normalizing those orders prevents stamp from reporting a content change.
#' The `"obj-v2"` method also rebuilds vectors and leaves out the 14-byte
#' serialization header that contains the writer's R version.
#'
#' @section Performance:
#' Attribute normalization uses a shallow copy. The `"obj-v2"` method makes
#' one extra copy of the data to rebuild the vectors before serialization.
#'
#' @param x Any R object (data.frame, data.table, list, vector, etc.)
#' @param method `"obj-v2"` for a hash independent of the R version for tabular
#'   data, or `"obj-v1"` for the original hash, which includes the R version.
#' @return Lowercase hex string (16 hex characters) from siphash13().
#'
#' @export
#'
#' @examples
#' x <- data.frame(id = 1:3, value = letters[1:3])
#' st_hash_obj(x)
#' identical(st_hash_obj(x), st_hash_obj(x))
st_hash_obj <- function(x, method = c("obj-v2", "obj-v1")) {
  method <- match.arg(method)
  x_clean <- st_sanitize_for_hash(x)
  x_norm <- st_normalize_attrs(x_clean)

  if (method == "obj-v1") {
    raw <- serialize(x_norm, connection = NULL, version = 3)
    return(secretbase::siphash13(raw))
  }

  # Version 2 writes compact vectors as ordinary values. Its 14-byte header
  # includes the writer's R version, so hash only the bytes after the header.
  rebuilt <- .st_rebuild_hash_vectors(x_norm)
  raw <- serialize(rebuilt, connection = NULL, version = 2)
  secretbase::siphash13(raw[-seq_len(14L)])
}

#' Check whether an object matches a content hash
#'
#' Compares a saved content hash with the hash of an R object. When the saved
#' method is known, supply it to check only that method.
#'
#' @param x An R object to hash.
#' @param hash A saved content hash from [st_hash_obj()].
#' @param method The saved method, `"obj-v2"` or `"obj-v1"`. If `NULL`, try
#'   `"obj-v2"` first and then `"obj-v1"`. Both are 64-bit hashes computed
#'   from different byte streams.
#' @return A logical value indicating whether the hash matches.
#' @export
#' @examples
#' x <- data.frame(id = 1:3)
#' st_hash_matches(x, st_hash_obj(x, "obj-v1"))
st_hash_matches <- function(x, hash, method = NULL) {
  if (!is.null(method)) {
    return(identical(st_hash_obj(x, method), hash))
  }
  identical(st_hash_obj(x, "obj-v2"), hash) ||
    identical(st_hash_obj(x, "obj-v1"), hash)
}

.st_recorded_hash_method <- function(method) {
  method <- method %||% "obj-v1"
  method[is.na(method) | method == ""] <- "obj-v1"
  method
}

.st_recorded_hash_matches <- function(x, record) {
  st_hash_matches(
    x,
    record[["content_hash"]],
    method = .st_recorded_hash_method(record[["hash_method"]])
  )
}

.st_rebuild_hash_vectors <- function(x) {
  if (!(is.atomic(x) || typeof(x) %in% c("list", "expression")) ||
      is.null(x) || isS4(x)) {
    return(x)
  }

  attrs <- attributes(x)
  attributes(x) <- NULL
  type <- typeof(x)
  rebuilt <- vector(type, length(x))

  # Allocate at the final size so R 4.5 cannot serialize a growth marker.
  if (type %in% c("list", "expression")) {
    rebuilt[] <- lapply(x, .st_rebuild_hash_vectors)
  } else if (type == "character") {
    rebuilt[] <- enc2utf8(x)
  } else {
    rebuilt[] <- x
  }

  attributes(rebuilt) <- lapply(attrs, .st_rebuild_hash_vectors)
  rebuilt
}

#' Stable SipHash-1-3 of code
#'
#' Computes a stable hash of R code (functions, expressions, or character vectors).
#' For functions, includes both formals (arguments) and body. Whitespace is
#' lightly normalized to reduce spurious differences. That means code changes which only
#' alter the number of spaces in strings (e.g. "a  b" vs "a b") will produce identical hashes.
#'
#' @section Normalization:
#' The code undergoes light normalization before hashing:
#' - Multiple spaces/tabs collapsed to single space
#' - Line endings normalized to `\n`
#' - This reduces false positives from formatting changes while preserving code structure
#'
#' @section What Gets Hashed:
#' - **Functions**: formals (argument list) + body (code)
#' - **Expressions/language**: deparsed code
#' - **Character vectors**: concatenated with newlines
#'
#' @param code A function, expression (language object), or character vector
#' @return Lowercase hex string (16 hex characters) from siphash13().
#' @noRd
st_hash_code <- function(code) {
  # Convert code to text representation
  if (is.function(code)) {
    # For functions: capture both argument structure and implementation
    fml <- formals(code)
    txt <- c(
      paste(deparse(fml), collapse = "\n"),
      paste(deparse(body(code)), collapse = "\n")
    )
  } else if (is.language(code)) {
    # For expressions/calls: deparse to text
    txt <- paste(deparse(code), collapse = "\n")
  } else {
    # For character: use as-is (concatenate if vector)
    txt <- paste(as.character(code), collapse = "\n")
  }

  # Light normalization to reduce formatting noise
  # Collapse multiple spaces/tabs to single space
  txt <- gsub("[ \t]+", " ", txt)
  # Normalize line endings (handle Windows \r\n and old Mac \r)
  txt <- gsub("\r\n?", "\n", txt, perl = TRUE)

  # Hash the normalized text
  secretbase::siphash13(txt)
}

#' SipHash-1-3 of a file (bytes on disk)
#'
#' Computes a hash of a file's contents by reading the file as raw bytes and
#' hashing them via `secretbase::siphash13()`. This is faster than reading the
#' file into R first because `secretbase` can stream the file directly.
#'
#' @section Use Cases:
#' - Detecting if an artifact file has been modified on disk
#' - Verifying file integrity across copies
#' - Checking if a file needs to be re-saved
#'
#' @section Note:
#' This hashes the file's raw bytes, not its R representation. If you save an
#' R object with `saveRDS()`, the file hash will change even if the object
#' content is the same (due to timestamps, compression variation, etc.). Use
#' `st_hash_obj()` for content-based hashing of R objects.
#'
#' @param path Character path to a file
#' @return Lowercase hex string (16 hex characters) from siphash13().
#' @noRd
st_hash_file <- function(path) {
  # secretbase::siphash13(file = ...) streams the file without loading into memory
  # This is more efficient than readBin() + hash for large files
  secretbase::siphash13(file = path)
}

#' Restore original object attributes after sanitization (internal)
#'
#' Reverse the transformations applied by st_sanitize_for_hash() to return
#' the object to its original user-facing form. This includes:
#' - Restoring data.table class if it was a data.table originally
#' - Restoring original row.names if they were preserved
#' - Removing internal stamp attributes
#'
#' @param res Object to restore (typically just read from disk)
#' @return The restored object with original attributes
#' @keywords internal
.st_restore_sanitized_object <- function(res) {
  # Attribute cleanup below uses data.table's by-reference setters.
  if (.st_is_dt(res)) {
    res <- data.table::copy(res)
  }
  if (!is.data.frame(res)) {
    # Only clean up stamp_sanitized for non-dataframes
    if (!is.null(attr(res, "stamp_sanitized"))) {
      attr(res, "stamp_sanitized") <- NULL
    }
    if (!is.null(attr(res, "st_original_format"))) {
      attr(res, "st_original_format") <- NULL
    }
    return(res)
  }

  # Step 1: Restore data.table class first (affects how we set attributes)
  if (
    !is.null(attr(res, "st_original_format")) &&
      "data.table" %in% attr(res, "st_original_format")
  ) {
    orig_class <- attr(res, "st_original_format")
    res <- as.data.table(res)
    data.table::setattr(res, "class", orig_class)
  }

  # Step 2: Restore original row.names
  if (!is.null(attr(res, "st_original_rownames"))) {
    orig_rn <- attr(res, "st_original_rownames")
    if (inherits(res, "data.table")) {
      setattr(res, "row.names", orig_rn)
    } else {
      attr(res, "row.names") <- orig_rn
    }
  }

  # Step 3: Clean up internal attributes
  attrs_to_remove <- c(
    "st_original_format",
    "st_original_rownames",
    "stamp_sanitized"
  )
  if (inherits(res, "data.table")) {
    for (attr_name in attrs_to_remove) {
      setattr(res, attr_name, NULL)
    }
  } else {
    for (attr_name in attrs_to_remove) {
      attr(res, attr_name) <- NULL
    }
  }

  res
}


# Original keys are restoration metadata, never inferred from rows or PKs.
.st_data_table_key <- function(x) {
  if (.st_is_dt(x)) return(unname(data.table::key(x)) %||% character())
  character()
}

.st_recorded_data_table_key <- function(meta) {
  if (!is.list(meta) || !is.list(meta$attrs) ||
      !"stamp_data_table" %in% names(meta$attrs)) return(NULL)
  descriptor <- meta$attrs$stamp_data_table
  if (!is.list(descriptor) || !is.numeric(descriptor$version) ||
      length(descriptor$version) != 1L || is.na(descriptor$version) ||
      descriptor$version != 1 || !"key" %in% names(descriptor)) {
    cli::cli_abort("Invalid or unsupported data.table key metadata.")
  }
  keys <- descriptor$key
  # Empty JSON arrays simplify differently from empty QS2 character vectors.
  if (is.list(keys) && !length(keys)) keys <- character()
  if (!is.character(keys) || anyNA(keys) || any(!nzchar(keys)) ||
      anyDuplicated(keys)) {
    cli::cli_abort("Invalid data.table key metadata: key names must be unique strings.")
  }
  unname(keys)
}

.st_restore_data_table_key <- function(res, meta, format) {
  if (!format %in% c("rds", "qs2")) return(res)
  keys <- .st_recorded_data_table_key(meta)
  if (is.null(keys)) return(res) # Legacy descriptor absent: do not invent a key.
  if (!.st_is_dt(res)) {
    cli::cli_abort("Recorded data.table key metadata requires a data.table result.")
  }
  if (any(!keys %in% names(res))) {
    cli::cli_abort("Recorded data.table key metadata refers to missing columns.")
  }
  if (length(keys)) {
    # Sort only a validation copy of key columns, never the returned object.
    ordered <- data.table::copy(res[, keys, with = FALSE])
    data.table::setattr(ordered, "sorted", NULL)
    data.table::setattr(ordered, "index", NULL)
    columns <- paste0("stamp_key_", seq_along(keys))
    data.table::setnames(ordered, columns)
    marker <- ".stamp_row_order"
    data.table::set(ordered, j = marker, value = seq_len(nrow(res)))
    data.table::setorderv(ordered, columns, na.last = FALSE)
    if (!identical(ordered[[marker]], seq_len(nrow(res)))) {
      cli::cli_abort("Recorded data.table key is inconsistent with row order; refusing to reorder rows.")
    }
  }
  if (identical(.st_data_table_key(res), keys)) return(res)
  res <- data.table::copy(res)
  data.table::setattr(res, "sorted", if (length(keys)) keys else NULL)
  res
}


# -------- Change detection via hashing --------------------------------

#' Check whether an artifact would change if saved now
#'
#' Compares the *current* object/code/file to the latest saved metadata
#' (from the sidecar) and reports if a change is detected.
#'
#' Omitted `x` leaves `details$content_changed` unchecked (`NA`); file and code
#' comparisons still follow their existing options. Explicit `x = NULL` is a
#' content comparison against `NULL`. This distinction also applies to
#' `st_changed_reason()` and `st_should_save()`. To retain the old behavior of
#' explicitly passing `x = NULL` to skip content comparison, omit `x` instead.
#'
#' For native RDS/QS2 artifacts and a supplied object, original data.table key
#' changes are reported separately as `details$metadata_changed`. The content
#' hash still excludes keys. `mode = "any"` includes metadata differences;
#' `mode = "content"` remains hash-only. Reasons report all detected components
#' and can include `"metadata"`, even when a different mode selects the flag.
#'
#' @param path Artifact path on disk.
#' @param x Current in-memory object for content comparison. Omit this argument
#'   to leave content unchecked. Explicitly supplying `x = NULL` compares the
#'   stored content with the R value `NULL`; it does not omit the comparison.
#' @param code Optional function/expression/character (for code comparison).
#' @param mode Which changes to check: "content", "code", "file", or "any".
#' @inheritParams st_init
#' @return A list: `list(changed = <lgl>, reason = <chr>, details = <named list>)`.
#'   `metadata_changed` is included when original data.table key state is relevant.
#' @examples
#' local({
#'   root <- tempfile("stamp-changed-")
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
#'   st_changed("values.rds", x = 1:3, mode = "content")
#'   st_changed("values.rds", x = 4:6, mode = "content")
#' })
#' @export
# Returns list(changed, reason, details)
st_changed <- function(
  path,
  x = NULL,
  code = NULL,
  mode = c("any", "content", "code", "file"),
  alias = NULL
) {
  mode <- match.arg(mode)

  # Normalize path
  norm <- .st_normalize_user_path(path, alias = alias, must_exist = FALSE)
  storage_path <- norm$storage_path
  rel_path <- norm$rel_path
  versioning_alias <- norm$alias

  # --- base cases
  if (!fs::file_exists(storage_path)) {
    return(list(
      changed = TRUE,
      reason = "missing_artifact",
      details = list(missing_artifact = TRUE)
    ))
  }

  meta <- tryCatch(
    st_read_sidecar(rel_path, alias = versioning_alias),
    error = function(e) NULL
  )
  if (is.null(meta)) {
    return(list(
      changed = TRUE,
      reason = "missing_meta",
      details = list(missing_meta = TRUE)
    ))
  }

  # --- compute components (only what we can)
  det <- list(content_changed = NA, code_changed = NA, file_changed = NA)

  if (!missing(x)) {
    det$content_changed <- !.st_recorded_hash_matches(x, meta)
    fmt <- meta$format %||% .st_guess_format(norm$logical_path) %||%
      st_opts("default_format", .get = TRUE)
    if (is.character(fmt) && length(fmt) == 1L && !is.na(fmt) &&
        fmt %in% c("rds", "qs2")) {
      recorded_key <- .st_recorded_data_table_key(meta)
      if (.st_is_dt(x) || !is.null(recorded_key)) {
        det$metadata_changed <- !identical(recorded_key %||% character(),
                                           .st_data_table_key(x))
      }
    }
  } else {
    det$content_changed <- NA
  }

  if (!is.null(code) && isTRUE(st_opts("code_hash", .get = TRUE))) {
    co_old <- meta$code_hash %||% NA_character_
    co_new <- st_hash_code(code)
    det$code_changed <- !identical(co_old, co_new)
  } else {
    det$code_changed <- NA
  }

  if (
    isTRUE(st_opts("store_file_hash", .get = TRUE)) && !is.null(meta$file_hash)
  ) {
    fh_old <- meta$file_hash %||% NA_character_
    fh_new <- st_hash_file(storage_path)
    det$file_changed <- !identical(fh_old, fh_new)
  } else {
    det$file_changed <- NA
  }

  # --- collapse reason per mode
  picks <- switch(
    mode,
    content = isTRUE(det$content_changed),
    code = isTRUE(det$code_changed),
    file = isTRUE(det$file_changed),
    any = any(
      isTRUE(det$content_changed),
      isTRUE(det$code_changed),
      isTRUE(det$file_changed),
      isTRUE(det$metadata_changed)
    )
  )

  # build reason string like "content+code", or "no_change"
  parts <- c(
    if (isTRUE(det$content_changed)) "content",
    if (isTRUE(det$code_changed)) "code",
    if (isTRUE(det$file_changed)) "file",
    if (isTRUE(det$metadata_changed)) "metadata"
  )
  reason <- if (length(parts)) paste(parts, collapse = "+") else "no_change"

  list(changed = isTRUE(picks), reason = reason, details = det)
}
