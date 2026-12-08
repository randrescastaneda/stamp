# Inspect parent staleness or requested artifact currentness

With no request, inspect committed parents.json for the latest snapshot
and determine whether any parent advanced. With a complete request,
validate durable proof, prerequisites and failure precedence without
executing work.

## Usage

``` r
st_is_stale(path, alias = NULL, request = NULL)
```

## Arguments

- path:

  Character path to the artifact to inspect.

- alias:

  Optional stamp alias to target a specific stamp folder.

- request:

  Optional complete calculation request. NULL preserves legacy
  parent-only inspection. A verified matching success returns FALSE;
  eligible work returns TRUE; blocked proof raises
  `stamp_blocked_request` with `decision = "blocked"` and a precise
  `reason`. See
  [`st_plan_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_plan_rebuild.md)
  for the request schema. This function neither invokes builders nor
  writes state.

## Value

Logical scalar. With no request, `TRUE` if any parent advanced,
otherwise `FALSE`. Request-aware calls never report blocked work as
current.

## Examples

``` r
local({
  root <- tempfile("stamp-stale-")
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
  st_is_stale("total.rds")
  st_save(4:6, "input.rds", verbose = FALSE)
  st_is_stale("total.rds")
})
#> [1] TRUE
```
