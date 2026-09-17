library(tidyverse)
library(readxl)
library(janitor)
library(here)
library(arrow)

# ============================================================
# Parses the raw public and private enrollment source files and
# writes a single long/tidy enrollment file: one row per school
# per year per grade, across all school types (public, charter,
# private) and all years (2014-2025).
# ============================================================

# ------------------------------------------------------------
# Part A: Public schools, 2014-2025 — one row per school per
# year with one column per grade.
# ------------------------------------------------------------

public_folder <- here("data/source/public")
public_files <- list.files(public_folder, pattern = "\\.xlsx?$", full.names = TRUE) |> sort()
public_years <- 2014:2025 |> head(length(public_files))

if (length(public_files) != length(public_years)) {
  warning("Number of public Excel files does not match number of years. Adjusting automatically.")
}

public_col_names <- c(
  "au_number", "district", "type", "county", "school_number", "school_name",
  "pka", "pkp", "pkf", "k4a", "k4p", "k4f", "k5a", "k5p", "k5f",
  "grade1", "grade2", "grade3", "grade4", "grade5", "grade6",
  "grade7", "grade8", "grade9", "grade10", "grade11", "grade12",
  "total"
)

public <- map2_dfr(public_files, public_years, function(file, year) {
  message("Parsing (public): ", basename(file), " -> school_year ", year)

  read_excel(
    file,
    sheet = 3,
    skip = 5,
    col_types = "text",
    col_names = public_col_names
  ) |>
    mutate(
      school_number = str_pad(school_number, width = 4, pad = "0"),
      across(matches("^(p|k|grade|total)"), as.numeric),
      school_year = year
    )
})

public <- public |>
  group_by(au_number, school_number) |>
  mutate(
    school_name = school_name[which.max(school_year)],
    district    = district[which.max(school_year)],
    type        = type[which.max(school_year)],
    county      = county[which.max(school_year)]
  ) |>
  ungroup() |>
  mutate(
    type = case_when(
      type %in% c("SD") ~ "Public School",
      type %in% c("CS") ~ "Charter School",
      type %in% c("Cyber CS") ~ "Cyber Charter School",
      type %in% c("COMCTC", "OCCCTC") ~ "Career and Technical Center",
      type %in% c(".", "SJCI") | is.na(type) ~ "Other",
      type %in% c("IU") ~ "Intermediate Unit"
    )
  )

write_rds(public, here("data/processed", "etl_public.rds"))

public_long <- public |>
  filter(school_number != "9999") |>
  transmute(
    school_year, au_number, school_number,
    pk = rowSums(across(any_of(c("pka", "pkp", "pkf"))), na.rm = TRUE),
    k4 = rowSums(across(any_of(c("k4a", "k4p", "k4f"))), na.rm = TRUE),
    k5 = rowSums(across(any_of(c("k5a", "k5p", "k5f"))), na.rm = TRUE),
    `1` = grade1, `2` = grade2, `3` = grade3, `4` = grade4,
    `5` = grade5, `6` = grade6, `7` = grade7, `8` = grade8,
    `9` = grade9, `10` = grade10, `11` = grade11, `12` = grade12
  ) |>
  pivot_longer(pk:`12`, names_to = "grade", values_to = "enrollment") |>
  filter(!is.na(enrollment))

# ------------------------------------------------------------
# Part B: Private schools, 2014-2023 (10 files)
#
# These files share one layout: Elementary / Secondary / Other
# Enrollment sheets, each with a two-row header (grade label +
# payment type), grade labels either NA-filled or duplicated
# across each pay-type pair. A "TOTALS"/"Grand Total" footer
# row must be dropped (au_number is non-numeric there).
# ------------------------------------------------------------

fill_forward <- function(x) {
  last <- NA_character_
  for (i in seq_along(x)) {
    if (!is.na(x[i]) && x[i] != "") last <- x[i]
    x[i] <- last
  }
  x
}

slugify <- function(x) x |> str_to_lower() |> str_replace_all("[^a-z0-9]", "")

standardize_grade <- function(slug) {
  case_when(
    slug == "k4" ~ "k4",
    slug == "k5" ~ "k5",
    slug %in% c("7e", "7s") ~ "7",
    slug %in% c("8e", "8s") ~ "8",
    slug %in% c("eug", "sug") ~ "ungraded",
    slug %in% c("nursery", "specialedpreschoolk5", "specialedpreschoolnurseryages345") ~ "pk",
    str_detect(slug, "^[0-9]+$") ~ slug,
    TRUE ~ NA_character_
  )
}

parse_legacy_sheet <- function(file, sheet_num) {
  raw_header <- read_excel(file, sheet = sheet_num, col_names = FALSE, col_types = "text", n_max = 8)
  aun_row_idx <- which(raw_header[[1]] == "AUN")[1]

  grade_row <- as.character(raw_header[aun_row_idx, ])
  pay_row   <- as.character(raw_header[aun_row_idx + 1, ])
  grade_filled <- fill_forward(grade_row)

  n_col <- length(grade_row)
  col_names <- character(n_col)
  col_names[1:4] <- c("au_number", "institution", "iu", "county")

  for (i in 5:n_col) {
    grade_label <- grade_filled[i]
    pay_label <- pay_row[i]
    if (is.na(grade_label) || !(pay_label %in% c("Private Pay", "Fully Publicly Funded"))) {
      col_names[i] <- paste0("drop_", i)
      next
    }
    pay_slug <- if (pay_label == "Private Pay") "private_pay" else "public_funded"
    col_names[i] <- paste0(slugify(grade_label), "_", pay_slug)
  }

  data <- read_excel(
    file, sheet = sheet_num,
    skip = aun_row_idx + 1,
    col_names = col_names,
    col_types = "text"
  )

  data |>
    select(au_number, county, matches("_(private_pay|public_funded)$")) |>
    filter(str_detect(au_number, "^[0-9]+$")) |>  # drop TOTALS/Grand Total footer row
    pivot_longer(-c(au_number, county), names_to = "col", values_to = "enrollment") |>
    mutate(
      enrollment = parse_number(enrollment),
      grade_slug = str_remove(col, "_(private_pay|public_funded)$")
    ) |>
    group_by(au_number, county, grade_slug) |>
    summarise(enrollment = sum(enrollment, na.rm = TRUE), .groups = "drop")
}

parse_legacy_file <- function(file, year) {
  message("Parsing (private, legacy format): ", basename(file), " -> school_year ", year)

  elem  <- parse_legacy_sheet(file, 3)
  sec   <- parse_legacy_sheet(file, 4)
  other <- parse_legacy_sheet(file, 5)

  bind_rows(elem, sec, other) |>
    mutate(grade = standardize_grade(grade_slug)) |>
    filter(!is.na(grade)) |>
    group_by(au_number, grade) |>
    summarise(enrollment = sum(enrollment, na.rm = TRUE), .groups = "drop") |>
    mutate(
      school_year = year,
      school_number = "0000"
    )
}

private_folder <- here("data/source/private")
legacy_files <- tibble(file = list.files(private_folder, pattern = "\\.xlsx?$", full.names = TRUE)) |>
  mutate(year = as.integer(str_extract(basename(file), "(?<=nonpublic[ _])[0-9]{4}"))) |>
  filter(!is.na(year), year <= 2023)

private_legacy_long <- map2_dfr(legacy_files$file, legacy_files$year, parse_legacy_file)

# ------------------------------------------------------------
# Part C: Private schools, 2024-2025 (resident/non-resident
# split format: separate Nursery / Elementary / Secondary
# sheets for resident and non-resident students).
# ------------------------------------------------------------

read_split_sheet <- function(file, sheet) {
  read_excel(file, sheet = sheet, skip = 2, col_types = "text") |>
    clean_names() |>
    select(au_number, county = county_name, starts_with("private_pay_"), starts_with("public_funded_"))
}

parse_split_file <- function(file, year) {
  message("Parsing (private, resident-split format): ", basename(file), " -> school_year ", year)

  sheets <- map_dfr(3:8, ~ read_split_sheet(file, .x))

  sheets |>
    filter(str_detect(au_number, "^[0-9]+$")) |>
    pivot_longer(-c(au_number, county), names_to = "col", values_to = "enrollment") |>
    mutate(
      enrollment = parse_number(enrollment),
      grade_slug = slugify(str_remove(col, "^(private_pay_|public_funded_)"))
    ) |>
    mutate(grade = standardize_grade(grade_slug)) |>
    filter(!is.na(grade)) |>
    group_by(au_number, grade) |>
    summarise(enrollment = sum(enrollment, na.rm = TRUE), .groups = "drop") |>
    mutate(
      school_year = year,
      school_number = "0000"
    )
}

split_files <- tibble(file = list.files(private_folder, pattern = "\\.xlsx?$", full.names = TRUE)) |>
  mutate(year = as.integer(str_extract(basename(file), "(?<=nonpublic )[0-9]{4}"))) |>
  filter(!is.na(year), year >= 2024)

private_split_long <- map2_dfr(split_files$file, split_files$year, parse_split_file)

private_long <- bind_rows(private_legacy_long, private_split_long) |>
  select(school_year, au_number, school_number, grade, enrollment)

# ------------------------------------------------------------
# Combine + export
# ------------------------------------------------------------

enrollment_long <- bind_rows(public_long, private_long) |>
  filter(!is.na(enrollment), enrollment > 0) |>
  arrange(school_year, au_number, school_number, grade)

write_rds(enrollment_long, here("data/processed", "etl_long.rds"))
write_parquet(enrollment_long, here("public", "enrollment.parquet"))
