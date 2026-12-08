# Resolve a version identifier to a version_id (internal)

Helper function for st_restore() that handles multiple version
specification formats. Centralizes identifier resolution logic for
clarity and testability.

## Usage

``` r
.st_resolve_version_identifier(version, versions_df, file)
```

## Arguments

- version:

  Version to restore. Can be specified as:

  - Non-positive integer offset (0 = latest, -1 = previous, etc.)

  - Deprecated positive position (1 = latest, 2 = previous, etc.)

  - Character string "latest" for the most recent version

  - Character string "oldest" for the oldest retained version

  - Version ID string from the version history

- versions_df:

  data.frame from st_versions() with version_id column

- file:

  Original file path for error messages

## Value

Character scalar version_id

## Note

Offsets count through retained snapshots, newest first. Positive
positions retain their old meaning with a deprecation warning; replace
position `p` with offset `1 - p`. The public restore default is
unchanged. No stored version IDs or snapshots are modified by
resolution.
