# Plan a rebuild of descendants when parents changed

With `requests = NULL`, returns the set of *stale descendants* of
`targets`. Two legacy modes:

- `"propagate"` (default): treat each `target` as "will change", then
  breadth-first schedule children whose parents intersect the set of
  nodes marked "will change". Newly scheduled nodes are also marked
  "will change" so their children are considered at the next level.

- `"strict"`: only include nodes already stale against their parents'
  *current* latest versions (no propagation).

With explicit requests, uses their current dependency graph and retains
every selected run, skip and blocked candidate. The mode does not change
this selection. Rebuild re-evaluates every selected candidate after
actual upstream outcomes, including candidates that were current in the
preview.

## Usage

``` r
st_plan_rebuild(
  targets,
  depth = Inf,
  include_targets = FALSE,
  mode = c("propagate", "strict"),
  requests = NULL
)
```

## Arguments

- targets:

  Character vector of artifact paths.

- depth:

  Integer depth \>= 1, or Inf.

- include_targets:

  Logical; on the legacy route, include a target at level 0 when stale
  (or assumed to change in propagate mode). With requests, include every
  target at level 0 and require an explicit normalized recipe for each.

- mode:

  "propagate" (default) or "strict". Controls only legacy planning when
  requests is NULL; explicit requests determine their own currentness.

- requests:

  Optional unnamed list of explicit calculation requests. NULL preserves
  legacy planning. Requests define current graph edges and include
  recipes for missing outputs. Selected deferred parents are resolved to
  validated output pins before execution. Planning never writes state.

## Value

data.frame with columns: level, path, reason, latest_version_before With
requests, adds request (list-column), decision (run, skip, blocked),
request_id and receipt_id; includes current skips and blocked
candidates.

## Details

Each request is a named list with exactly these required fields:

- `schema`: integer `1L`; `path`: artifact logical path within its
  alias.

- `root`: logical scalar; `parents`: unnamed list of records containing
  `path` and exact `version_id`. Empty parents require root TRUE. In a
  preview only, NULL pins may name explicit selected recipes that will
  run.

- `required_components`: unique character IDs including `calculation`;
  `components`: named list with exactly those IDs. Each descriptor
  contains nonempty `hash`, `algorithm` and caller canonicalization
  `schema` strings. Algorithms are `siphash13` (16 lowercase hex
  characters) or `sha256` (64).

- `semantic_schema` and `semantic`: descriptors as in
  [`st_save()`](https://randrescastaneda.github.io/stamp/reference/st_save.md)
  and a uniquely named list of their typed values, with no undeclared
  fields. With no semantic fields, use NULL schema and
  [`list()`](https://rdrr.io/r/base/list.html) values.

- `format`: exact case-sensitive registered
  [`st_formats()`](https://randrescastaneda.github.io/stamp/reference/st_formats.md)
  identifier.

Optional `audit` is a named list of scalar source-identity strings.
Optional `review` is `list(outcome_id = <governing failure ID>)`.
Neither enters request equality. Unknown/duplicated fields are invalid.
Paths and parent/component ordering are canonicalized; semantic types
and declared shapes are retained.

Callers must cover all known result-affecting helpers, constants and
rules, not just a source label. Stamp validates declared proof; it does
not discover hidden closure dependencies. Valid complete requests can
recover absent legacy proof, but legacy parent-only inspection is not
complete currentness. Contradictory committed modern proof blocks rather
than silently recovering. Serial isolated publication is supported, not
SMB or multiwriter guarantees.

## Examples

``` r
local({
  root <- tempfile("stamp-plan-")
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
  st_plan_rebuild("input.rds", mode = "strict")
  st_save(4:6, "input.rds", verbose = FALSE)
  st_plan_rebuild("input.rds", mode = "strict")
})
#>   level                                              path         reason
#> 1     1 /tmp/RtmpZmTDOA/stamp-plan-1c813e8167aa/total.rds parent_changed
#>   latest_version_before
#> 1      f5346e8501450372
```
