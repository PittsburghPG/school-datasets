Repository consolidating multiple Pennsylvania education datasets.

Each dataset is pulled from a PA Department of Education (or PDE-affiliated)
source, cleaned into a tidy long-format table, and written to `public/` as a
parquet file. Most tables share `au_number` (PDE's Administrative Unit
Number, identifying the school district/charter/IU) and `school_number`
(4-digit, zero-padded) as join keys, plus a `school_year` column (the first
year of the school year, e.g. `2024` for SY 2024-2025).

## Repo layout

- `etl/download_*.R` -- downloads a dataset's raw source files into
  `data/source/<dataset>/` (gitignored; run these before the matching build
  script).
- `etl/build_*.R` -- reads the raw source files and writes the cleaned
  parquet table(s) to `public/`.
- `etl/build_db.R` -- loads the tables into a DuckDB database, checks them for
  duplicate keys, and publishes it. The default destination replaces the
  `pa_schools` database on MotherDuck and needs `MOTHERDUCK_TOKEN` in
  `~/.Renviron`; set `destination` to `"local"` to write
  `data/pa-schools.duckdb` instead.
- `etl/views.sql` -- saved views, recreated each time the database is built.
- `etl/run_all.R` -- runs every download script, every build script, then
  `build_db.R`.
- `public/` -- the cleaned, tidy output tables described below.
- `data/private/` -- tables that go into the database but aren't public
  (gitignored; see below).

## Tables

- `schools.parquet` -- School lookup/location table: one row per
  public/charter and private/nonpublic school PDE's EdNA registry has ever
  recorded, open or closed. Point-in-time snapshot, not a per-year series.
  (Source: [EdNA](https://www.edna.pa.gov/Screens/Extracts/wfExtracts.aspx))
- `demographics.parquet` -- Percent of a school's enrollment in each
  demographic category (economically disadvantaged, race/ethnicity, EL,
  special ed, foster care, homeless, military-connected, gender, gifted),
  plus a Title I flag. One row per school per year. (Source: "School Fast
  Facts", [FutureReadyPA Data Files](https://futurereadypa.org/Home/DataFiles))
- `free_reduced_lunch.parquet` -- October enrollment and the number and
  percent of students eligible for free and reduced-price lunch, one row
  per school food service site (building) per year, SY 2005-2006 to
  present. `au_number` is the sponsor's NSLP agreement number, which is the
  AUN for public school sponsors; `school_number` is filled only where the
  site number is a PDE school number. SY 2020-2021 and 2021-2022 are
  partial (most sponsors were left out under the COVID-19 Seamless Summer
  Option), and CEP sites report free eligibility derived from their
  identified student percentage. (Source: "Building Data Yearly Reports",
  [PA.gov Food and Nutrition page](https://www.pa.gov/agencies/education/programs-and-services/schools/food-and-nutrition))
- `enrollment.parquet` -- Combined public and private/nonpublic enrollment
  by grade, SY 2014-2015 to present. (Source: [PA.gov enrollment data
  page](https://www.pa.gov/agencies/education/data-and-reporting/enrollment.html))
- `enrollment_el.parquet` -- English Learner (EL/LEP) student counts by
  school. (Source: [PA.gov enrollment data
  page](https://www.pa.gov/agencies/education/data-and-reporting/enrollment.html))
- `financials_revenue_detailed.parquet` -- Full account-level revenue
  detail (accounts 6000-9999), one row per district per year per account.
  (Source: [Summary of Annual Financial Report
  Data](https://www.pa.gov/agencies/education/programs-and-services/schools/grants-and-funding/school-finances/financial-data/summary-of-annual-financial-report-data/afr-data-detailed))
- `financials_expenditures_detailed.parquet` -- Full account-level
  expenditure detail, one row per district per year per account. (Source:
  same as above)
- `financials_general_fund_balance.parquet` -- Committed/assigned/unassigned
  general fund balance components. (Source: same as above)
- `financials_revenue_summary.parquet` -- Revenue broken down by source
  (local/state/federal/other) at a coarser, summary level. (Source: same as
  above)
- `financials_expenditures_summary.parquet` -- Expenditures broken down by
  function at a coarser, summary level. (Source: same as above)
- `financials_paid_media_advertising.parquet` -- Paid media advertising &
  sponsorship-of-public-events expenditures. Single year only (SY
  2024-2025, unaudited). (Source: same as above)
- `performance_state_assessment.parquet` -- State assessment
  proficiency/advanced rates, test participation, and PVAAS academic
  growth, by subject. (Source: "Future Ready Performance Data",
  [FutureReadyPA Data Files](https://futurereadypa.org/Home/DataFiles))
- `performance_on_track.parquet` -- Attendance, chronic absenteeism,
  English language proficiency, and grade 3/7 reading & math checkpoints.
  (Source: same as above)
- `performance_college_career.parquet` -- Graduation rates, AP/IB/dual-
  enrollment participation, CTE program completion, industry credentials,
  and post-graduation outcomes. (Source: same as above)

### Database only

- `vaccination_rates` -- School vaccination and exemption counts for grades K,
  7 and 12. Compiled in a separate private repo, so the data isn't published
  here. `download_vaccinations.R` fetches it and needs `GITHUB_PAT` in
  `~/.Renviron` with access to that repo. Its `survey_year` column matches
  `school_year` in the other tables.
