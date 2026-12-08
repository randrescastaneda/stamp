# Initialize stamp project structure

Initialize a stamp folder under `root` using `state_dir` and optionally
register it under an `alias`. Aliases allow multiple independent stamp
folders to be managed in a single R session without changing any on-disk
path structures.

## Usage

``` r
st_init(root = ".", state_dir = ".stamp", alias = NULL, verbose = TRUE)
```

## Arguments

- root:

  project root (default ".")

- state_dir:

  directory name for internal state (default ".stamp")

- alias:

  Optional character alias to identify this stamp folder. If `NULL`,
  uses "default" for backwards compatibility.

- verbose:

  logical; if `FALSE`, suppress informational messages and warnings
  (default `TRUE`). Errors are never suppressed.

## Value

Invisibly, the absolute path to the state directory.

## Examples

``` r
local({
  root <- tempfile("stamp-init-")
  old_alias <- st_alias_get()
  on.exit({
    if (!is.null(old_alias)) {
      st_init(old_alias$root, state_dir = old_alias$state_dir, verbose = FALSE)
    }
    unlink(root, recursive = TRUE)
  }, add = TRUE)
  state_dir <- st_init(root, verbose = FALSE)
  dir.exists(state_dir)
  st_alias_get()
})
#> $root
#> /tmp/RtmpZmTDOA/stamp-init-1c813733981f
#> 
#> $state_dir
#> [1] ".stamp"
#> 
#> $stamp_path
#> /tmp/RtmpZmTDOA/stamp-init-1c813733981f/.stamp
#> 
```
