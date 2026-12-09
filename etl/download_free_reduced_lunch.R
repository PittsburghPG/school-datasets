# Downloads the National School Lunch Program "Building Data Report" Excel
# files (% of students eligible for free and reduced-price lunch, by
# building) from the PA Department of Education Food and Nutrition page,
# "Building Data Yearly Reports: % Students Eligible for Free and Reduced
# Lunch" section:
# https://www.pa.gov/agencies/education/programs-and-services/schools/food-and-nutrition
#
# The page labels each report by its fall year ("2005 Building Data Report"
# = October 2005 counts = SY 2005-2006), from 2005 through 2025.

library(httr)

base_url <- "https://www.pa.gov/content/dam/copapwp-pagov/en/education/documents/schools/food-and-nutrition/reports/nslp"

# School year -> filename, as published on PA.gov. The extension switches
# between .xls and .xlsx from year to year, and the newest file has an extra
# "sy". The page links SY 2015-2016 only as a PDF, but the matching .xls is
# still served at the expected URL, so that is used instead. Update this list
# if PDE adds a new school year.
files <- c(
  "2025-2026" = "2025-2026 sy building data report.xlsx",
  "2024-2025" = "2024-2025 building data report.xls",
  "2023-2024" = "2023-2024 building data report.xlsx",
  "2022-2023" = "2022-2023 building data report.xlsx",
  "2021-2022" = "2021-2022 building data report.xlsx",
  "2020-2021" = "2020-2021 building data report.xlsx",
  "2019-2020" = "2019-2020 building data report.xls",
  "2018-2019" = "2018-2019 building data report.xls",
  "2017-2018" = "2017-2018 building data report.xls",
  "2016-2017" = "2016-2017 building data report.xls",
  "2015-2016" = "2015-2016 building data report.xls",
  "2014-2015" = "2014-2015 building data report.xls",
  "2013-2014" = "2013-2014 building data report.xls",
  "2012-2013" = "2012-2013 building data report.xls",
  "2011-2012" = "2011-2012 building data report.xls",
  "2010-2011" = "2010-2011 building data report.xls",
  "2009-2010" = "2009-2010 building data report.xls",
  "2008-2009" = "2008-2009 building data report.xls",
  "2007-2008" = "2007-2008 building data report.xls",
  "2006-2007" = "2006-2007 building data report.xls",
  "2005-2006" = "2005-2006 building data report.xls"
)

dest_dir <- "data/source/free_reduced_lunch"
dir.create(dest_dir, showWarnings = FALSE, recursive = TRUE)

for (school_year in names(files)) {
  filename <- files[[school_year]]
  url <- paste0(base_url, "/", URLencode(filename))

  response <- GET(url, user_agent("Mozilla/5.0"))
  stop_for_status(response)

  # Named ourselves (rather than trusting the published filename) so every
  # file consistently encodes its school year, which
  # build_free_reduced_lunch.R relies on. The original extension is kept
  # since readxl needs it to tell .xls from .xlsx.
  ext <- tools::file_ext(filename)
  dest_filename <- paste0("frl_", gsub("-", "", school_year), ".", ext)

  dest_path <- file.path(dest_dir, dest_filename)
  writeBin(content(response, "raw"), dest_path)
  message("Downloaded ", school_year, " -> ", dest_path)
}
