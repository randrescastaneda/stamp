# Convenience getter (optional sugar)

Convenience getter (optional sugar)

## Usage

``` r
st_opts_get(key = NULL)
```

## Arguments

- key:

  Option name or `NULL` for all

## Value

The requested option value, or `NULL` for an unknown key. With
`key = NULL`, a named list of all package options.

## Examples

``` r
st_opts_get("versioning")
#> [1] "content"
names(st_opts_get())
#>  [1] "force_on_code_change"    "retain_versions"        
#>  [3] "versioning"              "meta_format"            
#>  [5] "usetz"                   "timeformat"             
#>  [7] "code_hash"               "default_format"         
#>  [9] "verify_on_load"          "data_folder"            
#> [11] "store_file_hash"         "verbose"                
#> [13] "timezone"                "reference_copy_on_save" 
#> [15] "require_pk_on_load"      "warn_missing_pk_on_load"
```
