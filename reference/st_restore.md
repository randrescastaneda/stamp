# Restore artifact to a previous version

Replaces the current artifact file with a specified historical version.
This is a convenience wrapper around
[`st_load_version`](https://randrescastaneda.github.io/stamp/reference/st_load_version.md)
and
[`st_save`](https://randrescastaneda.github.io/stamp/reference/st_save.md)
that restores an artifact in-place.

## Usage

``` r
st_restore(file, version = "oldest", verbose = TRUE, alias = NULL, ...)
```

## Arguments

- file:

  Character path to the artifact to restore. Can be:

  - Bare filename (e.g., "data.qs2") - stored in `<root>/data.qs2/`

  - Relative path with subdirs (e.g., "results/model.rds") - stored in
    `<root>/results/model.rds/`

  - Absolute path under project root - converted to relative for
    versioning

- version:

  Version identifier to restore to. Can be:

  - A specific version_id string

  - "latest" - latest committed snapshot, equivalent to 0

  - "oldest" - oldest retained snapshot (the default)

  - Non-positive integer offset (0 = latest, -1 = previous, -2 = two
    retained versions back, etc.)

  - Deprecated positive position (1 = latest, 2 = previous, etc.). These
    retain their old meaning with a deprecation warning.

- verbose:

  Logical; if TRUE, prints informative messages.

- alias:

  Optional stamp alias to target a specific stamp folder.

- ...:

  Additional arguments passed to format reader/writer.

## Value

Invisibly returns the restored object.

## Details

The function:

1.  Loads the specified version from version history

2.  Overwrites the current artifact file with that version

3.  Creates a new version entry for the restoration

This allows you to revert changes by restoring to any previous version.
The restoration itself becomes a new version in the history, so you can
always go forward again if needed. A failed save is reported as a
restore error rather than a successful restore.

Numeric offsets count through retained history in the order returned by
[`st_versions()`](https://randrescastaneda.github.io/stamp/reference/st_versions.md).
Zero selects the latest committed snapshot, which may differ from an
edited or uncommitted live file. Positive positions are deprecated and
will be removed in a future release. Replace a positive position `p`
with `1 - p` to select the same snapshot. Deprecation warnings are not
suppressed by `verbose = FALSE`. The default remains
`version = "oldest"`.

## See also

[`st_load_version`](https://randrescastaneda.github.io/stamp/reference/st_load_version.md),
[`st_versions`](https://randrescastaneda.github.io/stamp/reference/st_versions.md),
[`st_save`](https://randrescastaneda.github.io/stamp/reference/st_save.md)

## Examples

``` r
local({
  root <- tempfile("stamp-restore-")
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
  st_save(4:6, "values.rds", verbose = FALSE)
  restored <- st_restore("values.rds", version = -1, verbose = FALSE)
  restored
  st_load("values.rds", verbose = FALSE)
})
#> [1] 1 2 3
```
