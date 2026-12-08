## Resubmission

This is a resubmission of stamp, with the version increased from 0.1.0 to
0.1.1. It addresses all three points in Leonore Hochhauser's review.

* Removed all triple-colon access from help examples and vignettes. Public
  examples now use exported functions for setup, inspection, and cleanup.
  Three internal-only help topics are no longer included in the manual.
  No internal functions or state objects were exported to bypass this issue.
* Removed the working-directory change from the introductory vignette.
  All eight vignettes run in temporary storage, restore package options,
  and preserve the user's existing default alias and builder registrations.
* Removed global R option changes from R/zzz.R. Loading stamp no longer
  adds stamp.* options or changes cli.user_theme. Unloading it no longer
  resets a theme that the user may have changed in the meantime. Package
  settings remain in package-local state, accessed through st_opts().

## Local Test Environment

* macOS Tahoe 26.7.3, aarch64, R 4.6.2, checked on 2026-11-12.
* Current CRAN dependencies in an isolated library, including data.table
  1.18.6.1, nanoparquet 0.5.2, qs2 0.4.0, rlang 1.3.0, and secretbase 1.3.1.

## Validation

* All 4,220 test assertions passed, with no failures, warnings, or skips.
* All 39 exported functions have documented return values and runnable examples.
* Each of the 39 nonempty help examples and all eight vignette renders passed
  explicit before/after checks for base R options, package options, working
  directory, graphics parameters, an existing default alias, and an unrelated
  builder registration.
* All 13 URLs checked by urlchecker::url_check() passed.
* A child R process verifies that namespace loading and unloading preserve
  all R options and the working directory, with both absent and existing CLI
  themes, and that unloading preserves a theme changed by the user.

## R CMD Check

The final source archive was checked with:

`R CMD check --as-cran --run-donttest stamp_0.1.1.tar.gz`

0 errors | 0 warnings | 1 NOTE

The only NOTE is the expected incoming-feasibility message, "New submission".
Examples, tests, vignette rebuilds, and the PDF and HTML manuals all passed.

## Submission Status

The checked 0.1.1 archive was uploaded and submitted on 2026-11-12 at
16:32:47 UTC as CRAN record 362544. CRAN reported that a confirmation email
had been sent to the maintainer, acastanedaa@worldbank.org. The submission
is awaiting confirmation through that email link; it is not yet under review
or accepted by CRAN.

## Source Provenance

The archive was built and submitted before the changes were committed. The
matching package source is now recorded in commit
`56a1474f0fa251bcf655c78eb10e4ebae76d5611`. All 148 tracked files included
unchanged by the package build match that commit's Git objects. DESCRIPTION
fields also match after standard build whitespace normalization; R added
NeedsCompilation, Packaged, Author, and Maintainer fields during the build.

The submitted archive has not been rebuilt or replaced. Its SHA-256 remains
`d74adf7e861b03a9a6850280e56f9f1a94578273811d9cd908e827412036d1f1`.
CRAN-SUBMISSION preserves the original submission-time revision and modified
working-tree status and separately records the matching committed source.
