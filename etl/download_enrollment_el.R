# Downloads "EL Student Counts by LEA and School" Excel files from the PA
# Department of Education enrollment data page:
# https://www.pa.gov/agencies/education/data-and-reporting/enrollment.html

library(httr)

base_url <- "https://www.pa.gov/content/dam/copapwp-pagov/en/education/documents/data-and-reporting/english-learners"

# School year -> filename, as published on the PA.gov enrollment page. Named
# "el" through 2016-2017 and "lep" (the older term) for 2015-2016 and
# earlier; format also varies (spaces vs " - "). Only years back to
# 2014-2015 are included, matching the other enrollment ETL scripts. Update
# this list if PDE adds a new school year.
files <- c(
  "2025-2026" = "2025-2026 el student counts by lea and school.xlsx",
  "2024-2025" = "2024-2025 el student counts by lea and school.xlsx",
  "2023-2024" = "2023-2024 el student counts by lea and school.xlsx",
  "2022-2023" = "2022-2023 - el student counts by lea and school.xlsx",
  "2021-2022" = "2021-2022 el students by lea and school.xlsx",
  "2020-2021" = "2020-2021 el students by lea and school.xlsx",
  "2019-2020" = "2019-2020 el student by lea and school.xlsx",
  "2018-2019" = "2018-2019 el student by lea and school.xlsx",
  "2017-2018" = "2017-2018 el student by lea and school.xlsx",
  "2016-2017" = "2016-2017 el students by lea and school.xlsx",
  "2015-2016" = "2015-2016 lep student by lea and school.xlsx",
  "2014-2015" = "2014-2015 lep student by lea and school.xlsx"
)

dest_dir <- "data/source/el"
dir.create(dest_dir, showWarnings = FALSE, recursive = TRUE)

for (school_year in names(files)) {
  filename <- files[[school_year]]
  url <- paste0(base_url, "/", URLencode(filename))

  response <- GET(url, user_agent("Mozilla/5.0"))
  stop_for_status(response)

  # Named ourselves (rather than trusting the published filename) so every
  # file consistently encodes its school year, which build_enrollment_el.R
  # relies on.
  dest_filename <- paste0("el_", gsub("-", "", school_year), ".xlsx")

  dest_path <- file.path(dest_dir, dest_filename)
  writeBin(content(response, "raw"), dest_path)
  message("Downloaded ", school_year, " -> ", dest_path)
}
