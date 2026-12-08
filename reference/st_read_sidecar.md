# Read current or exact historical sidecar metadata

Read the sidecar metadata for a file if it exists, returning `NULL` when
no sidecar file is present. Preference order is JSON first, then QS2.
Modern metadata restores declared semantic fields to their original R
types and validates both sidecars when both were required. Legacy
JSON-first reads do not reinterpret arbitrary descriptive lists as
semantic/execution proof.

## Usage

``` r
st_read_sidecar(rel_path, alias = NULL, version_id = NULL)
```

## Arguments

- rel_path:

  Character relative path from alias root, or an absolute path. If an
  absolute path is provided, it will be normalized to a relative path.

- alias:

  Optional alias. If `NULL` and an absolute path is provided, the alias
  will be auto-detected from the path.

- version_id:

  Optional exact version identifier. Reads only that retained snapshot
  and errors if its artifact or required sidecars are unavailable. There
  is no fallback to current metadata. NULL keeps the current reader. No
  artifact format reader is called; metadata parsing is data-free.

## Value

A metadata list, with typed declared semantic fields for modern
sidecars. Legacy metadata remains in its original reader representation.
A current read with no sidecar returns NULL; explicit unavailable
versions or inconsistent modern envelopes error.

## Examples

``` r
local({
  root <- tempfile("stamp-sidecar-")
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
  saved <- st_save(1:3, "values.rds", metadata = list(label = "Example"),
                   verbose = FALSE)
  st_read_sidecar("values.rds")$label
  st_read_sidecar("values.rds", version_id = saved$version_id)$content_hash
})
#> [1] "7b70c4b5fae18be3"
```
