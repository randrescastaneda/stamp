# Record externally classified failed or blocked execution facts

This interface cannot publish success. Failure messages are preserved
and never used to guess classification. A blocked observation does not
supersede the preceding actual execution for failure/review precedence.

## Usage

``` r
st_record_outcome(path, outcome, request, failure = NULL, alias = NULL)
```

## Arguments

- path:

  Artifact logical path.

- outcome:

  Either "failed" or "blocked".

- request:

  Complete effective request as documented in
  [`st_plan_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_plan_rebuild.md),
  with exact parent pins, never deferred NULL pins. Failed/blocked facts
  may describe unavailable inputs; they do not certify successful output
  availability.

- failure:

  Required list with exactly `class` and `message`. Class is
  `"deterministic"`, `"external"` or `"unknown"`; blocked observations
  require `"unknown"`. Message is a nonmissing scalar character string.

- alias:

  Optional stamp alias.

## Value

Invisibly, the decoded immutable outcome envelope, including its `id`,
canonical `request`, classified `outcome` and `failure`. Its `output` is
NULL; recording an outcome cannot manufacture a usable version pin.

## See also

[`st_execution_info()`](https://randrescastaneda.github.io/stamp/reference/st_execution_info.md),
[`st_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_rebuild.md)

## Examples

``` r
local({
  root <- tempfile("stamp-outcome-")
  on.exit({
    unlink(root, recursive = TRUE)
  }, add = TRUE)
  alias <- basename(root)
  st_init(root, alias = alias, verbose = FALSE)
  calculate <- function() 1L + 1L
  # Caller contract: hash the actual formals/body, not a source-file label.
  component <- list(
    hash = st_hash_obj(list(formals = formals(calculate),
                            body = body(calculate))),
    algorithm = "siphash13", schema = "r-formals-body-v1"
  )
  request <- list(
    schema = 1L, path = "result.rds", root = TRUE, parents = list(),
    required_components = "calculation",
    components = list(calculation = component),
    semantic_schema = NULL, semantic = list(), format = "rds"
  )
  fact <- st_record_outcome("result.rds", "failed", request,
    failure = list(class = "external", message = "Example input unavailable"),
    alias = alias)
  st_execution_info("result.rds", fact$id, alias)$outcome$outcome
})
#> [1] "failed_external"
```
