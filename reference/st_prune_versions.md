# Prune stored versions according to a retention policy

Prune stored versions according to a retention policy

## Usage

``` r
st_prune_versions(path = NULL, policy = Inf, dry_run = TRUE, alias = NULL)
```

## Arguments

- path:

  Optional character vector of artifact logical paths to restrict
  pruning. If NULL (default), applies the policy to all artifacts in the
  catalog.

- policy:

  One of:

  - `Inf` (keep everything)

  - numeric scalar `n` (keep the *n* most recent per artifact)

  - `list(n = <int>, days = <num>)` (keep most recent *n* and/or those
    newer than *days*; union of the two conditions)

- dry_run:

  logical; if TRUE, only report what would be pruned.

- alias:

  Optional stamp alias to target a specific stamp folder.

## Value

Invisibly, a data.frame of pruned (or would-prune) versions with columns
artifact_id, artifact_path, version_id, created_at, size_bytes,
protected and reason. Protected candidates have reason
`"execution_reference"`; other candidates have `"policy"`. Some no-op
cases return an empty data.frame without columns.

## Details

**Retention policy semantics**

- `policy = Inf` — keep *all* versions (no pruning).

- `policy = <numeric>` — interpreted as “keep the **n** most recent
  versions per artifact.” For example, `policy = 2` keeps the latest two
  and prunes older ones.

- `policy = list(...)` — a combined policy where multiple conditions are
  UNIONed (kept if **any** condition keeps it):

  - `n`: keep the latest **n** per artifact.

  - `days`: keep versions whose `created_at` is within the last **days**
    days.

  - `keep_latest` / `min_keep` (internal fields in some flows) ensure at
    least a floor of versions are preserved; typical use is covered by
    `n` + `days`.

**Grouping & order.** Pruning decisions are made per artifact, after
sorting each artifact’s versions by `created_at` (newest → oldest). The
“latest n” condition is applied on this order.

**Dry runs vs destructive mode.** With `dry_run = TRUE`, the function
only reports what *would* be pruned (and estimates reclaimed space).
With `dry_run = FALSE`, it deletes the snapshot directories under each
artifact's `versions/` folder and updates the catalog accordingly:

- removes rows from the `versions` table,

- adjusts each artifact’s `n_versions` and `latest_version_id` (to the
  newest remaining version), or drops the artifact row if none remain.

**Scope.** You can restrict pruning to specific artifacts by supplying
their paths via the `path` argument. By default (`path = NULL`), pruning
considers all artifacts recorded in the catalog. If you provide one or
more artifact paths, only versions associated with those artifacts are
considered for pruning.

**Integration with writes.** If you set a default policy via
`st_opts(retain_versions = <policy>)`, internal helpers may apply
pruning right after
[`st_save()`](https://randrescastaneda.github.io/stamp/reference/st_save.md)
for the just-written artifact (keep-all is the default).

**Safety notes.**

- Pruning never touches the **live artifact files** (`A.qs`, etc.) —
  only the stored version snapshots and catalog entries.

- Use `dry_run = TRUE` first to verify what would be removed.

- Committed records protect output/parent pins and retained original
  ancestry. Before applying a path-filtered deletion, the relevant
  alias-wide proof is validated. Invalid proof or a protected selection
  causes refusal before any deletion. Automatic save-time retention uses
  the same protection.

- Committed execution records themselves are retained; receipt garbage
  collection is not provided.

## Examples

``` r
local({
  root <- tempfile("stamp-prune-")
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
  for (i in 1:3) st_save(i, "value.rds", verbose = FALSE)
  preview <- st_prune_versions("value.rds", policy = 1, dry_run = TRUE)
  preview$version_id
  st_prune_versions("value.rds", policy = 1, dry_run = FALSE)
  nrow(st_versions("value.rds"))
  st_load("value.rds", verbose = FALSE)
})
#> ✔ DRY RUN: 2 versions would be pruned across 1 artifact.
#>   Estimated space reclaimed: ~234 bytes
#> [1] 3
```
