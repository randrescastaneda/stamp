# Register a builder for an artifact path

A "builder" knows how to (re)create an artifact. It will be called by
[`st_rebuild()`](https://randrescastaneda.github.io/stamp/reference/st_rebuild.md)
as `fun(path, parents)` and must return a list:


      list(
        x = <object to save>,           # required
        format = NULL,                  # optional ("qs2", "rds", ...)
        metadata = list(),              # optional, merged into sidecar
        code = NULL,                    # optional (function/expr/character)
        code_label = NULL               # optional (short description)
      )

## Usage

``` r
st_register_builder(path, fun, name = NULL)
```

## Arguments

- path:

  Character path this builder produces (exact match).

- fun:

  Function with signature `function(path, parents)`.

- name:

  Optional label so you can register multiple builders per path.

## Value

Invisibly TRUE.

## Examples

``` r
local({
  path <- tempfile(fileext = ".rds")
  on.exit(st_clear_builders(path), add = TRUE)
  st_register_builder(path, function(path, parents) list(x = 1:3),
                      name = "sequence")
  st_builders()
})
#> ✔ Registered builder for /tmp/RtmpeAZs6Q/file1c3129a4f358.rds (sequence)
#> ✔ Cleared builders for /tmp/RtmpeAZs6Q/file1c3129a4f358.rds
#>                                                  path     name
#> 5c3e606ca4085f9e /tmp/RtmpeAZs6Q/file1c3129a4f358.rds sequence
```
