# Rebuild everything: download the raw source files, rebuild the parquet
# files in public/, then build the database and publish it to the destination
# set in etl/build_db.R. By default that REPLACES the pa_schools database on
# MotherDuck.
#
# Run from the repo root:
#   source("etl/run_all.R")
#
# Only need the database? The public parquet files are already in git, so
# source("etl/download_vaccinations.R") (for the one private table) and then
# source("etl/build_db.R") is enough.

download <- TRUE  # FALSE to reuse the files already in data/source/ and data/private/

# data/ isn't in git, so a fresh clone has none of these folders, and some
# scripts assume they exist.
dir.create("data/source", recursive = TRUE, showWarnings = FALSE)
dir.create("data/processed", recursive = TRUE, showWarnings = FALSE)

run <- function(script) {
  message("\n==> ", script)
  started <- Sys.time()
  # A fresh environment for each script, so leftover objects from one
  # can't leak into the next.
  source(file.path("etl", script), local = new.env())
  message("    done in ", format(round(Sys.time() - started, 1)))
}

# Order matters only between phases: every download before any build, and
# the database last. Within a phase the scripts are independent.
downloads <- list.files("etl", pattern = "^download_.*\\.R$")
builds    <- setdiff(list.files("etl", pattern = "^build_.*\\.R$"), "build_db.R")

if (download) for (s in downloads) run(s)
for (s in builds) run(s)
run("build_db.R")
