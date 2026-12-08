# Declare a path (with optional format)

Not currently consumed by
[`st_save()`](https://randrescastaneda.github.io/stamp/reference/st_save.md)
or
[`st_load()`](https://randrescastaneda.github.io/stamp/reference/st_load.md);
kept internal until it is wired through every path-taking function.

## Usage

``` r
st_path(path, format = NULL)
```

## Arguments

- path:

  file or directory path

- format:

  optional explicit format ("qs2","rds","csv","fst","json")

## Value

list with class 'st_path'
