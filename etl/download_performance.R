# Downloads all "Future Ready Performance Data" Excel files from the
# FutureReadyPA data files page: https://futurereadypa.org/Home/DataFiles

library(httr)

base_url <- "https://futurereadypa.org/home/getdatafile"

# Maps school year -> file id, as listed under "Future Ready Performance
# Data" on the DataFiles page. Update this list if PDE adds a new school
# year.
file_ids <- c(
  "2024-2025" = 60,
  "2023-2024" = 49,
  "2022-2023" = 44,
  "2021-2022" = 39,
  "2020-2021" = 32,
  "2019-2020" = 26,
  "2018-2019" = 20,
  "2017-2018" = 17
)

dest_dir <- "data/source/performance"
dir.create(dest_dir, showWarnings = FALSE, recursive = TRUE)

for (school_year in names(file_ids)) {
  id <- file_ids[[school_year]]
  url <- paste0(base_url, "?id=", id)

  response <- GET(url, user_agent("Mozilla/5.0"))
  stop_for_status(response)

  # Named ourselves (rather than trusting the server's Content-Disposition
  # filename) so every file consistently encodes its school year, which the
  # consolidation script relies on.
  filename <- paste0("FutureReadyPerformance_", gsub("-", "", school_year), ".xlsx")

  dest_path <- file.path(dest_dir, filename)
  writeBin(content(response, "raw"), dest_path)
  message("Downloaded ", school_year, " -> ", dest_path)
}
