# List children (reverse lineage) of an artifact

Finds artifacts that depend on `path` (i.e., that record it in their
`parents.json` snapshots). If `version_id` is given, matches only that
specific parent version; otherwise, any parent version of `path`.

## Usage

``` r
st_children(path, version_id = NULL, depth = 1L, alias = NULL)
```

## Arguments

- path:

  Character path to the parent artifact.

- version_id:

  Optional version id of `path` to match. Default: any.

- depth:

  Integer depth \>= 1. Use `Inf` to recurse fully.

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

`data.frame` with columns: `level`, `child_path`, `child_version`,
`parent_path`, `parent_version`.

## Examples

``` r
local({
  root <- tempfile("stamp-children-")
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
  st_children("input.rds", version_id = parent$version_id)
})
#>                                              child_path    child_version
#> 1 /tmp/RtmpZmTDOA/stamp-children-1c814cf62057/total.rds 056e8bb13d763a34
#>                                             parent_path   parent_version level
#> 1 /tmp/RtmpZmTDOA/stamp-children-1c814cf62057/input.rds a445fd5636b959d5     1
```
