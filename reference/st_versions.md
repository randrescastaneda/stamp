# List versions for an artifact path

Return a table of recorded versions for the artifact identified by
`path` from the catalog. When `data.table` is available the result is a
`data.table`; otherwise a base `data.frame` is returned. The table
contains one row per recorded version with the columns described below.
Rows are ordered by `created_at` descending.

## Usage

``` r
st_versions(path, alias = NULL)
```

## Arguments

- path:

  file or directory path

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

A `data.frame` or `data.table` with columns:

- version_id:

  Character version identifier.

- artifact_id:

  Character artifact identifier (hashed).

- content_hash:

  Character content hash for the version (may be NA).

- code_hash:

  Character code hash for the version (may be NA).

- size_bytes:

  Numeric size of the stored artifact in bytes.

- created_at:

  Character ISO8601 timestamp when the version was recorded.

- sidecar_format:

  Character sidecar format present: "json", "qs2", "both", or "none".

An empty table is returned when no versions exist for the given path.

## Examples

``` r
local({
  root <- tempfile("stamp-versions-")
  old_opts <- st_opts_get()
  old_alias <- st_alias_get()
  on.exit({
    suppressMessages(do.call(st_opts, old_opts))
    if (!is.null(old_alias)) {
      st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
    }
    unlink(root, recursive = TRUE)
  }, add = TRUE)
  st_opts_reset()
  st_init(root, verbose = FALSE)
  st_save(1:3, "values.rds", verbose = FALSE)
  st_save(4:6, "values.rds", verbose = FALSE)
  versions <- st_versions("values.rds")
  versions[, c("version_id", "size_bytes", "created_at"), with = FALSE]
})
#>          version_id size_bytes                  created_at
#>              <char>      <num>                      <char>
#> 1: 5d84a0ff52126a59        122 2026-12-08T18:35:25.336206Z
#> 2: 66270cadea54776d        121 2026-12-08T18:35:25.320097Z
```
