# Using Aliases with stamp

## Overview

Aliases let you work with multiple, independent stamp folders in a
single R session. An alias is a selector for which folder configuration
to use; it does not change any on-disk paths. All artifact paths remain
the same regardless of alias; aliases select the folder configuration
for the catalog and versions, not the session options.

**Storage model (v0.0.9+):** Artifacts are stored as
`<root>/<path>/<filename>/<filename>` with version history in
`<root>/<path>/<filename>/versions/`. The `.stamp/` directory within
each aliased root contains only state (catalog, locks, temp files).

Key properties:

- Aliases select a specific stamp folder initialized via
  [`st_init()`](https://randrescastaneda.github.io/stamp/reference/st_init.md).
- Paths never include alias segments; alias affects catalog/versions
  only.
- Reusing one alias for different folders errors.
- Different aliases pointing to the same folder warn; they share the
  same catalog/versions.
- Back-compat alias `"default"` exists and can be re-based with
  [`st_switch()`](https://randrescastaneda.github.io/stamp/reference/st_switch.md).

## Setup

Initialize one or more stamp folders and give each an alias:

``` r

root_a <- tempfile("projA-")
root_b <- tempfile("projB-")
alias_a <- basename(root_a)
alias_b <- basename(root_b)

# Note: st_init() creates the folder if missing
st_init(root_a, alias = alias_a)
#> ✔ stamp initialized
#>   alias: projA-22973b27b072
#>   root: /tmp/RtmpwNq97Z/projA-22973b27b072
#>   state: /tmp/RtmpwNq97Z/projA-22973b27b072/.stamp
st_init(root_b, alias = alias_b)
#> ✔ stamp initialized
#>   alias: projB-22973ea82d85
#>   root: /tmp/RtmpwNq97Z/projB-22973ea82d85
#>   state: /tmp/RtmpwNq97Z/projB-22973ea82d85/.stamp

# Inspect what was created
fs::dir_tree(fs::path(root_a, ".stamp"), recurse = TRUE, all = TRUE)
#> /tmp/RtmpwNq97Z/projA-22973b27b072/.stamp
#> ├── logs
#> └── temp
fs::dir_tree(fs::path(root_b, ".stamp"), recurse = TRUE, all = TRUE)
#> /tmp/RtmpwNq97Z/projB-22973ea82d85/.stamp
#> ├── logs
#> └── temp
```

You can inspect registered aliases:

``` r

st_alias_list()
#>                alias                               root state_dir
#> 1 projA-22973b27b072 /tmp/RtmpwNq97Z/projA-22973b27b072    .stamp
#> 2 projB-22973ea82d85 /tmp/RtmpwNq97Z/projB-22973ea82d85    .stamp
#>                                  stamp_path
#> 1 /tmp/RtmpwNq97Z/projA-22973b27b072/.stamp
#> 2 /tmp/RtmpwNq97Z/projB-22973ea82d85/.stamp
# Get alias details
st_alias_get(alias_a)
#> $root
#> /tmp/RtmpwNq97Z/projA-22973b27b072
#> 
#> $state_dir
#> [1] ".stamp"
#> 
#> $stamp_path
#> /tmp/RtmpwNq97Z/projA-22973b27b072/.stamp
```

## Saving and Loading with Aliases

Use the same artifact path patterns; pass `alias` to select which
catalog/versions apply:

``` r

pA <- fs::path(root_a, "data.qs")
pB <- fs::path(root_b, "data.qs")

# Save different data to A and B to ensure versions are created
st_save(data.frame(id = 1:2), pA, alias = alias_a)
#> ✔ Saved [qs2] → /tmp/RtmpwNq97Z/projA-22973b27b072/data.qs @ version
#>   14c61a9a88483cf2
st_save(data.frame(id = 3:4), pB, alias = alias_b)
#> ✔ Saved [qs2] → /tmp/RtmpwNq97Z/projB-22973ea82d85/data.qs @ version
#>   a1acd6cbc014d570

# Each alias has its own version history
st_versions(pA, alias = alias_a)
st_versions(pB, alias = alias_b)

# Loading respects the alias
objA <- st_load(pA, alias = alias_a)
#> Warning: No primary key recorded for /tmp/RtmpwNq97Z/projA-22973b27b072/data.qs.
#> ℹ You can add one with `st_add_pk()`.
#> ✔ Loaded [qs2] ←
#> /tmp/RtmpwNq97Z/projA-22973b27b072/data.qs
objB <- st_load(pB, alias = alias_b)
#> Warning: No primary key recorded for /tmp/RtmpwNq97Z/projB-22973ea82d85/data.qs.
#> ℹ You can add one with `st_add_pk()`.
#> ✔ Loaded [qs2] ←
#> /tmp/RtmpwNq97Z/projB-22973ea82d85/data.qs
list(A = objA, B = objB)
#> $A
#>   id
#> 1  1
#> 2  2
#> 
#> $B
#>   id
#> 1  3
#> 2  4

# Inspect what was created within the stamp folders
# Note: Artifacts are stored as <root>/<path>/<filename>/<filename>
# with versions in <root>/<path>/<filename>/versions/
cat("\nStructure in root_a:\n")
#> 
#> Structure in root_a:
fs::dir_tree(root_a, recurse = 2)
#> /tmp/RtmpwNq97Z/projA-22973b27b072
#> └── data.qs
#>     ├── data.qs
#>     ├── data.qs.lock
#>     ├── stmeta
#>     │   └── data.qs.stmeta.json
#>     └── versions
#>         └── 14c61a9a88483cf2

cat("\nStructure in root_b:\n")
#> 
#> Structure in root_b:
fs::dir_tree(root_b, recurse = 2)
#> /tmp/RtmpwNq97Z/projB-22973ea82d85
#> └── data.qs
#>     ├── data.qs
#>     ├── data.qs.lock
#>     ├── stmeta
#>     │   └── data.qs.stmeta.json
#>     └── versions
#>         └── a1acd6cbc014d570
```

Version resolution is non-interactive. `NULL` or `0` resolve to the
latest version:

``` r

# Load latest (using default version = NULL for latest)
latestA <- st_load(pA, alias = alias_a)
#> Warning: No primary key recorded for /tmp/RtmpwNq97Z/projA-22973b27b072/data.qs.
#> ℹ You can add one with `st_add_pk()`.
#> ✔ Loaded [qs2] ←
#> /tmp/RtmpwNq97Z/projA-22973b27b072/data.qs
latestB <- st_load(pB, alias = alias_b)
#> Warning: No primary key recorded for /tmp/RtmpwNq97Z/projB-22973ea82d85/data.qs.
#> ℹ You can add one with `st_add_pk()`.
#> ✔ Loaded [qs2] ←
#> /tmp/RtmpwNq97Z/projB-22973ea82d85/data.qs

list(latestA = latestA, latestB = latestB)
#> $latestA
#>   id
#> 1  1
#> 2  2
#> 
#> $latestB
#>   id
#> 1  3
#> 2  4
```

## Switching the Default Alias

The special alias `"default"` exists for backward compatibility. You can
re-base it to point at any initialized folder and keep legacy state in
sync:

``` r

# Re-base default to alias A's folder (silent)
st_switch(alias_a)

# Now calls without alias use whatever folder default points to
st_save(data.frame(id = 5), fs::path(root_a, "more.qs"))
#> ✔ Saved [qs2] → /tmp/RtmpwNq97Z/projA-22973b27b072/more.qs @ version
#>   d4f8b5055caa924a
```

## Constraints and Conflicts

- Reusing the same alias for two different folders errors during
  [`st_init()`](https://randrescastaneda.github.io/stamp/reference/st_init.md).
- Pointing two different aliases to the same folder warns; both operate
  on the same underlying catalog/versions.
- Aliases are case-sensitive and trimmed; prefer simple names (letters,
  digits, `_`, `-`).

## Best Practices

- Keep per-project aliases (`A`, `B`, or project codes) and avoid
  reassigning them.
- Store the alias choice alongside project scripts to make intent
  explicit.
- Use
  [`st_switch()`](https://randrescastaneda.github.io/stamp/reference/st_switch.md)
  sparingly; explicit `alias =` in calls is clearer in shared code.
- Version resolution: pass explicit version ids when pinning; use `0`
  for latest.

## Troubleshooting

- “alias conflict” error: You tried to reuse an alias for a different
  folder. Pick a new alias or re-point the original alias only if you
  intend to share catalogs.
- “same folder” warning: Two aliases target the same folder; this is
  allowed but both will share catalog/versions.
- Latest not loading: Ensure you passed `version = 0` or `NULL`; loading
  without `version` loads the current version by default.

## Notes

- Internally, `stamp` maintains a catalog with an index for lineage
  (`parents_index`) to make reverse lookups fast. Aliases do not change
  filesystem layout; they only select which catalog is used.
- Options like retention, verification, and primary key policies apply
  to the session. Configure them with
  [`st_opts()`](https://randrescastaneda.github.io/stamp/reference/st_opts.md);
  aliases select folders, not option sets.
- **Storage architecture (v0.0.9+):** Each aliased root stores:
  - `.stamp/` - state only (catalog, locks, temp)
  - `<path>/<filename>/` - artifact directories containing:
    - `<filename>` - the actual file
    - `stmeta/` - sidecar metadata
    - `versions/` - version history for that specific artifact
