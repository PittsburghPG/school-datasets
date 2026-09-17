# Consolidates "EL/LEP Students by School" counts from every file in
# data/source/el (see download_enrollment_el.R) into one tidy data frame: one
# row per school per school year.
#
# The source files come in two layouts:
#   - SY 2014-2015 through 2016-2017: a single sheet, header 4 rows down.
#   - SY 2017-2018 onward: multiple sheets, with school-level counts on the
#     "By School" sheet, header 5 rows down.
# Both share the same five columns (AUN, LEA Name, School Number, School
# Name, EL/LEP Students) and end with a "Total" footer row (and sometimes a
# timestamp row) that must be dropped.

library(readxl)
library(dplyr)
library(stringr)
library(purrr)
library(arrow)

source_dir <- "data/source/el"

school_year_from_filename <- function(path) {
  code <- str_match(basename(path), "el_(\\d{4})\\d{4}\\.xlsx")[, 2]
  as.integer(code)
}

read_one_file <- function(path) {
  sheets <- excel_sheets(path)
  by_school_sheet <- sheets[str_detect(sheets, "By School")]

  df <- if (length(by_school_sheet) == 1) {
    read_excel(path, sheet = by_school_sheet, skip = 5, col_types = "text")
  } else {
    read_excel(path, sheet = 1, skip = 4, col_types = "text")
  }

  names(df) <- c("aun", "lea_name", "school_number", "school_name", "el_students")

  df %>%
    filter(str_detect(aun, "^[0-9]+$")) %>%
    transmute(
      school_year = school_year_from_filename(path),
      au_number = aun,
      school_number = str_pad(school_number, width = 4, side = "left", pad = "0"),
      enrollment = as.numeric(el_students)
    )
}

files <- list.files(
  source_dir,
  pattern = "^el_\\d{8}\\.xlsx$",
  full.names = TRUE
)

el_counts <- map_dfr(files, read_one_file) %>%
  arrange(school_year, au_number, school_number)

dest_path <- "public/enrollment_el.parquet"
write_parquet(el_counts, dest_path)
message("Wrote ", nrow(el_counts), " rows to ", dest_path)
