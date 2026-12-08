# Switch the session's default alias

Rebase the session "default" alias to the configuration stored under
`alias`. This does not modify any on-disk paths; it only affects which
stamp folder is used when functions are called without an explicit
`alias` argument.

## Usage

``` r
st_switch(alias)
```

## Arguments

- alias:

  Character alias to make the session default.

## Value

Invisibly returns the alias.

## Examples

``` r
local({
  root <- tempfile("stamp-switch-")
  old_alias <- st_alias_get()
  on.exit({
    if (!is.null(old_alias)) {
      st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
    }
    unlink(root, recursive = TRUE)
  }, add = TRUE)
  alias <- basename(root)
  st_init(root, alias = alias, verbose = FALSE)
  st_switch(alias)
  st_alias_get()
})
#> $root
#> /tmp/RtmpeAZs6Q/stamp-switch-1c313b0b78b5
#> 
#> $state_dir
#> [1] ".stamp"
#> 
#> $stamp_path
#> /tmp/RtmpeAZs6Q/stamp-switch-1c313b0b78b5/.stamp
#> 
```
