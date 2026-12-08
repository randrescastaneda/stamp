# Rebuild planned artifacts in dependency order

Rebuild planned artifacts in dependency order

## Usage

``` r
st_rebuild(plan, rebuild_fun = NULL, dry_run = FALSE)
```

## Arguments

- plan:

  A data.frame from `st_plan_rebuild(...)` with columns:
  `level, path, reason, latest_version_before`. Request-bearing plans
  additionally contain a request list-column and decision, request_id
  and receipt_id. Every selected row is revalidated, including preview
  skips, after its selected prerequisites finish.

- rebuild_fun:

  Optional function called as:
  `rebuild_fun(path, parents) -> list(x=..., format=?, metadata=?, code=?, code_label=?)`.
  If omitted (NULL), `st_rebuild()` will look up a registered builder
  for `path` (by
  [`st_register_builder()`](https://randrescastaneda.github.io/stamp/reference/st_register_builder.md)).
  On the request route the builder must return exactly one named `x`
  field (including NULL when the registered format supports it);
  optional format must equal the request's registered identifier, and
  semantic metadata must match it. The builder receives fully resolved
  exact parents.

- dry_run:

  If TRUE, invoke no builders and write no outcomes/receipts. Reports a
  preview, not successful execution evidence.

## Value

Invisibly, a data.frame with level, path, reason, status, version_id and
msg. Request-aware results also include request_id, receipt_id and
outcome_id. Their statuses are built, unchanged, skipped, blocked,
failed and dry_run. Only validated successful or reused outputs have a
usable version_id.

## Details

On the legacy route, a selected parent that fails or is blocked prevents
its dependents from running or publishing versions. Such dependents
report `blocked` with `msg = "failed_parent"` and no usable version ID.
Independent branches can still rebuild.

Request-aware execution revalidates each candidate after actual upstream
results. A changed parent alone can require an actual builder call while
retaining equal output and publishing a new receipt; original snapshot
provenance is not rewritten. A satisfied repeat writes neither a receipt
nor a version. Missing builder configuration is recoverable blocked
work, not an actual unknown execution failure. Invoked builder errors
inheriting `stamp_deterministic_failure` or `stamp_external_failure`
retain that class; other actual failures are unknown and block further
execution.

Deterministic recovery requires both changed input/component proof and
`request$review$outcome_id` naming the governing deterministic failure.
Intervening blocked observations do not replace that failure. External
failures permit one attempt on the next analyst-started rebuild with
valid prerequisites; no automatic retry is scheduled. There is no Force
interface.

## Examples

``` r
local({
  root <- tempfile("stamp-rebuild-")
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
  st_save(4:6, "input.rds", verbose = FALSE)
  plan <- st_plan_rebuild("input.rds", mode = "strict")
  result <- st_rebuild(plan, rebuild_fun = function(path, parents) {
    input <- st_load_version(parents[[1]]$path, parents[[1]]$version_id,
                             verbose = FALSE)
    list(x = sum(input), format = "rds")
  })
  result$status
  st_load("total.rds", verbose = FALSE)
})
#> ✔ Rebuild level 1: 1 artifact
#>   • /tmp/RtmpeAZs6Q/stamp-rebuild-1c316ce02870/total.rds (parent_changed)
#> ✔ Saved [rds] → /tmp/RtmpeAZs6Q/stamp-rebuild-1c316ce02870/total.rds @ version
#>   50727766efe65ead
#> OK @ version 50727766efe65ead
#> ✔ Rebuild summary
#>   built 1
#> [1] 15
```
