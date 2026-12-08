# Explain why an artifact would change

Explain why an artifact would change

## Usage

``` r
st_changed_reason(
  path,
  x = NULL,
  code = NULL,
  mode = c("any", "content", "code", "file"),
  alias = NULL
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

- mode:

  Which changes to check: "content", "code", "file", or "any".

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

Character scalar: "no_change", "missing_artifact", "missing_meta",
"metadata" for an original data.table key change, or a combined reason.

## Examples

``` r
local({
  root <- tempfile("stamp-reason-")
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
  st_changed_reason("values.rds", x = 1:3)
  st_changed_reason("values.rds", x = 4:6)
})
#> [1] "content"
```
