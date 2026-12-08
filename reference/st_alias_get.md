# Get a registered alias configuration

Get a registered alias configuration

## Usage

``` r
st_alias_get(alias = NULL)
```

## Arguments

- alias:

  Optional alias; if NULL, uses "default"

## Value

A list with `root`, `state_dir` and `stamp_path`, or `NULL` if the alias
is not registered.

## Examples

``` r
st_alias_get()
#> $root
#> /tmp/RtmpZmTDOA/stamp-add-pk-1c817b2a455
#> 
#> $state_dir
#> [1] ".stamp"
#> 
#> $stamp_path
#> /tmp/RtmpZmTDOA/stamp-add-pk-1c817b2a455/.stamp
#> 
```
