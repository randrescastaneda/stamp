# Filter a data.frame by primary-key values (or arbitrary columns)

Convenience helper to subset a data.frame by a set of named values. The
`filters` argument is a named list mapping column names to allowed
values (vector). When `strict = TRUE`, unknown filter columns raise an
error; when `strict = FALSE` they are skipped with a warning.

## Usage

``` r
st_filter(df, filters = list(), strict = TRUE)
```

## Arguments

- df:

  A data.frame to filter.

- filters:

  Named list of filtering values, e.g. `list(country = "PER")`. Every
  element must be named; an unnamed element is an error, because it
  cannot be matched to a column.

- strict:

  Logical scalar; when `TRUE` unknown filter columns cause an error,
  otherwise a warning.

## Value

A subsetted data.frame (same columns as `df`).

## Examples

``` r
df <- data.frame(country = c("PER", "COL", "PER"), year = c(2020, 2020, 2021))
st_filter(df, list(country = "PER", year = 2021))
#>   country year
#> 3     PER 2021
```
