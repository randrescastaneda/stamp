# From the stamp root, use R 4.5.3 with secretbase on R_LIBS:
# B=/Library/Frameworks/R.framework/Versions/4.5-arm64/Resources
# env R_HOME=$B R_SHARE_DIR=$B/share R_INCLUDE_DIR=$B/include R_DOC_DIR=$B/doc \
#   $B/bin/exec/R --vanilla --no-echo \
#   -f tests/testthat/fixtures/make-hash-v2-r453.R

hash_fixture_tables <- function() {
  ids <- seq_len(19L)
  grown <- as.data.frame(setNames(as.list(ids), paste0("col", ids)))
  grown$added <- 100L

  list(
    grown = grown,
    compact = data.frame(a = 1:5),
    text = data.frame(label = c("caf\u00e9", "Bogot\u00e1"))
  )
}

count_growable_names <- function(x) {
  bytes <- serialize(x, connection = NULL, version = 2)
  word <- as.raw(c(0L, 2L, 0L, 16L))
  sum(vapply(seq_len(length(bytes) - 3L), function(i) {
    identical(bytes[i + 0:3], word)
  }, logical(1)))
}

if (sys.nframe() == 0L) {
  stopifnot(getRversion() == "4.5.3")
  source("R/hashing.R")
  tables <- hash_fixture_tables()
  grown <- st_normalize_attrs(st_sanitize_for_hash(tables$grown))
  before <- count_growable_names(names(grown))
  after <- count_growable_names(names(.st_rebuild_hash_vectors(grown)))
  cat("Growable names words before:", before, "after:", after, "\n")
  stopifnot(before > 0L, after == 0L)

  fixture <- list(
    r_version = as.character(getRversion()),
    tables = tables,
    obj_v2 = vapply(tables, st_hash_obj, character(1), method = "obj-v2"),
    obj_v1 = vapply(tables, st_hash_obj, character(1), method = "obj-v1")
  )
  saveRDS(fixture, "tests/testthat/fixtures/hash-v2-r453.rds", version = 3)
}
