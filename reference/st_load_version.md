# Load a specific version of an artifact

Load a previously committed snapshot for an artifact identified by
`path` and `version_id`. The artifact file for the requested version is
read from the version snapshot directory using the format-specific read
handler registered in the package. This is useful for inspecting or
restoring historical versions of artifacts.

## Usage

``` r
st_load_version(path, version_id, verbose = TRUE, ..., alias = NULL)
```

## Arguments

- path:

  Character path to the artifact (same value used with
  `st_save`/`st_load`).

- version_id:

  Character version identifier (as returned by `st_save` or present in
  the catalog).

- verbose:

  Logical; if TRUE (default), print informational messages.

- ...:

  Additional arguments forwarded to the format's read function (e.g.
  `read` options).

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

The object produced by the format-specific read handler (typically an R
object loaded from disk).

## Details

The function will abort if the requested version snapshot does not exist
or if there is no registered format handler for the artifact's format.
When available, snapshot sidecar metadata selects the reader
independently of the current default format. With
`st_opts(verify_on_load = TRUE)`, recorded file and content hashes are
checked and mismatches warn when `verbose = TRUE`. This does not apply
the live loader's mutable PK/schema/domain annotations. If no readable
metadata identifies a modern snapshot, unavailable or unreadable
metadata permits data recovery using the path extension or default
format. This does not certify execution proof or repair historical
metadata; exact pinned metadata and execution-proof readers still fail
closed on damaged proof. Any readable modern marker requires strict
exact snapshot metadata validation. Live metadata updates from
[`st_add_pk()`](https://randrescastaneda.github.io/stamp/reference/st_add_pk.md)
do not modify previously committed snapshots.

Native RDS/QS2 snapshots use only their own recorded original data.table
key descriptor. No key is inferred from live metadata, PKs or sorted
rows. Invalid or row-order-inconsistent descriptors abort without
reordering the returned data; legacy snapshots without descriptors
retain their previous behavior.

## Examples

``` r
local({
  root <- tempfile("stamp-load-version-")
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
  first <- st_save(1:3, "values.rds", verbose = FALSE)
  st_save(4:6, "values.rds", verbose = FALSE)
  st_load_version("values.rds", first$version_id, verbose = FALSE)
})
#> [1] 1 2 3
```
