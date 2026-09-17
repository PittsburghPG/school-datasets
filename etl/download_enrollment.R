# Downloads public and private/nonpublic school enrollment Excel files from
# the PA Department of Education enrollment data page:
# https://www.pa.gov/agencies/education/data-and-reporting/enrollment.html

library(httr)

base_url <- "https://www.pa.gov/content/dam/copapwp-pagov/en/education/documents/data-and-reporting/enrollment"

# School year -> filename suffix, as published on the PA.gov enrollment page.
# The suffix format is inconsistent across years (e.g. "24-25" vs
# "2024-2025"), so each is recorded as published; it doubles as both the URL
# path segment and the local filename, so re-running this script always
# overwrites the same files in place. Only years back to 2014-2015 are
# included, matching what build_enrollment.R expects. Update these lists if
# PDE adds a new school year.
public_suffixes <- c(
  "2025-2026", "2024-25", "2023-24", "2022-23", "2021-22", "2020-21",
  "2019-20", "2018-19", "2017-18", "2016-17", "2015-16", "2014-15"
)

private_suffixes <- c(
  "2025-2026", "2024-2025", "2023-2024", "2022-23", "2021-22", "2020-21",
  "2019-20", "2018-19", "2017-18", "2016-17", "2015-16", "2014-15"
)

download_files <- function(suffixes, subpath, name_prefix, dest_dir) {
  dir.create(dest_dir, showWarnings = FALSE, recursive = TRUE)

  for (suffix in suffixes) {
    filename <- paste0(name_prefix, " ", suffix, ".xlsx")
    url <- paste0(base_url, "/", subpath, "/", URLencode(filename))

    response <- GET(url, user_agent("Mozilla/5.0"))
    stop_for_status(response)

    dest_path <- file.path(dest_dir, filename)
    writeBin(content(response, "raw"), dest_path)
    message("Downloaded ", suffix, " -> ", dest_path)
  }
}

download_files(
  public_suffixes,
  subpath = "public-school",
  name_prefix = "enrollment public schools",
  dest_dir = "data/source/public"
)

download_files(
  private_suffixes,
  subpath = "private-nonpublic",
  name_prefix = "enrollment private nonpublic",
  dest_dir = "data/source/private"
)
