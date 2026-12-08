# Load an object from disk (format auto-detected; optional integrity checks)

Load an object from disk (format auto-detected; optional integrity
checks)

## Usage

``` r
st_load(file, format = NULL, version = NULL, verbose = TRUE, alias = NULL, ...)
```

## Arguments

- file:

  path. Can be:

  - A bare filename (e.g., `"data.qs2"`) → loaded from
    `<alias_root>/data.qs2/data.qs2`

  - A path with directory (e.g., `"results/model.rds"`) → loaded from
    `<alias_root>/results/model.rds/model.rds` When using a path with
    directory and an explicit `alias`, the alias root must be a parent
    of the path, otherwise an error is raised.

- format:

  optional format override

- version:

  An integer or a quoted directive. Retrieve a specific version of an
  artifact. See details.

- verbose:

  logical; if FALSE, suppress informational messages and
  package-generated warnings (default TRUE). When `FALSE`, warnings
  about file/content hash mismatches and a missing primary key recorded
  by `st_load()` will not be shown.

- alias:

  Optional stamp alias to target a specific stamp folder. If `NULL`
  (default), uses the default alias. If the default alias does not
  exist, an error is raised. Use aliases to operate across multiple
  stamp folders.

- ...:

  forwarded to format reader

## Value

the loaded object

## Details

Native RDS/QS2 loads restore only an original data.table key recorded in
the selected sidecar. The descriptor must have valid columns and agree
with the existing row order; invalid metadata aborts rather than sorting
the result. An absent legacy descriptor does not imply or create a key.
This does not promise key fidelity for projected/combined partitions or
arbitrary classes.

The `version` argument allows you to load specific versions:

- `NULL` (default): loads the current live artifact.

- Zero (`0`): loads the latest committed snapshot, which can differ from
  an edited or uncommitted live file.

- Negative integer: loads that many retained snapshots before the
  latest; `-1` is previous, `-2` is two retained versions back, and so
  on.

- Positive numbers: Error.

- Character: treated as a specific version ID (e.g.,
  "20250801T162739Z-d86e8").

- Interactive selection (e.g., `"select"`, `"pick"`, `"choose"`) is
  supported and only non-interactive sessions must pass a concrete
  version id or negative integer for relative selection.

## Examples

``` r
local({
  root <- tempfile("stamp-load-")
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
  first <- st_save(1:3, "values.rds", verbose = FALSE)
  st_save(4:6, "values.rds", verbose = FALSE)
  st_load("values.rds", verbose = FALSE)
  st_load("values.rds", version = -1, verbose = FALSE)
  st_load("values.rds", version = first$version_id, verbose = FALSE)
})
#> [1] 1 2 3
```
