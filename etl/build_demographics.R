# Consolidates a set of demographic data elements from every School Fast
# Facts workbook in data/source (see download_data.R) into one tidy data
# frame: one row per school per school year.
#
# The source files come in two schemas:
#   - SY 2017-2018 through 2020-2021: "long" format, one row per school per
#     data element, with the element name in DataElement and its value (as
#     a string) in DisplayValue.
#   - SY 2021-2022 onward: "wide" format, one row per school, with each data
#     element as its own column.
#
# Not every data element exists in every school year (e.g. Foster Care and
# Homeless are absent from a few early years); missing elements come out as
# NA rather than causing an error.

library(readxl)
library(dplyr)
library(tidyr)
library(purrr)
library(stringr)
library(arrow)

source_dir <- "data/source/demographics"

# DataElement label (long format) -> output column name.
long_element_map <- c(
  "Economically Disadvantaged" = "disadvantaged",
  "American Indian/Alaskan Native" = "american_indian",
  "Asian" = "asian",
  "Native Hawaiian or other Pacific Islander" = "native_hawaiian_pacific_islander",
  "Black/African American" = "black",
  "Hispanic" = "hispanic",
  "White" = "white",
  "2 or More Races" = "two_or_more_races",
  "English Learner" = "english_learner",
  "Special Education" = "special_education",
  "Foster Care" = "foster_care",
  "Homeless" = "homeless",
  "Military Connected" = "military_connected",
  "Female (School)" = "female",
  "Male (School)" = "male",
  "Percent of Gifted Students" = "gifted",
  "Title I School" = "title_i_school"
)

# Column name (wide format, lowercased) -> output column name.
wide_column_map <- c(
  "economicallydisadvantaged" = "disadvantaged",
  "americanindian_alaskannative" = "american_indian",
  "asian" = "asian",
  "nativehawaiianotherpacificislander" = "native_hawaiian_pacific_islander",
  "black" = "black",
  "hispanic" = "hispanic",
  "white" = "white",
  "twoormoreraces" = "two_or_more_races",
  "englishlearner" = "english_learner",
  "specialeducation" = "special_education",
  "fostercare" = "foster_care",
  "homeless" = "homeless",
  "militaryconnected" = "military_connected",
  "female" = "female",
  "male" = "male",
  "percentgiftedstudents" = "gifted",
  "titleischool" = "title_i_school"
)

pct_cols <- c(
  "disadvantaged", "american_indian", "asian",
  "native_hawaiian_pacific_islander", "black", "hispanic", "white",
  "two_or_more_races", "english_learner", "special_education",
  "foster_care", "homeless", "military_connected", "female", "male", "gifted"
)
element_cols <- c(pct_cols, "title_i_school")

school_year_from_filename <- function(path) {
  code <- str_match(basename(path), "SchoolFastFacts_(\\d{4})\\d{4}\\.xlsx")[, 2]
  as.integer(code)
}

# Yes/Y/No/N (any case) -> logical; anything else -> NA.
to_logical <- function(x) {
  x <- str_to_lower(str_trim(x))
  case_when(
    x %in% c("y", "yes", "true") ~ TRUE,
    x %in% c("n", "no", "false") ~ FALSE,
    TRUE ~ NA
  )
}

add_missing_cols <- function(df, cols) {
  missing <- setdiff(cols, names(df))
  df[missing] <- NA
  df
}

read_long_format <- function(df) {
  df$out_col <- long_element_map[str_trim(df$dataelement)]

  df %>%
    filter(!is.na(out_col)) %>%
    distinct(aun, schl, out_col, .keep_all = TRUE) %>%
    select(aun, schl, out_col, displayvalue) %>%
    pivot_wider(names_from = out_col, values_from = displayvalue) %>%
    add_missing_cols(element_cols) %>%
    mutate(across(all_of(pct_cols), ~ suppressWarnings(as.numeric(.x))),
           title_i_school = to_logical(title_i_school))
}

read_wide_format <- function(df) {
  rename_idx <- names(df) %in% names(wide_column_map)
  names(df)[rename_idx] <- unname(wide_column_map[names(df)[rename_idx]])

  df %>%
    add_missing_cols(element_cols) %>%
    mutate(across(all_of(pct_cols), ~ suppressWarnings(as.numeric(.x))),
           title_i_school = to_logical(title_i_school))
}

read_one_file <- function(path) {
  df <- suppressWarnings(read_excel(path, sheet = 1, guess_max = 1e5))
  names(df) <- tolower(names(df))

  out <- if ("dataelement" %in% names(df)) read_long_format(df) else read_wide_format(df)

  out %>%
    mutate(
      school_year = school_year_from_filename(path),
      au_number = as.character(aun),
      school_number = str_pad(as.character(schl), width = 4, side = "left", pad = "0")
    ) %>%
    select(school_year, au_number, school_number, all_of(element_cols))
}

files <- list.files(
  source_dir,
  pattern = "^SchoolFastFacts_\\d{8}\\.xlsx$",
  full.names = TRUE
)

school_demographics <- map_dfr(files, read_one_file) %>%
  arrange(school_year, au_number, school_number) %>%
  mutate(
    across(c(au_number, school_number), as.character),
    school_year = as.integer(school_year),
    across(all_of(pct_cols), as.numeric),
    title_i_school = as.logical(title_i_school)
  )

dest_path <- "public/demographics.parquet"
write_parquet(school_demographics, dest_path)
message("Wrote ", nrow(school_demographics), " rows to ", dest_path)
