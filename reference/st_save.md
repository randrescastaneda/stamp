# Save an R object to disk with metadata & versioning (atomic move)

Native RDS/QS2 saves record an original data.table's ordered key columns
in reserved sidecar metadata under `attrs$stamp_data_table`, not in the
content hash or sanitized payload. Unkeyed inputs stay unkeyed; keys are
never inferred from primary-key annotations, column names or sorted
rows. Key-only changes can create a metadata version even when the
content hash is unchanged. Legacy snapshots without a descriptor cannot
recover a lost key.

## Usage

``` r
st_save(
  x,
  file,
  format = NULL,
  metadata = list(),
  code = NULL,
  parents = NULL,
  code_label = NULL,
  pk = NULL,
  domain = NULL,
  unique = TRUE,
  verbose = TRUE,
  alias = NULL,
  ...,
  request = NULL,
  semantic_schema = NULL
)
```

## Arguments

- x:

  Object to save, including `NULL` when supported by the format. Use RDS
  or QS2 to round-trip `NULL` as an R value. `NULL` does not mean delete
  or omit the save; CSV, FST and Parquet reject it rather than store an
  empty table.

- file:

  destination path. Can be:

  - A bare filename (e.g., `"data.qs2"`) → saved to
    `<alias_root>/data.qs2/data.qs2`

  - A path with directory (e.g., `"results/model.rds"`) → saved to
    `<alias_root>/results/model.rds/model.rds` When using a path with
    directory and an explicit `alias`, the alias root must be a parent
    of the path, otherwise an error is raised.

- format:

  Optional registered format identifier. With a request, NULL uses its
  exact, case-sensitive identifier; a different explicit format errors.
  Without a request, legacy extension/default precedence applies.

- metadata:

  Named list of extra metadata. Modern saves require unique, nonempty
  names and reject stamp-owned keys. Declared semantic fields must match
  the request exactly; other descriptive fields do not affect equality.

- code:

  Optional function/expression/character whose hash is stored as
  `code_hash`.

- parents:

  Optional list of parent descriptors:
  `list(list(path = "<path>", version_id = "<id>"), ...)`.

- code_label:

  Optional short label/description of the producing code (for humans).

- pk:

  optional character vector of primary-key columns (for tables)

- domain:

  optional character scalar or vector label(s) for the dataset

- unique:

  logical; enforce uniqueness of pk at save time (default TRUE)

- verbose:

  logical; if `FALSE`, suppress informational messages and
  package-generated warnings (default TRUE). When `FALSE`, messages
  about skipped saves or save failures emitted by `st_save()` will not
  be shown.

- alias:

  Optional stamp alias to target a specific stamp folder. If `NULL`
  (default), uses the default alias. If the default alias does not
  exist, an error is raised. Use aliases to operate across multiple
  stamp folders.

- ...:

  forwarded to format writer

- request:

  Optional complete execution request. Exact-name-only after `...`; its
  registered physical format and semantic proof must match the save. See
  [`st_plan_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_plan_rebuild.md)
  for the record schema. Exact parent pins must have persisted valid
  byte checksums. A raw save never publishes a receipt.

- semantic_schema:

  Optional named semantic field descriptors. Changes to declared types,
  shapes or values create a new immutable version even when data are
  equal. Descriptive-only edits on unchanged saves are ignored. Each
  descriptor has exactly `type` (`logical`, `integer`, `double` or
  `character`), `shape` (`scalar` or `vector`), and nonmissing logical
  scalar flags `required`, `nullable`, `allow_na`. Scalars have length
  one; vectors may be empty. No type coercion, classed/nested values,
  NaN or infinities are accepted. Optional absence, explicit NULL, typed
  NA and empty vectors are distinct. NULL preserves legacy/descriptive
  behavior unless a request supplies the schema. This argument is also
  exact-name-only after `...`.

## Value

Invisibly, a new-save list with `path`, `metadata` and `version_id`. An
unchanged save returns `path`, `skipped = TRUE`, `reason` and a
validated retained `version_id`, with no receipt or descriptive metadata
rewrite. Request-aware and semantic-schema-enabled save failures
propagate; the legacy write-error route may return NULL
metadata/version_id rather than a successful save.

## Details

The limited pilot `st_opts(reference_copy_on_save = TRUE)` copies a root
environment once before metadata capture, sanitization, and the existing
save sequence. Its default is `FALSE`, which keeps legacy behavior. Only
the native RDS writer and ordinary unclassed environment graphs with
NULL/atomic binding values and recursively atomic attributes are
supported. Classed/R6 environments, promises, active bindings, lists,
closures, S4 objects, and opaque resources are declined before save side
effects. Graphs are bounded to 10000 inspected values/bindings and 64
levels. Special environments are declined as roots or binding values;
recognized special parents stay shared, uninspected serialization
boundaries. List-valued attributes are unsupported. Unrecognized
environments with namespace/package markers are rejected before copying,
without evaluating marker bindings. Non-environment roots (including
lists, data.frames, data.tables, and NULL) and direct calls to
[`st_hash_obj()`](https://randrescastaneda.github.io/stamp/reference/st_hash_obj.md)
or change-detection APIs are unchanged. This is not a generic
reference-object copy or isolation guarantee.

## Examples

``` r
local({
  root <- tempfile("stamp-save-")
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
  df <- data.frame(id = 1:3, value = c(10, 20, 30))
  saved <- st_save(df, "table.rds", pk = "id", verbose = FALSE)
  saved$version_id
  st_load("table.rds", verbose = FALSE)
  st_save(df, "table.rds", pk = "id", verbose = FALSE)$skipped
})
#> [1] TRUE
```
