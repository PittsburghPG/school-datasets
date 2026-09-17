# Builds a comprehensive school lookup table, public/schools.parquet: one
# row per public/charter and private/nonpublic school PDE's EdNA registry
# has ever recorded (see download_schools.R) -- open or closed, regardless
# of whether it shows up in this repo's other, enrollment-driven tables.
#
# Name, type, address, county, district, and open/closed status all come
# straight from EdNA, which is the authoritative registry for this
# information. `school_type` reuses EdNA's own category label (its "School
# District" LEA category is renamed to "Public School", matching this
# repo's convention elsewhere, and its Charter School category is split into
# "Cyber Charter School" using EdNA's own CyberSchoolInd flag; everything
# else is EdNA's category text as published). A handful of private-entity
# categories that aren't schools at all (Act 48 continuing-ed providers, and
# one "Miscellaneous" row) are dropped. `district` for a private school is
# only as granular as EdNA gets -- the containing Intermediate Unit, not a
# specific public school district. `status_date` is EdNA's own status
# effective date, parsed to an actual date.
#
# Coordinates prefer EdNA's own Latitude/Longitude first (it has them for
# most open schools and, unexpectedly, most closed public schools too).
# Where EdNA doesn't have one: public/charter schools fall back to the
# Latitude/Longitude PDE publishes in the most recent "School Fast Facts"
# workbook (see download_demographics.R / build_demographics.R); private
# schools fall back to geocoding EdNA's own structured address fields.
#
# EdNA and School Fast Facts disagree on a surprising number of public
# schools -- of ~2,900 schools with a coordinate in both, only 17% are
# within 100m of each other, and several hundred are tens to hundreds of km
# apart -- so every school's chosen coordinate is checked for plausibility:
# does it fall within (a 5km-buffered) its own ZIP code's Census ZCTA
# boundary? Whatever coordinate fails that check -- from EdNA, School Fast
# Facts, or a first-pass geocode -- gets (re-)geocoded from its own address
# (Census batch geocoder, then ArcGIS for whatever Census still can't
# place), and the plausibility check is run again on the result. A
# geocoding attempt that succeeds always replaces the original coordinate,
# even if the new one is still flagged, since a geocoded coordinate is
# empirically far more likely to be right (about 1% of geocoded coordinates
# fail this check vs. about 10% of EdNA's) -- but if geocoding can't place
# the address at all, the original (still-flagged) coordinate is kept
# rather than dropped, per the standing rule that a school never loses data
# it already had. `coord_plausible` is FALSE when the final coordinate
# fails the check, and NA when there's no coordinate, or its ZIP has no
# ZCTA on record, to check against.
#
# This is a point-in-time snapshot (not a per-year history like the other
# tables here): EdNA itself isn't published as a series of yearly
# snapshots, and re-geocoding thousands of private schools for a synthetic
# history isn't worth the cost. Re-run this script (after re-running
# download_schools.R) to refresh it.

library(readxl)
library(dplyr)
library(stringr)
library(purrr)
library(arrow)
library(tidygeocoder)
library(sf)
library(tigris)

options(tigris_use_cache = TRUE)

# ---- shared helpers ----

# Census batch geocoder, then ArcGIS for whatever it can't place. `df` must
# have a character `address` column; every other column is preserved.
geocode_addresses <- function(df) {
  census_result <- df %>%
    mutate(batch_num = ceiling(row_number() / 10000)) %>%
    group_split(batch_num) %>%
    map_dfr(\(batch) {
      batch %>%
        select(-batch_num) %>%
        geocode(address = address, method = "census", mode = "batch")
    })

  census_matched <- census_result %>% filter(!is.na(lat)) %>% mutate(coord_source = "census_geocoder")
  census_failed <- census_result %>% filter(is.na(lat))

  message(nrow(census_matched), " / ", nrow(df), " matched via Census; retrying ", nrow(census_failed), " via ArcGIS...")

  arcgis_result <- if (nrow(census_failed) > 0) {
    census_failed %>%
      select(-lat, -long) %>%
      geocode(address = address, method = "arcgis") %>%
      mutate(coord_source = if_else(!is.na(lat), "arcgis_geocoder", NA_character_))
  } else {
    census_failed %>% mutate(coord_source = NA_character_)
  }

  bind_rows(census_matched, arcgis_result) %>%
    rename(latitude = lat, longitude = long)
}

# Does each row's (latitude, longitude) fall inside its own `zip`'s
# (buffered) ZCTA boundary? NA where there's no coordinate, no zip, or the
# zip has no ZCTA in `zctas_sf` to check against.
check_plausible <- function(df, zctas_sf) {
  has_coord <- df %>% mutate(.row = row_number()) %>% filter(!is.na(latitude), !is.na(zip))
  pts <- st_as_sf(has_coord, coords = c("longitude", "latitude"), crs = 4326, remove = FALSE) %>%
    st_transform(5070)

  plausible <- rep(NA, nrow(pts))
  for (z in unique(pts$zip)) {
    idx <- which(pts$zip == z)
    zpoly <- zctas_sf %>% filter(zip == z)
    plausible[idx] <- if (nrow(zpoly) == 0) NA else lengths(st_intersects(pts[idx, ], zpoly)) > 0
  }

  out <- rep(NA, nrow(df))
  out[has_coord$.row] <- plausible
  out
}

# ---- public/charter: EdNA roster + state-provided coordinates ----

pub_raw <- suppressWarnings(read_excel("data/source/edna/edna_public_schools.xlsx", sheet = 1, col_types = "text"))

public_schools <- pub_raw %>%
  # a handful of schools have more than one row (e.g. successive charter
  # renewal periods); prefer an Open-status row if one exists, then keep
  # the first remaining row for that school
  arrange(desc(SchoolStatus == "Open")) %>%
  distinct(SchoolAUNNum, SchoolBranchNum, .keep_all = TRUE) %>%
  transmute(
    au_number = as.character(as.integer(SchoolAUNNum)),
    school_number = str_pad(as.character(as.integer(SchoolBranchNum)), width = 4, side = "left", pad = "0"),
    school_name = SchoolName,
    school_type = case_when(
      LEACategory == "School District" ~ "Public School",
      LEACategory == "Charter School" & CyberSchoolInd == "TRUE" ~ "Cyber Charter School",
      TRUE ~ LEACategory
    ),
    school_address = SchoolLocationAddressLine1,
    city = SchoolLocationCity,
    state = str_to_upper(SchoolLocationState),
    county = SchoolCountyName,
    zip = SchoolLocationZipCode,
    district = LEAInstName,
    status = SchoolStatus,
    status_date = as.Date(SchoolStatusEffDate, format = "%m/%d/%Y"),
    edna_lat = as.numeric(Latitude),
    edna_long = as.numeric(Longitude)
  )

latest_demographics_file <- function() {
  files <- list.files("data/source/demographics", pattern = "^SchoolFastFacts_\\d{8}\\.xlsx$", full.names = TRUE)
  years <- as.integer(str_match(basename(files), "SchoolFastFacts_(\\d{4})\\d{4}\\.xlsx")[, 2])
  files[[which.max(years)]]
}

demo_coords <- suppressWarnings(read_excel(latest_demographics_file(), sheet = 1, col_types = "text")) %>%
  transmute(
    au_number = as.character(as.integer(AUN)),
    school_number = str_pad(as.character(as.integer(Schl)), width = 4, side = "left", pad = "0"),
    demo_lat = as.numeric(Latitude),
    demo_long = as.numeric(Longitude)
  )

public_coords <- public_schools %>%
  left_join(demo_coords, by = c("au_number", "school_number")) %>%
  mutate(
    latitude = coalesce(edna_lat, demo_lat),
    longitude = coalesce(edna_long, demo_long),
    coord_source = case_when(
      !is.na(edna_lat) ~ "edna",
      !is.na(demo_lat) ~ "state_demographics",
      TRUE ~ NA_character_
    )
  )

# ---- private/nonpublic: EdNA roster, geocoded from EdNA's own address fields ----

priv_raw <- suppressWarnings(read_excel("data/source/edna/edna_private_schools.xlsx", sheet = 1, col_types = "text"))

# Not schools: Act 48 providers offer continuing-ed credit to licensed
# educators, and the lone "Miscellaneous" row isn't a school either.
non_school_categories <- c("Act 48 Independent Provider", "Miscellaneous")

private_schools <- priv_raw %>%
  filter(!Category %in% non_school_categories) %>%
  arrange(desc(StatusDescription == "Open")) %>%
  distinct(AUNumber, .keep_all = TRUE) %>%
  transmute(
    au_number = as.character(as.integer(AUNumber)),
    school_number = "0000",
    school_name = InstName,
    school_type = Category,
    school_address = LocationAddressLine1,
    city = LocationCity,
    state = str_to_upper(LocationState),
    county = CountyName,
    zip = LocationZipCode,
    district = IU,
    status = StatusDescription,
    status_date = as.Date(EffectiveDate, format = "%m/%d/%Y"),
    edna_lat = as.numeric(Latitude),
    edna_long = as.numeric(Longitude)
  )

# single-line address for geocoding, built from EdNA's own already-
# structured fields (no free-text parsing needed, unlike the old
# private-enrollment-workbook source this replaces)
build_address <- function(df) {
  df %>% mutate(address = if_else(
    !is.na(school_address) & !is.na(city) & !is.na(zip),
    paste(school_address, city, state, zip, sep = ", "),
    NA_character_
  ))
}

# EdNA's own coordinate is used as-is where present; only schools without
# one need geocoding at all.
has_edna_coord <- private_schools %>%
  filter(!is.na(edna_lat)) %>%
  mutate(latitude = edna_lat, longitude = edna_long, coord_source = "edna")

needs_geocoding <- private_schools %>% filter(is.na(edna_lat)) %>% build_address()

no_address <- needs_geocoding %>%
  filter(is.na(address)) %>%
  mutate(latitude = NA_real_, longitude = NA_real_, coord_source = NA_character_)

message("Geocoding ", sum(!is.na(needs_geocoding$address)), " private schools with no EdNA coordinate...")
geocoded <- needs_geocoding %>% filter(!is.na(address)) %>% geocode_addresses()

private_coords <- bind_rows(has_edna_coord, geocoded, no_address) %>%
  select(au_number, school_number, school_name, school_type, school_address, city, state,
         county, zip, district, status, status_date, latitude, longitude, coord_source)

# ---- combine, flag implausible coordinates, and re-geocode those ----

schools <- bind_rows(
  public_coords %>% select(au_number, school_number, school_name, school_type, school_address, city, state, county, zip, district, status, status_date, latitude, longitude, coord_source),
  private_coords
) %>%
  arrange(au_number, school_number)

zip_prefixes <- schools %>% filter(!is.na(zip)) %>% pull(zip) %>% str_sub(1, 2) %>% unique() %>% sort()
zctas_pa <- zctas(cb = TRUE, starts_with = zip_prefixes, year = 2020, progress_bar = FALSE) %>%
  st_transform(5070) %>%
  # buffered 5km so a school right at a ZIP boundary (or a coarse/slightly
  # off coordinate) isn't flagged just for landing in the neighboring ZIP
  st_buffer(5000) %>%
  transmute(zip = ZCTA5CE20)

schools$coord_plausible <- check_plausible(schools, zctas_pa)
message(sum(!schools$coord_plausible, na.rm = TRUE), " coordinates flagged as implausible on first pass.")

to_regeocode <- schools %>%
  filter(coord_plausible == FALSE) %>%
  select(-latitude, -longitude, -coord_source, -coord_plausible) %>%
  build_address()

message("Re-geocoding ", sum(!is.na(to_regeocode$address)), " schools with an implausible coordinate...")
regeocoded <- to_regeocode %>% filter(!is.na(address)) %>% geocode_addresses() %>% select(-address)

# rows a re-geocode actually returned a coordinate for get replaced
# (regardless of whether the new coordinate also fails the check -- see
# header comment); everything else keeps its original, still-flagged value
schools <- schools %>%
  left_join(regeocoded %>% select(au_number, school_number, new_lat = latitude, new_long = longitude, new_source = coord_source), by = c("au_number", "school_number")) %>%
  mutate(
    latitude = coalesce(new_lat, latitude),
    longitude = coalesce(new_long, longitude),
    coord_source = coalesce(new_source, coord_source)
  ) %>%
  select(-new_lat, -new_long, -new_source)

schools$coord_plausible <- check_plausible(schools, zctas_pa)
message(sum(!schools$coord_plausible, na.rm = TRUE), " coordinates flagged as implausible after re-geocoding.")

schools <- schools %>% select(-state)

dest_path <- "public/schools.parquet"
write_parquet(schools, dest_path)
message("Wrote ", nrow(schools), " rows to ", dest_path)
