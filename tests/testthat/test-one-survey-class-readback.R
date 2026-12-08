test_that("native exact-version loads preserve survey classes and hashes", {
  stores <- list(
    stamp:::.stamp_aliases,
    stamp:::.stamp_state,
    stamp:::.stamp_opts
  )
  snapshots <- lapply(stores, as.list, all.names = TRUE)
  withr::defer({
    for (i in seq_along(stores)) {
      rm(list = ls(stores[[i]], all.names = TRUE), envir = stores[[i]])
      list2env(snapshots[[i]], envir = stores[[i]])
    }
  })
  for (store in stores) {
    rm(list = ls(store, all.names = TRUE), envir = store)
  }
  stamp::st_opts_reset()
  stamp::st_opts(
    meta_format = "json",
    versioning = "content",
    retain_versions = Inf,
    warn_missing_pk_on_load = FALSE
  )

  root <- withr::local_tempdir(pattern = "stamp-survey-class-")
  stamp::st_init(root, verbose = FALSE)

  formats <- c("rds", if (requireNamespace("qs2", quietly = TRUE)) "qs2")
  for (format in formats) {
    for (keyed in c(FALSE, TRUE)) {
      survey <- data.table::data.table(
        survey_id = rep("AAA_2024", 3L),
        household_id = c(30L, 10L, 20L),
        welfare = c(7.25, 2.5, 4.75),
        weight = c(1.5, 3, 0.5)
      )
      if (keyed) {
        data.table::setkeyv(survey, c("survey_id", "household_id"))
      }
      data.table::setattr(survey, "class", c("pipmd", "data.table", "data.frame"))
      data.table::setattr(survey, "survey_info", list(
        country = "AAA", year = 2024L, welfare_type = "consumption"
      ))
      data.table::setattr(survey, "welfare_unit", "daily per capita")
      original <- data.table::copy(survey)
      original_hash <- stamp::st_hash_obj(original)
      file <- paste0(if (keyed) "keyed" else "unkeyed", ".", format)
      saved <- stamp::st_save(survey, file, verbose = FALSE)
      expect_type(saved$version_id, "character")
      expect_identical(saved$metadata$content_hash, original_hash)

      loaded <- stamp::st_load(
        file, version = saved$version_id, verbose = FALSE
      )
      case <- paste(format, if (keyed) "keyed" else "unkeyed")
      expect_identical(class(loaded), class(original), info = case)
      expect_identical(data.table::key(loaded), data.table::key(original),
                       info = case)
      expect_identical(names(loaded), names(original), info = case)
      for (column in names(original)) {
        expect_identical(loaded[[column]], original[[column]], info = case)
      }
      for (attribute in c("survey_info", "welfare_unit")) {
        expect_identical(attr(loaded, attribute), attr(original, attribute),
                         info = case)
      }
      loaded_hash <- stamp::st_hash_obj(loaded)
      expect_identical(loaded_hash, original_hash, info = case)
      expect_identical(loaded_hash, saved$metadata$content_hash, info = case)
    }
  }
})
