# Get the latest version_id for an artifact path

Get the latest version_id for an artifact path

## Usage

``` r
st_latest(path, alias = NULL)
```

## Arguments

- path:

  file or directory path

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

A character version ID, or `NA_character_` if no version is recorded.

## Examples

``` r
local({
  root <- tempfile("stamp-latest-")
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
  st_latest("values.rds")
  st_save(1:3, "values.rds", verbose = FALSE)
  st_latest("values.rds")
})
#> [1] "087428433a10b298"
```
