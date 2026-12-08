# Inspect durable execution proof without loading artifact data

Validates committed receipt bytes, retained snapshots and pinned
metadata. Byte checksum streaming does not invoke the artifact format
reader. In a valid store, an explicit unknown receipt ID errors; an
explicit ID never falls back to the latest record. This function
inspects proof, not a new requested calculation. Use
[`st_plan_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_plan_rebuild.md)
for requested currentness.

## Usage

``` r
st_execution_info(path, receipt_id = NULL, alias = NULL)
```

## Arguments

- path:

  Artifact logical path.

- receipt_id:

  Exact receipt or outcome ID; NULL selects the latest record.

- alias:

  Optional stamp alias.

## Value

A list with `state`, `reason`, `receipt`, `outcome`, `version_id`,
`receipt_id` and `outcome_id`. States are `absent` (no committed
record), `invalid` (contradictory proof/current storage), `recorded` (an
outcome or historical success without a currently usable pin), and
`success`. `receipt` contains a decoded success envelope; `outcome`
contains the selected decoded envelope, including failures/blocks.
Unavailable records are NULL; unavailable IDs and unusable version pins
are `NA_character_`. An older success remains inspectable by ID, but its
version is returned as usable only when the current materialization also
matches its retained pin.

## See also

[`st_read_sidecar()`](https://randrescastaneda.github.io/stamp/reference/st_read_sidecar.md),
[`st_record_outcome()`](https://randrescastaneda.github.io/stamp/reference/st_record_outcome.md),
[`st_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_rebuild.md)

## Examples

``` r
local({
  root <- tempfile("stamp-info-")
  old_opts <- st_opts_get()
  on.exit({
    suppressMessages(do.call(st_opts, old_opts))
    unlink(root, recursive = TRUE)
  }, add = TRUE)
  st_opts_reset()
  alias <- basename(root)
  st_init(root, alias = alias, verbose = FALSE)
  st_execution_info("result.rds", alias = alias)$state # "absent"
  saved <- st_save(1:3, "result.rds", format = "rds",
                   alias = alias, verbose = FALSE)
  st_read_sidecar("result.rds", alias, saved$version_id)$format
  # Saving data alone does not certify that a requested builder executed.
  st_execution_info("result.rds", alias = alias)$state # still "absent"
})
#> [1] "absent"
```
