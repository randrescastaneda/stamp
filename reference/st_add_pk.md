# Add or repair primary-key metadata in an artifact sidecar

Update the artifact sidecar for `path` to include primary-key metadata
(`pk` element). The artifact file itself is not rewritten. By default
the function validates the provided keys against the current on-disk
artifact (and optionally checks uniqueness). Use `validate = FALSE` to
skip validation and perform a pure metadata update.

## Usage

``` r
st_add_pk(path, keys, validate = TRUE, check_unique = FALSE)
```

## Arguments

- path:

  Path to the artifact file whose sidecar will be updated. Can be an
  absolute path or relative path.

- keys:

  Character vector of column names to set as the primary key.

- validate:

  Logical; when `TRUE` validate keys against the on-disk data.

- check_unique:

  Logical; when `TRUE` assert that the keys uniquely identify rows in
  the on-disk data (if `validate = TRUE`).

## Value

Invisibly returns the character vector of keys recorded.

## Examples

``` r
local({
  root <- tempfile("stamp-add-pk-")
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
  st_save(data.frame(id = 1:3), "table.rds", verbose = FALSE)
  st_opts(warn_missing_pk_on_load = FALSE)
  st_add_pk("table.rds", "id", check_unique = TRUE)
  st_inspect_pk("table.rds")
})
#> ✔ stamp options updated
#>   warn_missing_pk_on_load = "FALSE"
#> ✔ stamp options updated
#>   require_pk_on_load = "FALSE"
#> ✔ Loaded [rds] ← /tmp/RtmpeAZs6Q/stamp-add-pk-1c312a5f34ce/table.rds
#> ✔ Recorded primary key for table.rds --> id
#> ✔ stamp options updated
#>   require_pk_on_load = "FALSE"
#> [1] "id"
```
