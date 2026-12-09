# Consolidates the NSLP "Building Data Report" files in
# data/source/free_reduced_lunch (see download_free_reduced_lunch.R) into one
# tidy data frame: one row per building (school food service site) per
# school year, with October enrollment, free- and reduced-price-eligible
# counts, and the matching percentages.
#
# The source files come in three layouts:
#   - SY 2005-2006 through 2012-2013: a printed report on one sheet. Under
#     "School Type: <letter>" section headers, each sponsor's buildings are
#     listed and then followed by a sponsor subtotal row whose ID is the
#     sponsor's agreement number written with dashes (e.g. 112-01-110-3).
#     County and section subtotal rows are mixed in. Building rows are the
#     only ones with a building type code (1-4).
#   - SY 2013-2014 and 2014-2015: also a printed report, on the second
#     sheet, with grade-served flags and "Org Type: ..." section headers.
#     Sponsor subtotal rows follow each sponsor's buildings again, this time
#     with a plain 9-digit agreement number. They can be told apart because
#     their percent cells are text ("52.02 %"), where building rows hold
#     numbers. Building percentages are fractions (0-1) in these two years.
#   - SY 2015-2016 onward: a flat table on the second sheet with one row per
#     building and the sponsor's agreement number, name and type on every
#     row. Column positions shift (addresses added in 2017-2018, a Head Start
#     grade column in 2025-2026), so columns are matched by header name.
#
# SY 2020-2021 and 2021-2022 are incomplete at the source. During COVID-19
# most sponsors served meals under the Seamless Summer Option and were left
# out of these reports, so those two years cover only a small number of
# sponsors.
#
# Under the Community Eligibility Provision (CEP), a site's "free eligible"
# count is derived from its identified student percentage rather than from
# individual applications, so CEP sites often report 100% free (or a flat
# percentage across all of a sponsor's sites). The `cep` flag marks them
# where the source reports it (SY 2014-2015 onward, except 2021-2022).

library(readxl)
library(dplyr)
library(tidyr)
library(stringr)
library(purrr)
library(arrow)

source_dir <- "data/source/free_reduced_lunch"

# Sponsor type letter -> label, as spelled out in the SY 2013-2014+ files.
# The older files give only the letter.
sponsor_type_labels <- c(
  A = "Public School",
  B = "Private or Parochial School",
  C = "Public Residential Child Care Institution (RCCI)",
  D = "Private Residential Child Care Institution (RCCI)",
  G = "Private/Non-Profit Organization (SMP only)"
)

school_year_from_filename <- function(path) {
  code <- str_match(basename(path), "frl_(\\d{4})\\d{4}\\.xlsx?$")[, 2]
  as.integer(code)
}

parse_number <- function(x) {
  suppressWarnings(as.numeric(str_remove_all(x, "[%,\\s]")))
}

# "A. Public School" / "A" -> "Public School".
sponsor_type_label <- function(x) {
  letter <- str_match(x, "^\\s*([A-Z])\\b")[, 2]
  unname(sponsor_type_labels[letter])
}

# PDE's 4-digit school number, where the site number is one. Public school
# buildings are listed by their school number, zero-padded to 9 digits
# (000007302 -> 7302). Other sites (charter schools listed under their own
# AUN, private schools, newer 10-digit site IDs) have no school number here.
school_number_from_site <- function(site_number) {
  digits <- if_else(str_detect(coalesce(site_number, ""), "^\\d+$"), site_number, NA_character_)
  number <- as.numeric(digits)
  if_else(
    !is.na(number) & number < 10000,
    str_pad(as.character(number), width = 4, side = "left", pad = "0"),
    NA_character_
  )
}

# Site numbers are normally 9 digits, zero-padded (000007302), but the older
# files sometimes drop or add leading zeros (120, 00000490, 00000007322).
# Re-pad numeric site numbers under 1 billion to 9 digits; newer 10-digit
# IDs (5000001909) and non-numeric IDs (51-000-31) are left as published.
normalize_site_number <- function(site_number) {
  digits <- if_else(str_detect(coalesce(site_number, ""), "^\\d+$"), site_number, NA_character_)
  number <- as.numeric(digits)
  if_else(
    !is.na(number) & number < 1e9,
    str_pad(format(number, scientific = FALSE, trim = TRUE), width = 9, side = "left", pad = "0"),
    site_number
  )
}

# Shared by both printed-report layouts. `rows` holds the building and
# sponsor subtotal rows in sheet order, with `kind` set to "building" or
# "sponsor". Each building belongs to the first sponsor row below it.
attach_sponsors <- function(rows, path) {
  rows <- rows %>%
    mutate(group = cumsum(lag(kind == "sponsor", default = FALSE)))

  sponsors <- rows %>%
    filter(kind == "sponsor") %>%
    transmute(
      group,
      au_number = str_remove_all(site_number, "-"),
      sponsor_name = building_name,
      sponsor_enrollment = enrollment
    )

  buildings <- rows %>%
    filter(kind == "building") %>%
    left_join(sponsors, by = "group")

  if (anyNA(buildings$au_number)) {
    stop(basename(path), ": buildings with no sponsor subtotal row below them")
  }

  # Each sponsor's buildings should add up to its subtotal row; if they
  # don't, a subtotal row may have been misclassified. One known mismatch is
  # in the source itself: the School District of Philadelphia's 2014-2015
  # subtotal is 362 students higher than the sum of its listed buildings.
  mismatched <- buildings %>%
    group_by(group, au_number) %>%
    summarise(ok = isTRUE(all.equal(sum(enrollment), first(sponsor_enrollment))), .groups = "drop") %>%
    filter(!ok)
  if (nrow(mismatched) > 0) {
    message(
      basename(path), ": building enrollments don't sum to the sponsor ",
      "subtotal for agreement number(s) ", paste(mismatched$au_number, collapse = ", ")
    )
  }

  select(buildings, -group, -sponsor_enrollment)
}

# SY 2005-2006 through 2012-2013.
read_report_2005 <- function(path) {
  raw <- read_excel(path, sheet = 1, col_names = FALSE, col_types = "text", .name_repair = "minimal")
  names(raw) <- c(
    "id", "name", "building_type", "enrollment", "free_eligible",
    "reduced_eligible", "pct_free", "pct_reduced", "pct_free_reduced"
  )

  raw %>%
    mutate(
      sponsor_type = if_else(id %in% "School Type:", sponsor_type_label(name), NA_character_)
    ) %>%
    fill(sponsor_type) %>%
    mutate(
      kind = case_when(
        is.na(parse_number(enrollment)) ~ NA_character_,
        !is.na(building_type) & id != "School Type:" ~ "building",
        is.na(building_type) & str_detect(coalesce(id, ""), "^\\d{3}-\\d{2}-\\d{3}-\\d$") ~ "sponsor"
      )
    ) %>%
    filter(!is.na(kind)) %>%
    transmute(
      kind,
      sponsor_type,
      site_number = id,
      building_name = str_squish(name),
      cep = NA,
      across(c(enrollment, free_eligible, reduced_eligible, pct_free, pct_reduced, pct_free_reduced), parse_number)
    ) %>%
    attach_sponsors(path)
}

# SY 2013-2014 and 2014-2015.
read_report_2013 <- function(path) {
  raw <- read_excel(path, sheet = 2, col_names = FALSE, col_types = "text", .name_repair = "minimal")
  names(raw) <- paste0("x", seq_along(raw))

  # Find the count columns by their header labels, which sit in the first
  # few rows.
  header <- raw[1:10, ]
  col_of <- function(label) {
    which(map_lgl(header, ~ any(str_squish(.x) %in% label)))[1]
  }
  enrollment_col <- col_of("Enrollment")
  cep_col <- col_of("CEP")
  value_cols <- enrollment_col + 0:5
  # Grade-served flag columns (E, PK, K, 1-12) sit between the building
  # name and Enrollment.
  grade_cols <- (col_of("E")):(enrollment_col - 1)

  df <- tibble(
    id = raw[[1]],
    name = raw[[3]],
    enrollment = raw[[value_cols[1]]],
    free_eligible = raw[[value_cols[2]]],
    reduced_eligible = raw[[value_cols[3]]],
    pct_free = raw[[value_cols[4]]],
    pct_reduced = raw[[value_cols[5]]],
    pct_free_reduced = raw[[value_cols[6]]],
    cep = if (is.na(cep_col)) NA_character_ else raw[[cep_col]],
    has_grade_flag = apply(raw[, grade_cols], 1, function(r) any(r %in% "Y"))
  )

  df <- df %>%
    mutate(
      id_text = coalesce(id, ""),
      is_org_header = str_detect(id_text, "^Org Type:") & !str_detect(id_text, "Total$"),
      is_label_row = str_detect(id_text, "^(Org Type|County|Grand Total|Building No)") |
        str_detect(id_text, "Subtotal$"),
      has_pct_text = str_detect(coalesce(pct_free, ""), "%") |
        str_detect(coalesce(pct_reduced, ""), "%") |
        str_detect(coalesce(pct_free_reduced, ""), "%")
    )

  df %>%
    mutate(
      sponsor_type = if_else(is_org_header, sponsor_type_label(str_remove(id, "^Org Type:\\s*")), NA_character_)
    ) %>%
    fill(sponsor_type) %>%
    filter(!is_label_row, !is.na(id), !is.na(parse_number(enrollment))) %>%
    # Most sponsor subtotal rows show their percentages as text ("52.02 %"),
    # but a few don't (e.g. Sharpsville Area SD in 2014-2015). Subtotal rows
    # also never carry grade-served flags, and every building row has at
    # least one, so either signal marks a subtotal.
    mutate(kind = if_else(has_pct_text | !has_grade_flag, "sponsor", "building")) %>%
    transmute(
      kind,
      sponsor_type,
      site_number = id,
      building_name = str_squish(name),
      cep = if (is.na(cep_col)) NA else coalesce(cep, "") == "Y",
      across(c(enrollment, free_eligible, reduced_eligible), parse_number),
      # Fractions in these two years; rescale to 0-100 like the others.
      across(c(pct_free, pct_reduced, pct_free_reduced), ~ parse_number(.x) * 100)
    ) %>%
    attach_sponsors(path)
}

# SY 2015-2016 onward.
read_table_2015 <- function(path) {
  raw <- read_excel(path, sheet = 2, col_names = FALSE, col_types = "text", .name_repair = "minimal")

  header_row <- which(apply(raw, 1, function(r) any(str_squish(r) %in% "Agreement Number")))[1]
  if (is.na(header_row)) stop(basename(path), ": no header row found")

  # "% Free / Reduced\nEnrollment" -> "freereducedenrollment", etc.
  header <- str_to_lower(str_remove_all(unlist(raw[header_row, ]), "[^A-Za-z]"))
  df <- raw[-seq_len(header_row), ]
  names(df) <- make.unique(coalesce(header, ""))

  column_map <- c(
    au_number = "agreementnumber",
    sponsor_name = "sponsor",
    sponsor_type = "sponsortype",
    site_number = "siteno",
    building_name = "buildingname",
    cep = "cep",
    enrollment = "enrollment",
    free_eligible = "freeeligible",
    reduced_eligible = "reducedeligible",
    pct_free = "freeenrollment",
    pct_reduced = "reducedenrollment",
    pct_free_reduced = "freereducedenrollment"
  )
  missing <- setdiff(column_map[names(column_map) != "cep"], names(df))
  if (length(missing) > 0) {
    stop(basename(path), ": missing columns ", paste(missing, collapse = ", "))
  }
  if (!"cep" %in% names(df)) df$cep <- NA_character_

  df %>%
    select(all_of(column_map)) %>%
    filter(str_detect(coalesce(au_number, ""), "^\\d+$"), !is.na(site_number)) %>%
    transmute(
      au_number,
      sponsor_name = str_squish(sponsor_name),
      sponsor_type = sponsor_type_label(sponsor_type),
      site_number,
      building_name = str_squish(building_name),
      # The 2021-2022 file has no CEP column at all; there it stays NA.
      cep = if (all(is.na(cep))) NA else coalesce(cep, "") == "Y",
      across(c(enrollment, free_eligible, reduced_eligible, pct_free, pct_reduced, pct_free_reduced), parse_number)
    )
}

read_one_file <- function(path) {
  school_year <- school_year_from_filename(path)

  df <- if (school_year <= 2012) {
    read_report_2005(path)
  } else if (school_year <= 2014) {
    read_report_2013(path)
  } else {
    read_table_2015(path)
  }

  # Correction of a known source error (the only site number changed by
  # this script). The SY 2005-2006 file lists Pittston Intermediate Center
  # (Pittston Area SD, AUN 118406602) under site number 6385, which is
  # Pittston Area Middle School's number, so the two buildings collide.
  # The Intermediate Center is 6622 in every other year (2006-2007 through
  # 2025-2026) and in PDE's EdNA school registry ("Pittston City Intrmd
  # Ctr"), while 6385 is consistently the middle school. Only the site
  # number is corrected; its counts are kept as published.
  if (school_year == 2005) {
    df <- df %>%
      mutate(site_number = if_else(
        au_number == "118406602" & building_name == "Pittston Intermediate Center",
        "000006622",
        site_number
      ))
  }

  df %>%
    transmute(
      school_year = school_year,
      au_number,
      school_number = school_number_from_site(site_number),
      site_number = normalize_site_number(site_number),
      cep,
      enrollment,
      free_eligible,
      reduced_eligible,
      # Computed from the counts rather than taken from the source: a few
      # published percentages disagree with their own counts (e.g. Conestoga
      # SHS 2018-2019 is off by a factor of 10, and Tulpehocken Area HS/MS
      # 2024-2025 use a different enrollment). NA when enrollment is 0 or
      # missing.
      pct_free = if_else(enrollment > 0, 100 * free_eligible / enrollment, NA_real_),
      pct_reduced = if_else(enrollment > 0, 100 * reduced_eligible / enrollment, NA_real_),
      pct_free_reduced = if_else(
        enrollment > 0,
        100 * (free_eligible + reduced_eligible) / enrollment,
        NA_real_
      )
    )
}

files <- list.files(
  source_dir,
  pattern = "^frl_\\d{8}\\.xlsx?$",
  full.names = TRUE
)

# Rows are kept as published (percentages aside; see read_one_file),
# including the source's own quirks: "Data Not Available" counts become NA.
# Pittston Intermediate Center's 2005-2006 site number is corrected in
# read_one_file. The other exception: rows identical in
# every output column are true duplicates and are dropped (Southern Fulton
# JSHS is listed twice in 2024-2025, differing only in name capitalization).
free_reduced_lunch <- map_dfr(files, read_one_file) %>%
  distinct() %>%
  arrange(school_year, au_number, site_number)

dest_path <- "public/free_reduced_lunch.parquet"
write_parquet(free_reduced_lunch, dest_path)
message("Wrote ", nrow(free_reduced_lunch), " rows to ", dest_path)
