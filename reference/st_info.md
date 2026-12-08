# Inspect an artifact's current status (sidecar + catalog + snapshot location)

Inspect an artifact's current status (sidecar + catalog + snapshot
location)

## Usage

``` r
st_info(path, alias = NULL)
```

## Arguments

- path:

  Artifact path

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

A named list with fields:

- sidecar: sidecar list (or NULL)

- catalog: list(latest_version_id, n_versions)

- snapshot_dir: absolute path to latest version dir (or NA)

- parents: list(...) parsed from latest version's parents.json (if any)

## Examples

``` r
local({
  root <- tempfile("stamp-info-")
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
  info <- st_info("values.rds")
  info$catalog
  info$sidecar$content_hash
})
#> [1] "7b70c4b5fae18be3"
```
