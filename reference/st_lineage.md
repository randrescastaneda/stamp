# Show immediate or recursive parents for an artifact

Show immediate or recursive parents for an artifact

## Usage

``` r
st_lineage(path, depth = 1L, alias = NULL)
```

## Arguments

- path:

  Artifact path (child)

- depth:

  Integer depth \>= 1. Use Inf to walk recursively.

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

A data.frame with columns `level`, `child_path`, `child_version`,
`parent_path` and `parent_version`. It is empty if no parents are
recorded.

## Examples

``` r
local({
  root <- tempfile("stamp-lineage-")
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
  parent <- st_save(1:3, "input.rds", verbose = FALSE)
  st_save(6L, "total.rds", verbose = FALSE,
          parents = list(list(path = parent$path,
                              version_id = parent$version_id)))
  st_lineage("total.rds")
})
#>   level                                           child_path    child_version
#> 1     1 /tmp/RtmpZmTDOA/stamp-lineage-1c817c8e4f34/total.rds d1e4e063ac14803d
#>                                            parent_path   parent_version
#> 1 /tmp/RtmpZmTDOA/stamp-lineage-1c817c8e4f34/input.rds 21dc38ac7650d650
```
