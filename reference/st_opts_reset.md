# Reset all options to package defaults

Reset all options to package defaults

## Usage

``` r
st_opts_reset()
```

## Value

`invisible(NULL)`

## Examples

``` r
local({
  old <- st_opts_get()
  on.exit(suppressMessages(do.call(st_opts, old)), add = TRUE)
  st_opts(retain_versions = 2)
  st_opts_reset()
  st_opts_get("retain_versions")
})
#> ✔ stamp options updated
#>   retain_versions = "2"
#> [1] Inf
```
