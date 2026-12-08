# Clear all builders (or only those for a given path)

Clear all builders (or only those for a given path)

## Usage

``` r
st_clear_builders(path = NULL)
```

## Arguments

- path:

  Optional character path; if provided, only builders for that path are
  removed.

## Value

Invisibly, `TRUE` after removing the selected registrations.

## Examples

``` r
local({
  path <- tempfile(fileext = ".rds")
  on.exit(st_clear_builders(path), add = TRUE)
  st_register_builder(path, function(path, parents) list(x = 1L))
  st_clear_builders(path)
  st_builders()
})
#> ✔ Registered builder for /tmp/RtmpZmTDOA/file1c8147f3115e.rds (default)
#> ✔ Cleared builders for /tmp/RtmpZmTDOA/file1c8147f3115e.rds
#> ✔ Cleared builders for /tmp/RtmpZmTDOA/file1c8147f3115e.rds
#> [1] path name
#> <0 rows> (or 0-length row.names)
```
