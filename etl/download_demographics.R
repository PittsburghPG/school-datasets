# Downloads all "School Fast Facts" Excel files from the FutureReadyPA
# data files page: https://futurereadypa.org/Home/DataFiles

library(httr)

base_url <- "https://futurereadypa.org/home/getdatafile"

# Maps school year -> file id, as listed under "School Fast Facts" on the
# DataFiles page. Update this list if PDE adds a new school year.
file_ids <- c(
  "2024-2025" = 58,
  "2023-2024" = 50,
  "2022-2023" = 45,
  "2021-2022" = 40,
  "2020-2021" = 34,
  "2019-2020" = 27,
  "2018-2019" = 21,
  "2017-2018" = 15
)

dest_dir <- "data/source/demographics"
dir.create(dest_dir, showWarnings = FALSE)

for (school_year in names(file_ids)) {
  id <- file_ids[[school_year]]
  url <- paste0(base_url, "?id=", id)

  response <- GET(url, user_agent("Mozilla/5.0"))
  stop_for_status(response)

  # Named ourselves (rather than trusting the server's Content-Disposition
  # filename) so every file consistently encodes its school year, which the
  # consolidation script relies on.
  filename <- paste0("SchoolFastFacts_", gsub("-", "", school_year), ".xlsx")

  dest_path <- file.path(dest_dir, filename)
  writeBin(content(response, "raw"), dest_path)
  message("Downloaded ", school_year, " -> ", dest_path)
}
