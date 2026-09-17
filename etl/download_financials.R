# Download raw source workbooks into data/source/ (gitignored). Run this
# before build_data.R to rebuild the repo's data from scratch.
#
# All AFR (Annual Financial Report) workbooks come from the PA Department of
# Education's "Summary of Annual Financial Report Data" page:
# https://www.pa.gov/agencies/education/programs-and-services/schools/grants-and-funding/school-finances/financial-data/summary-of-annual-financial-report-data/afr-data-detailed
#
# That page links two kinds of workbook:
#   - detailed: one file per revenue/expenditure source, each bundling all
#     school years (2015-16 through 2024-25) into one workbook with a sheet
#     per year
#   - summary-level: one file per school year, each bundling revenue and
#     expenditures for that year
#
# Enrollment data comes from a separate PDE page (public school enrollment
# reports), not from the AFR page above.

library(here)

detailed_base <- "https://www.pa.gov/content/dam/copapwp-pagov/en/education/documents/schools/grants-and-funding/school-finances/summary-of-afr-data/afr-data-detailed"

sources <- c(
  # detailed revenue, split by source (local/state/federal/other)
  "afr-localrev-1516-2425.xlsx" =
    paste0(detailed_base, "/finances%20afr%20localrev%201516-2425.xlsx"),
  "afr-staterev-1516-2425.xlsx" =
    paste0(detailed_base, "/finances%20afr%20staterev%201516-2425.xlsx"),
  "afr-federalrev-1516-2425.xlsx" =
    paste0(detailed_base, "/finances%20afr%20federalrev%201516-2425.xlsx"),
  "afr-otherrev-1516-2425.xlsx" =
    paste0(detailed_base, "/finances%20afr%20otherrev%201516-2425.xlsx"),
  # detailed expenditures, full account-level detail
  "afr-exp-1516-2425.xlsx" =
    paste0(detailed_base, "/finances%20afr%20expdetail%201516-2425.xlsx"),
  # general fund balance (committed/assigned/unassigned components)
  "afr-genfundbalance-1516-2425.xlsx" =
    paste0(detailed_base, "/finances%20afr%20genfundbalance%201516-2425.xlsx"),
  # "Miscellaneous" section of the AFR data page; a standalone, single-year
  # (2024-25 only, unaudited) file rather than part of the yearly detailed/
  # summary series above
  "exp-paidmediaadv-sponspubevents-2425.xlsx" =
    paste0(detailed_base, "/exp-paidmediaadv_sponspubevents_2024-25.xlsx")
)

# Summary-level AFR revenue/expenditure data is published as one workbook per
# school year (unlike the detailed files above, which bundle all years into
# one workbook), so build those entries programmatically for 2015-16 through
# 2024-25
summary_base <- "https://www.pa.gov/content/dam/copapwp-pagov/en/education/documents/schools/grants-and-funding/school-finances/summary-of-afr-data/afr-data-summary-level"
summary_years <- sprintf("%d-%d", 2015:2024, 2016:2025)
summary_short <- paste0(substring(summary_years, 3, 4), substring(summary_years, 8, 9))

exp_summary <- setNames(
  paste0(summary_base, "/finances%20afr%20expenditures%20", summary_years, ".xlsx"),
  paste0("exp-summary-", summary_short, ".xlsx")
)

rev_summary <- setNames(
  paste0(summary_base, "/finances%20afr%20revenues%20", summary_years, ".xlsx"),
  paste0("rev-summary-", summary_short, ".xlsx")
)

sources <- c(sources, exp_summary, rev_summary)

dir.create(here("data/source/financials"), showWarnings = FALSE)

for (name in names(sources)) {
  download.file(
    sources[[name]],
    here("data/source/financials", name),
    mode = "wb"
  )
}
