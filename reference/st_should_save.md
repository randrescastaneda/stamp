# Decide if a save should proceed given current st_opts() Uses versioning policy and code-change rule.

Decide if a save should proceed given current st_opts() Uses versioning
policy and code-change rule.

## Usage

``` r
st_should_save(
  path,
  x = NULL,
  code = NULL,
  alias = NULL,
  request = NULL,
  semantic_schema = NULL,
  metadata = list()
)
```

## Arguments

- path:

  Artifact path on disk.

- x:

  Current in-memory object for content comparison. Omit this argument to
  leave content unchecked. Explicitly supplying `x = NULL` compares the
  stored content with the R value `NULL`; it does not omit the
  comparison.

- code:

  Optional function/expression/character (for code comparison).

- alias:

  Optional stamp alias to target a specific stamp folder.

- request:

  Optional complete requested proof for the supplied result. Invalid or
  incomparable proof raises `stamp_blocked_request` before writes. This
  is a save comparator, not permission to skip builder execution or a
  replacement for durable failure gates in
  [`st_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_rebuild.md).

- semantic_schema:

  Optional named semantic field descriptors.

- metadata:

  Named metadata list supplying declared semantic values.

## Value

A list with `save` and `reason`. Request-aware results additionally
contain `latest_version_id` (a validated character pin on skip,
otherwise a character pin or `NA_character_`) and `decision` (`"run"` or
`"skip"`). Blocked requests raise `stamp_blocked_request` carrying
`decision = "blocked"` and `reason`, never a successful result/output
pin. NULL request preserves the legacy return shape.

## Examples

``` r
local({
  root <- tempfile("stamp-should-save-")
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
  st_should_save("values.rds", x = 1:3)
  st_save(1:3, "values.rds", verbose = FALSE)
  st_should_save("values.rds", x = 1:3)
  st_should_save("values.rds", x = 4:6)
})
#> $save
#> [1] TRUE
#> 
#> $reason
#> [1] "content"
#> 
```
