# Check whether an artifact would change if saved now

Compares the *current* object/code/file to the latest saved metadata
(from the sidecar) and reports if a change is detected.

## Usage

``` r
st_changed(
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

  Optional character alias to identify this stamp folder. If `NULL`,
  uses "default" for backwards compatibility.

## Value

A list: `list(changed = <lgl>, reason = <chr>, details = <named list>)`.
`metadata_changed` is included when original data.table key state is
relevant.

## Details

Omitted `x` leaves `details$content_changed` unchecked (`NA`); file and
code comparisons still follow their existing options. Explicit
`x = NULL` is a content comparison against `NULL`. This distinction also
applies to
[`st_changed_reason()`](https://randrescastaneda.github.io/stamp/reference/st_changed_reason.md)
and
[`st_should_save()`](https://randrescastaneda.github.io/stamp/reference/st_should_save.md).
To retain the old behavior of explicitly passing `x = NULL` to skip
content comparison, omit `x` instead.

For native RDS/QS2 artifacts and a supplied object, original data.table
key changes are reported separately as `details$metadata_changed`. The
content hash still excludes keys. `mode = "any"` includes metadata
differences; `mode = "content"` remains hash-only. Reasons report all
detected components and can include `"metadata"`, even when a different
mode selects the flag.

## Examples

``` r
local({
  root <- tempfile("stamp-changed-")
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
  st_changed("values.rds", x = 1:3, mode = "content")
  st_changed("values.rds", x = 4:6, mode = "content")
})
#> $changed
#> [1] TRUE
#> 
#> $reason
#> [1] "content"
#> 
#> $details
#> $details$content_changed
#> [1] TRUE
#> 
#> $details$code_changed
#> [1] NA
#> 
#> $details$file_changed
#> [1] NA
#> 
#> 
```
