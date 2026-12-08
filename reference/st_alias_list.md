# List registered stamp aliases in the current session

List registered stamp aliases in the current session

## Usage

``` r
st_alias_list()
```

## Value

data.frame with columns: alias, root, state_dir, stamp_path

## Examples

``` r
st_alias_list()
#>     alias                                     root state_dir
#> 1 default /tmp/RtmpZmTDOA/stamp-add-pk-1c817b2a455    .stamp
#>                                        stamp_path
#> 1 /tmp/RtmpZmTDOA/stamp-add-pk-1c817b2a455/.stamp
```
