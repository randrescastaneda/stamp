:::: {.stamp-hero}

::: {.stamp-hero-copy}

<p class="stamp-eyebrow">Versioned artifact storage for R</p>

# Every artifact has a history. {#stamp}

Save R objects to disk, keep their version history, and trace the inputs behind your results.

<div class="stamp-actions">
  <a class="stamp-button stamp-button-primary" href="articles/setup-and-basics.html">Get started</a>
  <a class="stamp-button stamp-button-secondary" href="reference/index.html">Browse the API</a>
</div>

:::

```{=html}
<figure class="stamp-hero-art">
  <img src="logo.png" width="256" height="256" alt="stamp" fetchpriority="high">
  <figcaption>
    <div class="stamp-art-row"><code>analysis.rds</code><span>Artifact</span></div>
    <div class="stamp-art-row"><code>stmeta/sidecar.json</code><span>Sidecar metadata</span></div>
    <div class="stamp-art-row"><code>versions/</code><span>Version history</span></div>
  </figcaption>
</figure>
```

::::

::: {.stamp-section}

## Work with artifacts {#core-functions}

```{=html}
<div class="stamp-feature-grid">
  <a class="stamp-feature" href="articles/setup-and-basics.html">
    <span class="stamp-feature-icon"><i class="fa-solid fa-box-archive" aria-hidden="true"></i></span>
    <h3>Save and load</h3>
    <p>Store R objects alongside metadata for hashes, provenance, and primary keys.</p>
    <span class="stamp-feature-link">Setup and basics</span>
  </a>
  <a class="stamp-feature" href="articles/hashing-and-versions.html">
    <span class="stamp-feature-icon"><i class="fa-solid fa-clock-rotate-left" aria-hidden="true"></i></span>
    <h3>Inspect past versions</h3>
    <p>See what changed, load an earlier snapshot, and control how long versions are kept.</p>
    <span class="stamp-feature-link">Hashing and versions</span>
  </a>
  <a class="stamp-feature" href="articles/lineage-rebuilds.html">
    <span class="stamp-feature-icon"><i class="fa-solid fa-diagram-project" aria-hidden="true"></i></span>
    <h3>Trace dependencies</h3>
    <p>Follow an output back to its inputs and see when an artifact needs rebuilding.</p>
    <span class="stamp-feature-link">Lineage and rebuilds</span>
  </a>
</div>
```

:::

:::: {.stamp-start .stamp-section}

::: {.stamp-install}

## Installation

Install the released version from [CRAN](https://cran.r-project.org/package=stamp).

``` r
install.packages("stamp")
```

For the latest development version, install from GitHub.

``` r
# install.packages("remotes")
remotes::install_github("randrescastaneda/stamp")
```

:::

::: {.stamp-quickstart}

## Quickstart

Initialize a store, save a table, and inspect its history.

``` r
library(stamp)

st_init(tempfile("stamp-"))
x <- data.frame(id = 1:3, value = c(12, 18, 24))

st_save(x, "analysis.rds", pk = "id")
st_load("analysis.rds")
st_versions("analysis.rds")
```

:::

::::

:::: {.stamp-bottom .stamp-section}

::: {.stamp-formats}

## File formats

Save to RDS, QS2, Parquet, CSV, JSON, or FST. The file extension selects the format by default.

[See supported formats and requirements](reference/st_formats.html)

:::

::: {.stamp-guides}

## Learn more

- [Manage multiple stores with aliases](articles/using-alias.html)
- [Set retention and prune versions](articles/version_retention_prune.html)
- [Understand the `.stamp` directory](articles/stamp-directory.html)
- [Browse all guides](articles/index.html)

:::

::::

<div class="stamp-project-links">
  <a href="authors.html#citation">Cite stamp</a>
  <a href="LICENSE-text.html">License</a>
  <a href="https://github.com/randrescastaneda/stamp/issues">Report an issue</a>
</div>
