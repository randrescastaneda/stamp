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
#' names the files with an unresolved tie, no match, two copies of the current
#' note with another time or content, or a match that is not the latest by the
#' clock. That happens when a clock moved back, but also
#' when somebody put back an old note. A match gets save number 1. The next
#' save gets 2, or 1 if there was no match.
#'
#' Another store can be inside this one. When it is registered with
#' [st_init()], its files are left aside and `left_out` names its folder if it
#' holds versions. When it is not, its catalog or its state folder stops the
#' repair until it is registered with its own root. One case cannot be
#' recognized: a store that is not registered, lost its catalog and the lock
#' file of its catalog, and has a state folder that is not called `.stamp`.
#' That includes a copy made without its hidden folders. Its files would enter
#' this catalog, so register it first. Folders reached through a symbolic link
#' are not read and not reported.
#'
#' The ID of a version is made from the place of its file and from the content,
#' code and time in its note, so the repair can confirm these. When they do not
#' fit, the version stays listed and `notes_differ` names it with the field
#' `version_id`: a value changed, or somebody renamed or moved a folder. The ID
#' does not cover the size and the format, nor the number at the end of an ID
#' that stamp adds when two equal saves have the same time. The repair does not compare notes
#' with the data, so another possible size is taken as it is.
#'
#' With `st_opts(meta_format = "both")` each version has two copies of its note.
#' The repair compares them. When they differ it uses the one that fits the
#' version ID, else the JSON copy, and it takes a field that one copy lost from
#' the other. A field that no copy has is empty in the catalog, and
#' `notes_differ` names it. The repair does not change the notes, so
#' [st_read_sidecar()] can still refuse a damaged one.
#'
#' Two versions in a store never have the same ID, but copies do. When somebody copied the folder of a
#' file to another place in the store, the copies are left out as `copy of` the
#' original. Copies whose place does not end like the original one are left out
#' as `wrong location`. Move a copy out of the store before you save there. If
#' its place is the end of the original one, such as `x.rds` for `sub/x.rds`,
#' a save there stops with an error while the catalog leads from there to the
#' versions of the original, with or without a repair.
#'
#' The repair knows only what is in the store. When the whole folder of a file,
#' of an older version or of an older execution record is gone, the result does
#' not name it, even if another file still names it as a parent: pruning leaves
#' the same trace. When one of two copies of an ordinary note is gone, the
#' catalog says that only the other is left. A note with semantic values or an
#' execution request keeps the formats it requires. When
#' `current-execution.json` names a record that is missing, the repair stops,
#' because that record may hold the store ID. The name itself can be wrong too.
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
#' @section Parents:
#' A note records its parents by address and version ID. The address proves that
#' a parent is in this store when it is below the address of the store that the
#' same note records, and the current note of the same save does not record
#' another. Nothing else does: another store can have been at the present
#' address, and a copy of a store has the same version IDs.
#'
#' A version is not named for a parent that is proved, unless this store has the
#' version of that parent in another file. The repair then takes that file. For
#' any other parent, `parents_differ` names the version for these reasons:
#' * The address is relative. The working folder of the save is not known.
#' * The address starts with `~` and that of the store in the same note does not.
#'   `~` may have been the home folder of another person or computer.
#' * The address does not start with `~`, but one address of the store does, in
#'   any note or as it is registered now.
#' * The address is below the present address of the store, but the note records
#'   another.
#' * The current note of the same save records another address of the store.
#' * Neither another note nor the present address of the store confirms the
#'   address of the store in the note.
#' * The parent is outside the store, but its version is here, or other notes
#'   record its address as that of this store. This also happens in a copy of
#'   the store that the parent is in.
#'
#' When only the last reason applies, the parent stays outside. With any other
#' reason, the repair takes the file that has the version. When there is none,
#' it takes the file at that address in the store, or for a relative address the
#' file below the root. Else the parent stays outside. So a parent that was
#' outside can become a file of this store, for example in a copy of its store
#' that was registered with `~`. Check the versions that are named.
#'
#' Any other parent outside the store is not named. When a note is damaged so that
#' it records the present address of the store, only the current note of the same
#' save, another note or the version of the parent can show it.
#'
#' The repair writes only the catalog. Without requests, [st_is_stale()] and
#' plans with `mode = "strict"` read `parents.json` itself, so they do not see the
#' parents of a version that lost it. In a store that moved, they and other plans
#' without requests still use the old addresses, with or without a repair.
#'
#' @return Invisibly, a list with `written` (whether the catalog was written),
#'   counts of `files`, `versions` and `parents` (parent links), `store_id`
#'   (or `NULL`), `backup` (path or `NA`), and four data tables. File names
#'   are relative to the store.
#'   * `left_out` gives the file, version ID and reason for each omission. For
#'     another store inside this one it gives the folder and no version ID.
#'     Files saved inside the state folder are left out as `unexpected place`.
#'     A file whose versions are all gone has no version ID and the reason
#'     `no saved versions`. [st_load()] can still read its current data.
#'   * `uncertain` gives the file and reason when the newest save is uncertain.
#'   * `parents_differ` gives the file and version ID when `parents.json`
#'     disagrees with the note, or one of them is damaged or missing. The repair uses
#'     `parents.json` unless it is missing or damaged. If both are damaged, it
#'     uses what can be read of `parents.json`, or of the note when nothing can.
#'     A parent that only the other list still has is then lost. It also names
#'     a version with a parent that the repair could not confirm. See the
#'     section on parents.
#'   * `notes_differ` gives the file, the version ID and the names of the
#'     fields that differ between the two copies of a note, or that a note
#'     lost. A value that cannot be right, such as a size below zero, counts as
#'     lost. A format that is not in [st_formats()] is named but kept.
#' @examples
#' \dontrun{
#' preview <- st_rebuild_catalog()
#' preview$left_out
#' preview$uncertain
#' preview$parents_differ
#' preview$notes_differ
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
  if (nrow(result$notes_differ)) {
    cli::cli_warn("Some notes lost a field or have copies that differ. See {.field notes_differ}.")
  }
  invisible(list(written = !dry_run, files = files, versions = versions,
    parents = parents, store_id = catalog$store_id, left_out = result$left_out,
    uncertain = result$uncertain, parents_differ = result$parents_differ,
    notes_differ = result$notes_differ,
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

# Each file with records names its newest one. A name without its record means
# that a committed record was lost, and with it perhaps the store ID.
.st_check_current_records <- function(paths, markers) {
  pointers <- paths[.st_fold_path(basename(paths)) == "current-execution.json" &
    .st_fold_path(basename(dirname(paths))) != "current-execution.json"]
  markers <- .st_fold_path(markers)
  for (pointer in setdiff(pointers, dirname(paths))) {
    records <- paste0(.st_fold_path(dirname(pointer)), "/executions/")
    id <- .st_recover_note(pointer)$meta$id
    found <- if (.st_proof_string(id)) {
      paste0(records, .st_fold_path(id), "/committed") %in% markers
    } else any(startsWith(markers, records))
    if (!found) {
      cli::cli_abort(c(
        "The execution record that {.file {pointer}} names is missing.",
        "i" = "It may hold the ID of the store. Put it back from a copy. If it
               is lost, or if that file itself is wrong, delete that file to
               repair the catalog without it."
      ))
    }
  }
}

# The facts of a note that are absent or cannot be right. stamp always writes
# these fields. Only the code can have no hash. A time that cannot be read
# would let a policy by days delete the version.
.st_lost_fields <- function(meta) {
  text <- function(field, pattern) {
    .st_proof_string(meta[[field]]) && grepl(pattern, meta[[field]])
  }
  hash <- "^[0-9a-f]{16}$"
  size <- meta$size_bytes
  no_code <- "code_hash" %in% names(meta) &&
    (!length(meta$code_hash) || is.na(meta$code_hash))
  right <- c(
    created_at = text("created_at", "^[0-9T:-]{19}([.][0-9]+)?Z$") && {
      # R turns 60 seconds into the next minute, so write the time back.
      second <- substr(meta$created_at, 1L, 19L)
      parsed <- .st_parse_utc_times(paste0(second, "Z"))
      identical(format(parsed, "%Y-%m-%dT%H:%M:%S", tz = "UTC"), second)
    },
    format = .st_proof_string(meta$format) && meta$format %in% st_formats(),
    size_bytes = is.numeric(size) && length(size) == 1L &&
      is.finite(size) && size >= 0 && size == trunc(size),
    content_hash = text("content_hash", hash),
    code_hash = no_code || text("code_hash", hash),
    parents = "parents" %in% names(meta)
  )
  names(right)[!right]
}

# The ID of a version is the hash of the ID of its file and the content, code
# and time in its note (see .st_catalog_new_entry()), so it confirms them.
.st_fits_version_id <- function(meta, version_id, file_ids) {
  value <- function(x) if (length(x)) as.character(x) else NA_character_
  facts <- paste(value(meta$content_hash), value(meta$code_hash),
    value(meta$created_at), sep = "|")
  hashes <- vapply(paste(file_ids, facts, sep = "|"), secretbase::siphash13,
    character(1))
  sub("-[0-9]{10}$", "", version_id) %in% hashes
}

# The address of the store that a note records: its path without the place of
# the file in the store.
.st_recorded_root <- function(path, norm) {
  if (!.st_proof_string(path) || !.st_same_artifact_location(path, norm)) {
    return(NA_character_)
  }
  path <- .st_fold_path(chartr("\\", "/", path))
  substr(path, 1L, nchar(path) - nchar(norm$rel_path))
}

# The IDs that a file can have: from its place in the store, or, in older
# releases, from the address that its notes record.
.st_possible_file_ids <- function(id, notes) {
  places <- unlist(lapply(notes, function(note) {
    if (.st_proof_string(note$meta$path)) note$meta$path
  }))
  places <- unique(c(places, if (length(places)) .st_norm_path(places)))
  unique(c(id, vapply(places, secretbase::siphash13, character(1),
    USE.NAMES = FALSE)))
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
    }
    lost <- .st_lost_fields(meta)
    # A format can be one that this session does not know: name it, keep it.
    empty <- names(meta)[lengths(meta) == 0L]
    meta[intersect(c(setdiff(lost, "format"), empty), names(meta))] <- NULL
    list(meta = .st_sidecar_decode(meta), bytes = bytes, fields = lost)
  }, error = function(e) NULL)
  if (is.null(note) && !identical(as.numeric(length(bytes)),
      as.numeric(file.size(path)))) {
    cli::cli_abort("Cannot read {.file {path}}.")
  }
  note
}

# The parents as they were written, and whether the list was whole. The usual
# reader drops broken entries, so count them before.
.st_recover_parents <- function(parents) {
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
  list(parents = lapply(usable[single], lapply, as.character),
    whole = sum(single) == entries)
}

# Which of the facts that the catalog takes from a note differ in two copies.
.st_note_differences <- function(a, b) {
  value <- function(x) {
    if (!is.atomic(x) || length(x) != 1L || is.na(x)) return(NA_character_)
    # One copy can hold a whole number and the other the same as a decimal.
    as.character(if (is.numeric(x)) as.numeric(x) else x)
  }
  fields <- c("path", "created_at", "content_hash", "code_hash", "format",
    "size_bytes")
  same <- vapply(fields, function(field) {
    identical(value(a[[field]]), value(b[[field]]))
  }, logical(1))
  formats <- function(meta) {
    if (.st_sidecar_is_modern(meta)) meta$attrs$stamp$sidecars
  }
  parents <- identical(.st_recover_parents(a$parents),
    .st_recover_parents(b$parents))
  c(fields[!same], if (!parents) "parents",
    if (!identical(formats(a), formats(b))) "sidecars")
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
    # Unlike paste0(), file.path() gives nothing for no paths.
    inside <- startsWith(.st_fold_path(file.path(paths, "")),
      paste0(.st_fold_path(folder), "/"))
    held <- any(grepl("/versions/", substring(paths[inside], nchar(prefix)),
      ignore.case = TRUE))
    paths <<- paths[!inside]
    held
  }
  # Only a registered store can be left aside: its root is known.
  aliases <- st_alias_list()
  registered <- function(folders) {
    paths[.st_fold_path(paths) %in% .st_fold_path(expand(folders))]
  }
  states <- registered(c(cfg$stamp_path, aliases$stamp_path))
  others <- registered(aliases$root)
  others <- others[vapply(others, drop, logical(1))]
  # Every version and every saved file here must end in the catalog or in
  # `left_out`, whatever the rules below make of the folders around it. The
  # records count too, wherever they are: they hold the store ID.
  notes_of <- function(folder) {
    file.path(folder, "stmeta", paste0(basename(folder), ".stmeta"))
  }
  is_saved <- function(folder) {
    base <- .st_fold_path(notes_of(folder))
    every <- .st_fold_path(paths)
    paste0(base, ".json") %in% every | paste0(base, ".qs2") %in% every
  }
  saved_files <- unique(dirname(paths[.st_fold_path(basename(paths)) ==
    "stmeta"]))
  saved_files <- saved_files[saved_files %in% paths & is_saved(saved_files)]
  markers <- paths[grepl("/executions/[^/]+/COMMITTED$",
    substring(paths, nchar(prefix)), ignore.case = TRUE)]
  markers <- markers[!dir.exists(markers)]
  .st_check_current_records(paths, markers)
  held <- dirname(paths[grepl("/versions/[^/]+/artifact$",
    substring(paths, nchar(prefix)), ignore.case = TRUE)])
  for (state in states) drop(state)
  others <- data.table(file = substring(others, nchar(prefix) + 1L),
    version_id = NA_character_, reason = "inside another store")
  # Any other state folder belongs to a store whose root is not known: the
  # folder can have any name and depth. Taking the files of that store into
  # this one would let a pruning here delete them, so never guess the root.
  called <- .st_fold_path(basename(paths))
  has <- function(name) {
    .st_fold_path(file.path(paths, name)) %in% .st_fold_path(paths)
  }
  # st_init() makes these two folders. Without them, a folder that only shares
  # the name this store chose is an ordinary one.
  unknown <- called == ".stamp" |
    (called == .st_fold_path(basename(cfg$state_dir)) & has("temp") &
      has("logs"))
  # The catalog and its lock mark a state folder, whatever its name. A saved
  # file called catalog or catalog.qs2 has a folder with files of that name.
  marks <- called %in% c("catalog.qs2", "catalog.lock", "catalog.lock.lock") &
    !paths %in% dirname(paths) &
    called != .st_fold_path(basename(dirname(paths))) &
    !dirname(paths) %in% c(saved_files, dirname(dirname(held))) &
    !.st_fold_path(dirname(paths)) %in%
      .st_fold_path(expand(aliases$stamp_path))
  unknown <- unique(c(paths[unknown], dirname(paths[marks])))
  if (length(unknown)) {
    cli::cli_abort(c(
      "There is another store inside this one. Its state folder is {.file {unknown}}.",
      "i" = "Register it first with {.fn st_init}, with its own alias,
             {.arg state_dir} and {.arg root} (the folder that its files are
             in), so that they are left aside. If no store is there, move that
             folder out."
    ))
  }
  # One name can have capitals in one place and not in another. Return the
  # spelling of the drive, or NA when the file is absent.
  known <- .st_fold_path(paths)
  found <- function(path) paths[match(.st_fold_path(path), known)]
  catalog <- .st_catalog_empty()
  relative <- substring(paths, nchar(prefix) + 1L)
  catalog$store_id <- .st_recover_store_id(markers)
  dirs <- paths[grepl("/versions/[^/]+$", relative, ignore.case = TRUE)]
  # A stray file is not a version folder, but one that lost its files is.
  full <- dirs %in% dirname(paths)
  full[!full] <- dir.exists(dirs[!full])
  dirs <- dirs[full & is.na(found(file.path(dirs, "stmeta")))]
  missed <- setdiff(held, dirs)
  bare <- setdiff(saved_files, dirname(dirname(c(dirs, missed))))
  others <- rbind(others, data.table(
    file = substring(c(dirname(dirname(missed)), bare), nchar(prefix) + 1L),
    version_id = c(basename(missed), rep(NA_character_, length(bare))),
    reason = rep(c("unexpected place", "no saved versions"),
      c(length(missed), length(bare)))
  ))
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
  copies <- function(notes, i) {
    list(json = .st_recover_note(notes$json[i]),
      qs = .st_recover_note(notes$qs[i]))
  }
  # The JSON note counts, unless only the qs2 one says when and where, or
  # `fits` the version. A field that one copy lost comes from the other.
  # `fields` names what differs, or what is in no copy.
  choose <- function(copies, norm, fits = function(note) TRUE) {
    json <- copies$json
    qs <- copies$qs
    if (is.null(json) || is.null(qs)) return(json %||% qs)
    usable <- function(note) {
      .st_proof_string(note$meta$created_at) &&
        .st_same_artifact_location(note$meta$path, norm)
    }
    use_qs <- usable(qs) && (!usable(json) || (fits(qs) && !fits(json)))
    note <- if (use_qs) qs else json
    other <- if (use_qs) json else qs
    if (!usable(note)) return(note)
    missing <- intersect(note$fields, other$fields)
    doubtful <- setdiff(note$fields, other$fields)
    note$fields <- .st_note_differences(note$meta, other$meta)
    lost <- vapply(note$fields, function(field) {
      field %in% doubtful || !length(note$meta[[field]]) ||
        !length(other$meta[[field]])
    }, logical(1))
    note$conflicts <- note$fields[!lost]
    for (field in note$fields[lost]) {
      if (field %in% doubtful || !length(note$meta[[field]])) {
        note$meta[[field]] <- other$meta[[field]]
      }
    }
    note$fields <- union(note$fields, missing)
    note
  }
  live <- notes(notes_of(files))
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
    current <- choose(copies(live, k), norm)
    unsure <- any(c("created_at", "content_hash") %in% current$conflicts)
    found_notes <- lapply(group, function(i) if (data[i]) copies(saved, i))
    file_ids <- .st_possible_file_ids(ids[k],
      c(unlist(found_notes, recursive = FALSE), list(current)))
    for (i in group) {
      fits <- function(note) {
        .st_fits_version_id(note$meta, basename(dirs[i]), file_ids)
      }
      note <- choose(found_notes[[match(i, group)]], norm, fits)
      meta <- note$meta
      reason <- if (!data[i]) {
        "missing data file"
      } else if (is.na(saved$json[i]) && is.na(saved$qs[i])) {
        "missing note"
      } else if (is.null(meta)) {
        "damaged note"
      } else if (!.st_proof_string(meta$created_at)) {
        "missing or damaged save time"
      } else if (!.st_same_artifact_location(meta$path, norm)) {
        "wrong location"
      }
      row <- list(file = relative[k], version_id = basename(dirs[i]),
        reason = reason %||% NA_character_)
      rows[[i]] <- row
      if (!is.null(reason)) next

      # When a lost fact is named already, the ID cannot fit.
      facts <- c("created_at", "content_hash", "code_hash")
      if (!any(facts %in% note$fields) && !fits(note)) {
        note$fields <- c(note$fields, "version_id")
      }

      # Use the other list when one is damaged. With both damaged, keep what
      # can be read, as a save does with an incomplete list.
      original <- .st_recover_parents(meta$parents)
      written <- original
      if (!is.na(parents[i])) {
        file <- .st_recover_note(parents[i])
        written <- if (is.null(file)) {
          list(parents = list(), whole = FALSE)
        } else .st_recover_parents(file$meta)
      }
      # A save with parents writes both lists, so a missing one was lost.
      different <- !original$whole || !identical(original, written) ||
        (is.na(parents[i]) && length(original$parents) > 0L)
      use_note <- !written$whole &&
        (original$whole || !length(written$parents))
      selected <- if (use_note) original$parents else written$parents
      if (length(selected)) {
        links[[i]] <- list(
          path = vapply(selected, `[[`, character(1), "path"),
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
        fields = toString(note$fields), unsure = unsure,
        root = .st_recorded_root(meta$path, norm),
        live_root = .st_recorded_root(current$meta$path, norm),
        own = .st_fits_version_id(meta, basename(dirs[i]), ids[k]),
        matches = .st_proof_string(meta$content_hash) &&
          identical(meta$created_at, current$meta$created_at) &&
          identical(meta$content_hash, current$meta$content_hash),
        exact = identical(note$bytes, current$bytes)))
    }
  }
  # The registered root can start with `~`, and identifiers count from it.
  identify <- function(place, path) {
    path <- ifelse(is.na(place), path, file.path(cfg$root, place))
    vapply(path, .st_artifact_id, character(1), alias = alias,
      catalog = catalog, USE.NAMES = FALSE)
  }
  roots <- unique(.st_fold_path(c(prefix,
    paste0(sub("/+$", "", .st_normalize_path(cfg$root)), "/"))))
  .st_recovered_catalog(catalog, rows, links, others, roots, identify)
}

# Which file each parent of a version is, and whether evidence confirms it.
# `path` is the address of each parent and `known` the file in this store that
# has that version, or NA. `own` is the root in the note of the child. It is
# `disputed` when the current note of the same save has another, and `trusted`
# when any other note has it too. `recorded` are the roots in all notes.
.st_place_parents <- function(path, known, own, disputed, trusted, roots,
                              recorded, identify) {
  # A save keeps the address as the caller typed it.
  typed <- as.character(fs::path_norm(chartr("\\", "/", path)))
  relative <- !fs::is_absolute_path(typed)
  expand <- function(x) as.character(fs::path_norm(fs::path_expand(x)))
  below <- function(address, roots) {
    place <- rep(NA_character_, length(address))
    for (root in roots) {
      hit <- is.na(place) & startsWith(.st_fold_path(address), root)
      place[hit] <- substring(address[hit], nchar(root) + 1L)
    }
    place
  }
  # Only the root in the same note proves where a parent was: both were written
  # at the same time, and a damaged root holds no parent. The present address
  # proves nothing, for another store can have been here then.
  place <- below(typed, own)
  sure <- !relative & !is.na(place) & !disputed
  elsewhere <- below(expand(typed), c(roots, recorded,
    paste0(.st_fold_path(expand(recorded)), "/")))
  # With a root that is right, any other parent is outside the store. That is
  # certain when nothing else says that the parent is here. In a copy of the
  # store of that parent something does, so keep the link and name it. `~` is
  # the home folder of whoever saved, perhaps on another computer: with it in
  # only one of two addresses, they cannot be compared.
  tilde <- startsWith(typed, "~")
  home <- (tilde & !startsWith(own, "~")) |
    (!tilde & any(startsWith(c(own, recorded), "~")))
  outside <- !relative & is.na(place) & is.na(below(expand(typed), roots)) &
    trusted & !disputed & !home
  sure[outside & is.na(known) & is.na(elsewhere)] <- TRUE
  guess <- !relative & is.na(place) & !outside
  place[guess] <- elsewhere[guess]
  # The catalog counts a relative address from the working folder of the save,
  # which nobody wrote down, and the readers from the root of the store.
  place[relative] <- sub("^([.][.]/)+", "", typed[relative])

  # In one store the ID of a version belongs to one file, so it gives the best
  # guess and shows a wrong address. It proves nothing alone: a copy of another
  # store has the same IDs.
  fixed <- !is.na(known) & !outside
  sure[fixed] <- (sure & !is.na(place) &
    .st_fold_path(place) == .st_fold_path(known))[fixed]
  place[fixed] <- known[fixed]
  list(id = identify(place, path), sure = sure)
}

# `roots` are the address of the store, in full and as registered. `identify`
# gives the IDs of files from their place in it, or from their address when they
# are outside.
.st_recovered_catalog <- function(catalog, rows, links, others, roots,
                                  identify) {
  empty <- data.table(file = character(), version_id = character(),
    reason = character())
  versions <- rbindlist(c(list(empty), rows), fill = TRUE)
  # stamp never gives two versions the same ID, so one is in a copy that
  # somebody made by hand. The original is the one whose place the ID
  # confirms, else the deepest: a note records the whole place.
  if (any(is.na(versions$reason))) {
    own <- original <- row <- live_root <- NULL
    versions[, row := .I]
    first <- versions[is.na(reason)][order(-own, -nchar(file))]
    first[, original := file[1L], by = version_id]
    copied <- first[file != original]
    set(versions, copied$row, "reason", paste("copy of", copied$original))
    links[copied$row] <- list(NULL)

    # Two notes that record one address of the store confirm it, unless the
    # current note is of the same save and records another.
    here <- first[file == original]
    recorded <- c(roots, here$root, here[!duplicated(file), live_root])
    seen <- table(recorded[!is.na(recorded)])
    recorded <- names(seen)[order(-nchar(names(seen)))]
    for (i in which(lengths(links) > 0L)) {
      link <- links[[i]]
      own <- versions$root[i]
      disputed <- versions$matches[i] && !is.na(versions$live_root[i]) &&
        versions$live_root[i] != own
      parent <- .st_place_parents(link$path,
        known = here$file[match(link$parent_version_id, here$version_id)],
        own = own, disputed = disputed, trusted = seen[[own]] > 1L, roots,
        recorded, identify)
      links[[i]]$parent_artifact_id <- parent$id
      if (!all(parent$sure)) set(versions, i, "different", TRUE)
    }
  }
  left_out <- rbind(others,
    versions[!is.na(versions$reason), names(empty), with = FALSE])
  good <- versions[is.na(versions$reason)]
  uncertain <- empty[, .(file, reason)]
  different <- empty[, .(file, version_id)]
  notes <- empty[, .(file, version_id, fields = reason)]
  if (nrow(good)) {
    different <- good[which(good$different), .(file, version_id)]
    notes <- good[nzchar(good$fields), .(file, version_id, fields)]
    # A number counts only after the last unnumbered row of its file.
    setorderv(good, c("file", "matches", "exact", "version_id"))
    matches <- exact <- reason <- NULL
    last <- good[, {
      count <- sum(matches & (exact == exact[.N]))
      why <- if (!count) "no matching live note" else if (count > 1L) {
        "several matching notes"
      } else if (unsure[1L]) {
        "the two copies of the live note differ"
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
    links <- rbindlist(c(list(catalog$parents_index), links), fill = TRUE)
    catalog$parents_index <- links[, names(catalog$parents_index), with = FALSE]
  }
  list(catalog = catalog, left_out = left_out, uncertain = uncertain,
    parents_differ = different, notes_differ = notes)
}
