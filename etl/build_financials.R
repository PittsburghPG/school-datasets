# ETL: prep PA school district & charter school revenue and expenditure
# data. Reads raw AFR workbooks from data/source/financials (see
# download_financials.R) and writes cleaned parquet files to public/.
#
# Every source file's first column is a "cat" (category) code: 1 = school
# district, 3 = career/tech center, 4 = charter school (including cyber
# charters, which are not broken out separately), 6 = intermediate unit.
# Only 1 and 4 are kept, matching the school districts + charters scope of
# the rest of this repo's datasets.
#
# School-level metadata (LEA name, type, county) is intentionally left out;
# that comes from a separate lookup file, same as demographics/enrollment.

library(tidyverse)
library(readxl)
library(here)
library(arrow)

source_dir <- here("data/source/financials")

# "2024-25" -> 2024 (first year of the school year), matching the
# school_year convention used by the other ETL scripts in this repo.
first_year <- function(sheet_or_label) {
  as.integer(str_extract(sheet_or_label, "^\\d{4}"))
}

clean_account_cols <- function(df) {
  df |>
    rename_with(~ "cat", any_of(c("Cat", "Ctgy", "Ctg", "...1"))) |>
    filter(cat %in% c(1, 4)) |>
    rename_with(
      \(nm) if_else(
        str_detect(nm, "\\d{3,4}$"),
        paste0("acct_", str_extract(nm, "\\d{3,4}$")),
        nm
      ),
      .cols = -c(cat, AUN)
    )
}

# ---- revenue: detailed (full account-level detail, broken down by source
# -- local/state/federal/other -- each published as its own workbook
# bundling every school year; one sheet per school year) ----

rev_detailed_sources <- c(
  "afr-localrev-1516-2425.xlsx",
  "afr-staterev-1516-2425.xlsx",
  "afr-federalrev-1516-2425.xlsx",
  "afr-otherrev-1516-2425.xlsx"
)

read_rev_detailed_sheet <- function(file, sheet) {
  read_excel(file, sheet = sheet) |>
    clean_account_cols() |>
    select(au_number = AUN, starts_with("acct_")) |>
    mutate(school_year = first_year(sheet), au_number = as.character(as.integer(au_number)))
}

rev_detailed <- rev_detailed_sources |>
  map(\(source) {
    file <- file.path(source_dir, source)
    excel_sheets(file) |>
      map(\(sheet) read_rev_detailed_sheet(file, sheet)) |>
      list_rbind()
  }) |>
  # each source contributes a disjoint set of acct_ columns (6xxx/7xxx/8xxx/
  # 9xxx), so join them side by side into one row per year/au_number before
  # pivoting to long
  reduce(full_join, by = c("school_year", "au_number")) |>
  select(school_year, au_number, starts_with("acct_")) |>
  # account codes are a homogeneous repeating dimension (every acct_ column
  # is a dollar amount), so this goes long: one row per year/au_number/
  # account rather than ~190 sparse acct_ columns
  pivot_longer(
    starts_with("acct_"),
    names_to = "account",
    names_prefix = "acct_",
    names_transform = as.integer,
    values_to = "amount"
  ) |>
  filter(!is.na(amount)) |>
  arrange(au_number, school_year, account)

write_parquet(rev_detailed, here("public", "financials_revenue_detailed.parquet"))

# ---- expenditures: detailed (full account-level detail; one sheet per
# school year) ----

exp_detailed_file <- file.path(source_dir, "afr-exp-1516-2425.xlsx")
exp_detailed_sheets <- excel_sheets(exp_detailed_file)
exp_detailed_sheets <- exp_detailed_sheets[str_detect(exp_detailed_sheets, "^\\d{4}-\\d{2}$")]

exp_detailed <- map(exp_detailed_sheets, \(sheet) {
  read_excel(exp_detailed_file, sheet = sheet) |>
    clean_account_cols() |>
    # the workbook's own "Total Expenditures" column is dropped here rather
    # than carried as a repeated value on every long row: it's redundant
    # with summing this table's own top-level rollup codes (1000/2000/3000/
    # 4000/5000)
    select(au_number = AUN, starts_with("acct_")) |>
    mutate(school_year = first_year(sheet), au_number = as.character(as.integer(au_number)))
}) |>
  list_rbind() |>
  arrange(au_number, school_year) |>
  pivot_longer(
    starts_with("acct_"),
    names_to = "account",
    names_prefix = "acct_",
    names_transform = as.integer,
    values_to = "amount"
  ) |>
  select(school_year, au_number, account, amount) |>
  filter(!is.na(amount)) |>
  arrange(au_number, school_year, account)

write_parquet(exp_detailed, here("public", "financials_expenditures_detailed.parquet"))

# ---- general fund balance (committed/assigned/unassigned components only
# -- accounts 0830/0840/0850, no other fund balance components or a total
# are published in this file; one workbook bundling every school year, one
# sheet per school year) ----

fund_balance_file <- file.path(source_dir, "afr-genfundbalance-1516-2425.xlsx")
fund_balance_sheets <- excel_sheets(fund_balance_file)

fund_balance <- map(fund_balance_sheets, \(sheet) {
  read_excel(fund_balance_file, sheet = sheet) |>
    clean_account_cols() |>
    select(au_number = AUN, starts_with("acct_")) |>
    mutate(school_year = first_year(sheet), au_number = as.character(as.integer(au_number)))
}) |>
  list_rbind() |>
  arrange(au_number, school_year)

write_parquet(fund_balance, here("public", "financials_general_fund_balance.parquet"))

# ---- revenue: summary (broken down by source -- local/state/federal/other
# -- rather than by account; published as one workbook per school year,
# unlike the detailed file above which bundles all years together) ----

rev_summary_files <- list.files(source_dir, pattern = "^rev-summary-\\d{4}\\.xlsx$", full.names = TRUE)

rev_summary <- map(rev_summary_files, \(file) {
  # "rev-summary-1516.xlsx" -> 2015
  school_year <- as.integer(paste0("20", str_sub(str_extract(basename(file), "\\d{4}"), 1, 2)))

  read_excel(file, sheet = 1) |>
    rename_with(~ "cat", any_of(c("Cat", "Ctgy", "Ctg", "...1"))) |>
    filter(cat %in% c(1, 4)) |>
    # each source's total column (e.g. "Total Local Revenue 6000",
    # "Revenue from Federal Sources 8000") is named explicitly here rather
    # than via the generic acct_<code> convention used in the detailed
    # files, since this file only ever has one column per source; the local
    # taxes/other split and the %-of-total columns are also named explicitly
    rename_with(
      \(nm) case_when(
        str_starts(nm, "Total Revenue") ~ "total_revenue",
        str_starts(nm, "Local Taxes") ~ "local_taxes",
        str_starts(nm, "Local Other") ~ "local_other",
        str_detect(nm, "6000$") ~ "total_local",
        str_detect(nm, "7000$") ~ "total_state",
        str_detect(nm, "8000$") ~ "total_federal",
        str_detect(nm, "9000$") ~ "total_other",
        str_starts(nm, "Local % of Total Revenue") ~ "pct_local",
        str_starts(nm, "State % of Total Revenue") ~ "pct_state",
        str_starts(nm, "Federal % of Total Revenue") ~ "pct_federal",
        str_starts(nm, "Other % of Total Revenue") ~ "pct_other",
        .default = nm
      ),
      .cols = -c(cat, AUN)
    ) |>
    select(
      au_number = AUN, total_revenue, total_local, local_taxes, local_other,
      total_state, total_federal, total_other, starts_with("pct_")
    ) |>
    mutate(school_year = school_year, au_number = as.character(as.integer(au_number)))
}) |>
  list_rbind() |>
  arrange(au_number, school_year)

write_parquet(rev_summary, here("public", "financials_revenue_summary.parquet"))

# ---- expenditures: summary (broken down by function at a coarser level
# than the detailed file above; published as one workbook per school year) ----

exp_summary_files <- list.files(source_dir, pattern = "^exp-summary-\\d{4}\\.xlsx$", full.names = TRUE)

exp_summary <- map(exp_summary_files, \(file) {
  school_year <- as.integer(paste0("20", str_sub(str_extract(basename(file), "\\d{4}"), 1, 2)))

  read_excel(file, sheet = 1) |>
    rename_with(~ "cat", any_of(c("Cat", "Ctgy", "Ctg", "...1"))) |>
    filter(cat %in% c(1, 4)) |>
    rename_with(
      \(nm) case_when(
        str_starts(nm, "Total Expenditures") ~ "total_expenditures",
        str_starts(nm, "Current Expenditures") ~ "current_expenditures",
        str_starts(nm, "Actual") ~ "actual_instruction_expense",
        str_detect(nm, "\\d{3,4}$") ~ paste0("acct_", str_extract(nm, "\\d{3,4}$")),
        .default = nm
      ),
      .cols = -c(cat, AUN)
    ) |>
    # "Actual Instruction Expense" reads as all-NA logical in some years
    # instead of numeric, which breaks list_rbind() across years
    mutate(actual_instruction_expense = as.double(actual_instruction_expense)) |>
    select(au_number = AUN, total_expenditures, current_expenditures, actual_instruction_expense, starts_with("acct_")) |>
    mutate(school_year = school_year, au_number = as.character(as.integer(au_number)))
}) |>
  list_rbind() |>
  arrange(au_number, school_year)

write_parquet(exp_summary, here("public", "financials_expenditures_summary.parquet"))

# ---- expenditures: paid media advertising & sponsorships of public events
# (single year only, 2024-25, unaudited; published as a standalone
# "Miscellaneous" file rather than as part of the yearly detailed/summary
# series above) ----

paid_media_file <- file.path(source_dir, "exp-paidmediaadv-sponspubevents-2425.xlsx")

paid_media <- read_excel(paid_media_file, sheet = 1) |>
  rename_with(~ "cat", any_of(c("Cat", "Ctgy", "Ctg", "...1"))) |>
  # this file's own category coding differs from the other AFR files above
  # (2 = IU here, vs. 6 elsewhere) but 1 = SD and 4 = CS are consistent, so
  # the same filter applies
  filter(cat %in% c(1, 4)) |>
  rename_with(
    \(nm) if_else(
      str_detect(nm, "^\\d{4}-\\d{2} Total Expenditures"),
      "paid_media_advertising",
      nm
    )
  ) |>
  select(au_number = AUN, paid_media_advertising) |>
  mutate(school_year = 2024L, au_number = as.character(as.integer(au_number))) |>
  select(school_year, au_number, paid_media_advertising) |>
  arrange(au_number)

write_parquet(paid_media, here("public", "financials_paid_media_advertising.parquet"))
