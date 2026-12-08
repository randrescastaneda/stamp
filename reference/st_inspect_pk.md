# Inspect primary-key of an artifact from its sidecar

Read the sidecar for `path` and return the recorded primary-key column
names. If no sidecar or pk information is present, returns
`character(0)`.

## Usage

``` r
st_inspect_pk(path)
```

## Arguments

- path:

  Path to the artifact file.

## Value

Character vector of primary-key column names (may be length 0).

## Examples

``` r
local({
  root <- tempfile("stamp-pk-")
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
  st_save(data.frame(id = 1:3), "table.rds", pk = "id", verbose = FALSE)
  st_inspect_pk("table.rds")
})
#> [1] "id"
```
