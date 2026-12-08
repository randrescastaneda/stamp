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
#> /tmp/RtmpeAZs6Q/stamp-add-pk-1c312a5f34ce
#> 
#> $state_dir
#> [1] ".stamp"
#> 
#> $stamp_path
#> /tmp/RtmpeAZs6Q/stamp-add-pk-1c312a5f34ce/.stamp
#> 
```
