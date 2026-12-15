# Build the pa-schools database from the parquet files in public/ and publish
# it to the destination set below.
#
# Run from the repo root after the build_*.R scripts:
#   source("etl/build_db.R")
#
# Every public/*.parquet file becomes a table of the same name, so new datasets
# are picked up automatically. The database is always built and checked in a
# local temporary file first, and only published if every duplicate check
# passes. The temporary file is deleted at the end.

library(DBI)
library(duckdb)

destination <- "motherduck"  # "motherduck", "local", or "s3"

db_name    <- "pa_schools"              # database name on MotherDuck
local_path <- "data/pa-schools.duckdb"  # file written when destination is "local"
views_file <- "etl/views.sql"           # saved views, created after the tables

# MotherDuck token, from ~/.Renviron (either spelling works).
md_token <- Sys.getenv("MOTHERDUCK_TOKEN", Sys.getenv("motherduck_token"))

# Columns that should uniquely identify a row. The build stops if a table has
# duplicates. Tables not listed are still loaded, just not checked.
keys <- list(
  schools                           = c("au_number", "school_number"),
  demographics                      = c("school_year", "au_number", "school_number"),
  free_reduced_lunch                = c("school_year", "au_number", "site_number"),
  enrollment                        = c("school_year", "au_number", "school_number", "grade"),
  enrollment_el                     = c("school_year", "au_number", "school_number"),
  financials_revenue_detailed       = c("school_year", "au_number", "account"),
  financials_expenditures_detailed  = c("school_year", "au_number", "account"),
  financials_general_fund_balance   = c("school_year", "au_number"),
  financials_revenue_summary        = c("school_year", "au_number"),
  financials_expenditures_summary   = c("school_year", "au_number"),
  financials_paid_media_advertising = c("school_year", "au_number"),
  performance_state_assessment      = c("school_year", "au_number", "school_number", "metric", "subgroup"),
  performance_on_track              = c("school_year", "au_number", "school_number", "metric", "subgroup"),
  performance_college_career        = c("school_year", "au_number", "school_number", "metric", "subgroup")
)

# Table descriptions, shown in DBeaver's table properties.
descriptions <- c(
  schools = "School lookup/location table: one row per public/charter and private/nonpublic school EdNA has ever recorded, open or closed. Point-in-time snapshot. Source: EdNA.",
  demographics = "Percent of a school's enrollment in each demographic category, plus a Title I flag. One row per school per year. Source: School Fast Facts, FutureReadyPA.",
  free_reduced_lunch = "Free and reduced-price lunch eligibility by building, SY 2005-2006 to present. SY 2020-21 and 2021-22 are partial (COVID-19 Seamless Summer Option). Percentages are 0-100. Source: PDE NSLP Building Data Yearly Reports.",
  enrollment = "Combined public and private/nonpublic enrollment by grade, SY 2014-2015 to present. Source: PA.gov enrollment data.",
  enrollment_el = "English Learner (EL/LEP) student counts by school. Source: PA.gov enrollment data.",
  financials_revenue_detailed = "Account-level revenue detail (accounts 6000-9999), one row per district per year per account. Source: PDE Annual Financial Report data.",
  financials_expenditures_detailed = "Account-level expenditure detail, one row per district per year per account. Source: PDE Annual Financial Report data.",
  financials_general_fund_balance = "Committed/assigned/unassigned general fund balance components. Source: PDE Annual Financial Report data.",
  financials_revenue_summary = "Revenue by source (local/state/federal/other) at a summary level. Source: PDE Annual Financial Report data.",
  financials_expenditures_summary = "Expenditures by function at a summary level. Source: PDE Annual Financial Report data.",
  financials_paid_media_advertising = "Paid media advertising and sponsorship-of-public-events expenditures. SY 2024-2025 only, unaudited. Source: PDE Annual Financial Report data.",
  performance_state_assessment = "State assessment proficiency/advanced rates, test participation, and PVAAS growth, by subject. Long format: metric, subgroup, value. Source: Future Ready Performance Data, FutureReadyPA.",
  performance_on_track = "Attendance, chronic absenteeism, English language proficiency, and grade 3/7 reading and math checkpoints. Long format: metric, subgroup, value. Source: Future Ready Performance Data, FutureReadyPA.",
  performance_college_career = "Graduation rates, AP/IB/dual enrollment, CTE completion, industry credentials, and post-graduation outcomes. Long format: metric, subgroup, value. Source: Future Ready Performance Data, FutureReadyPA."
)

# Column descriptions.
column_descriptions <- list(
  free_reduced_lunch = c(
    school_year   = "First year of the school year (2024 = SY 2024-2025)",
    au_number     = "Sponsor's NSLP agreement number; equals the AUN for public school sponsors",
    school_number = "4-digit PDE school number; NULL when the site number isn't one",
    site_number   = "PDE food service site number (9 digits, or 10 for newer IDs)",
    cep           = "Community Eligibility Provision site; NULL before SY 2014-2015 and in 2021-2022"
  )
)

# Rows to drop while loading. These two files have blank SY 2023 rows (no AUN,
# no values) from the source spreadsheet. Better fixed in build_performance.R;
# once it is, delete these lines.
filters <- c(
  performance_on_track         = "au_number IS NOT NULL",
  performance_state_assessment = "au_number IS NOT NULL"
)


# Check settings ---------------------------------------------------------------

destination <- match.arg(destination, c("motherduck", "local", "s3"))

if (destination == "motherduck" && !nzchar(md_token)) {
  stop("No MotherDuck token found. Add MOTHERDUCK_TOKEN=... to ~/.Renviron and restart R.")
}
if (destination == "s3") {
  stop("The S3 destination isn't set up yet.")
}


# Build and check locally ------------------------------------------------------

tmp_path <- file.path(tempdir(), "pa-schools-build.duckdb")
unlink(c(tmp_path, paste0(tmp_path, ".wal")))

drv <- duckdb(tmp_path)
con <- dbConnect(drv)

close_db <- function() {
  dbDisconnect(con)
  duckdb_shutdown(drv)
}

name <- function(x) dbQuoteIdentifier(con, x)
text <- function(x) dbQuoteString(con, x)

# Adds the table and column descriptions to whichever database is in use.
add_descriptions <- function() {
  for (tbl in intersect(names(descriptions), loaded)) {
    dbExecute(con, paste("COMMENT ON TABLE", name(tbl), "IS", text(descriptions[[tbl]])))
  }
  for (tbl in intersect(names(column_descriptions), loaded)) {
    for (col in names(column_descriptions[[tbl]])) {
      dbExecute(con, paste0("COMMENT ON COLUMN ", name(tbl), ".", name(col), " IS ",
                            text(column_descriptions[[tbl]][[col]])))
    }
  }
}

# Runs each statement in etl/views.sql. Statements are split on semicolons at
# the end of a line.
create_views <- function() {
  if (!file.exists(views_file)) return(invisible())
  sql <- paste(readLines(views_file, warn = FALSE), collapse = "\n")
  for (stmt in strsplit(sql, ";[ \t]*(\n|$)")[[1]]) {
    code <- gsub("--[^\n]*", "", stmt)  # ignore comment-only chunks
    if (nzchar(trimws(code))) dbExecute(con, stmt)
  }
}

loaded <- character()

for (path in list.files("public", pattern = "\\.parquet$", full.names = TRUE)) {
  tbl <- tools::file_path_sans_ext(basename(path))

  where <- if (tbl %in% names(filters)) paste("WHERE", filters[[tbl]]) else ""
  dbExecute(con, paste("CREATE TABLE", name(tbl), "AS FROM read_parquet(", text(path), ")", where))
  loaded <- c(loaded, tbl)

  if (tbl %in% names(keys)) {
    key <- paste(name(keys[[tbl]]), collapse = ", ")
    dupes <- dbGetQuery(con, paste(
      "SELECT count(*) AS n FROM (SELECT 1 FROM", name(tbl), "GROUP BY", key, "HAVING count(*) > 1)"
    ))$n
    if (dupes > 0) {
      close_db()
      unlink(tmp_path)
      stop(tbl, ": ", dupes, " duplicate key(s) on (", paste(keys[[tbl]], collapse = ", "),
           "). Nothing was published.")
    }
  } else {
    message(tbl, ": no key listed in etl/build_db.R, so it wasn't checked for duplicates")
  }
}

add_descriptions()

# Creating the views here also tests them: a broken view stops the build
# before anything is published.
tryCatch(create_views(), error = function(e) {
  close_db()
  unlink(tmp_path)
  stop("A view in ", views_file, " failed, so nothing was published:\n", conditionMessage(e), call. = FALSE)
})


# Publish ----------------------------------------------------------------------

if (destination == "motherduck") {
  # R's duckdb doesn't connect to MotherDuck on its own: load the extension,
  # hand it the token, then attach.
  dbExecute(con, "INSTALL motherduck")
  dbExecute(con, "LOAD motherduck")
  dbExecute(con, paste("SET motherduck_token =", text(md_token)))
  dbExecute(con, "ATTACH 'md:'")

  # Uploads the whole local build, replacing the previous version.
  dbExecute(con, paste("CREATE OR REPLACE DATABASE", name(db_name), "FROM CURRENT_DATABASE()"))

  # Make sure the descriptions and views made it across.
  dbExecute(con, paste("USE", name(db_name)))
  add_descriptions()
  create_views()

  tables <- dbGetQuery(con, paste(
    "SELECT table_name, estimated_size AS rows FROM duckdb_tables()",
    "WHERE database_name =", text(db_name), "ORDER BY table_name"
  ))
  close_db()
  unlink(tmp_path)
  message("Published ", nrow(tables), " tables to MotherDuck as ", db_name)
}

if (destination == "local") {
  tables <- dbGetQuery(con, "SELECT table_name, estimated_size AS rows FROM duckdb_tables() ORDER BY table_name")
  close_db()
  file.copy(tmp_path, local_path, overwrite = TRUE)
  unlink(tmp_path)
  message("Built ", local_path, " with ", nrow(tables), " tables")
}

print(tables)
