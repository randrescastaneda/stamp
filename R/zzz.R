# zzz.R - run-time hooks (package-local state only)

.seed_extmap <- function() {
  # Seed mapping from canonical defaults table (idempotent)
  for (i in seq_len(nrow(.st_extmap_defaults))) {
    ext <- tolower(.st_extmap_defaults$ext[i])
    fmt <- .st_extmap_defaults$format[i]
    if (!rlang::env_has(.st_extmap_env, ext)) {
      rlang::env_poke(.st_extmap_env, ext, fmt)
    }
  }
}

# Canonical extension -> logical format mapping (maintainer-visible)
.st_extmap_defaults <- data.frame(
  ext = c("qs2", "rds", "csv", "fst", "json"),
  format = c("qs2", "rds", "csv", "fst", "json"),
  desc = c(
    "New qs2 binary format (uses package 'qs2')",
    "R serialized RDS",
    "Comma-separated values (data.table::fread/fwrite)",
    "fst columnar format (package 'fst')",
    "JSON sidecars / small objects"
  ),
  stringsAsFactors = FALSE,
  row.names = NULL
)

# Accessor for maintainers to inspect the canonical mapping table
st_extmap_defaults <- function() {
  .st_extmap_defaults
}

# Diagnostic report comparing defaults vs runtime mapping
st_extmap_report <- function() {
  defaults <- .st_extmap_defaults
  data.frame(
    ext = defaults$ext,
    default_format = defaults$format,
    current_format = vapply(
      defaults$ext,
      function(e) {
        if (rlang::env_has(.st_extmap_env, e)) {
          rlang::env_get(.st_extmap_env, e)
        } else {
          NA_character_
        }
      },
      FUN.VALUE = ""
    ),
    desc = defaults$desc,
    stringsAsFactors = FALSE,
    row.names = NULL
  )
}

.onLoad <- function(libname, pkgname) {
  st_opts_init_defaults()
  .seed_extmap()
  invisible()
}
