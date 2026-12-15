# Downloads school vaccination rates from the private
# jrcloutier/school-vaccinations repo, where they are cleaned and compiled.
#
# This repo is public and that data isn't, so the file goes to data/private/
# (gitignored), never public/. build_db.R loads it from there.
#
# Needs a GitHub token with read access to that repo, set as GITHUB_PAT in
# ~/.Renviron.

library(httr)

url <- paste0(
  "https://api.github.com/repos/jrcloutier/school-vaccinations/",
  "contents/data/public/rates.parquet?ref=main"
)
dest_path <- "data/private/vaccination_rates.parquet"

token <- Sys.getenv("GITHUB_PAT")
if (!nzchar(token)) {
  stop("No GitHub token found. Add GITHUB_PAT=... to ~/.Renviron and restart R.")
}

response <- GET(
  url,
  add_headers(
    Authorization = paste("Bearer", token),
    Accept = "application/vnd.github.raw+json"
  ),
  user_agent("pa-schools-etl")
)

# GitHub answers 404, not 403, when a token can't see a private repo.
if (status_code(response) == 404) {
  stop("Vaccination file not found. Check that GITHUB_PAT has read access to the repo.")
}
stop_for_status(response)

dir.create(dirname(dest_path), showWarnings = FALSE, recursive = TRUE)
writeBin(content(response, "raw"), dest_path)
message("Downloaded vaccination rates -> ", dest_path)
