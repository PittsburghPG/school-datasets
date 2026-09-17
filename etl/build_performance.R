# Consolidates PA Future Ready Index school performance measures from every
# workbook in data/source/performance (see download_performance.R) into
# three tidy long-format tables, one per measure category (State Assessment,
# School On Track, College & Career): one row per school per school year per
# measure per student subgroup.
#
# The source files come in two schemas:
#   - SY 2017-2018 through 2020-2021: "long" format, split across two sheets
#     by school name range (not by measure category, unlike the wide-format
#     years below), one row per school per data element, with the element's
#     name and subgroup embedded together in DataElement (e.g. "Percent
#     Graduation 4-Year Cohort  (All Student)") and its value (as a string)
#     in DisplayValue.
#   - SY 2021-2022 onward: "wide" format, one row per school, split across
#     three sheets by measure category (State Assessment / School On Track /
#     College Career Measures), with one column per metric x subgroup
#     combination.
#
# Only each measure's own reported value is kept here -- the companion
# StatewideAverage / ESSAGoal / ESSAGoalAnnualProgress / StateGoal /
# Goal2030 / PAFutureFirstSchool columns (goals, statewide averages, and
# progress-toward-goal) are dropped, since they're accountability context
# rather than the school's own measured value.
#
# IMPORTANT: measure names and definitions were substantially redesigned
# between SY 2020-2021 and SY 2021-2022 (e.g. "Percent Regular Attendance"
# became "Percent Persistent Attendance", grade-level reading/math
# checkpoints and chronic absenteeism were added, etc.). This script only
# unifies a `metric` name across that boundary where the two eras'
# descriptions are clearly the same measure, just reworded (see
# long_metric_map below); metrics whose definition may have changed keep
# distinct, era-specific slugs (suffixed `_legacy` for the pre-2021-2022
# ones) rather than guessing at equivalence. The `category` pillar for the
# pre-2021-2022 long-format years is inferred from each metric's name (those
# files don't sheet-split by category), matching how the same metric is
# categorized in the wide-format years.
#
# Values that aren't numeric (e.g. "IS" for insufficient subgroup size --
# PA suppresses a subgroup's value at a school when that subgroup has too
# few students there, roughly N<20 -- trend indicators like "reddown"/
# "green", "Suppress:<reason>", or literal "NA"/"--" placeholders) all
# become a plain NA `value` rather than being preserved, since none of them
# is itself a measured value. See the README for this limitation.

library(readxl)
library(dplyr)
library(tidyr)
library(purrr)
library(stringr)
library(arrow)

source_dir <- "data/source/performance"

# ---- shared helpers ----

# Matches companion columns/labels that report a goal, a statewide average,
# or progress toward a goal, rather than the school's own measured value.
exclude_prefix_re <- regex(
  "^(StatewideAverage|ESSAGoal|StateGoal|AnnualProgress|AnnualProgesss|AnnualPercent|Goal2030|PAFutureFirstSchool)",
  ignore_case = TRUE
)
exclude_label_re <- regex(
  "^(Statewide Average|ESSA Goal|State Goal|Annual Prog(r)?ess|Goal 2030|PA Future First)",
  ignore_case = TRUE
)

# Long-format years bundle in a handful of DataElement labels that aren't
# performance measures at all: population-share demographic elements
# (already covered by demographics.parquet), school/LEA metadata, and a
# "Number (District 1/2)"/"Percent (District 1/2)" comparison-district
# artifact found in a couple of SY 2019-2020 sheets.
long_non_performance_labels <- c(
  "2 or More Races", "American Indian/Alaskan Native", "Asian", "Black/African American",
  "Economically Disadvantaged", "English Learner", "Female", "Foster Care", "Hispanic",
  "Homeless", "Male", "Military Connected", "Native Hawaiian or other Pacific Islander",
  "Special Education", "Title I School", "White", "Percent of Gifted Students",
  "Career and Technical Programs", "Grades Offered", "Intermediate Unit Name",
  "Intermediate Unit Website", "Name", "School Address", "School Enrollment",
  "School Name", "School Zip Code", "Telephone Number", "Website",
  "Number", "Percent"
)

# subgroup token (wide format, after final "_") / parenthetical label (long
# format) -> output subgroup code. Uses the same vocabulary as
# demographics.parquet's element columns where the concept matches, so the
# two datasets can be joined on subgroup.
subgroup_map <- c(
  "AllStudent" = "all", "AllStudents" = "all", "AllStudentGroup" = "all",
  "All Student" = "all", "All Students" = "all", "All Student Group" = "all",
  "AmericanIndianAlaskaNative" = "american_indian", "American Indian/Alaska Native" = "american_indian",
  "Asian" = "asian",
  "HawaiianPacificIslander" = "native_hawaiian_pacific_islander", "Hawaiian/Pacific Islander" = "native_hawaiian_pacific_islander",
  "Black" = "black",
  "Hispanic" = "hispanic",
  "White" = "white",
  "2orMoreRaces" = "two_or_more_races", "2 or More Races" = "two_or_more_races",
  "EconomicallyDisadvantaged" = "disadvantaged", "Economically Disadvantaged" = "disadvantaged", "Ecomically Disadvantaged" = "disadvantaged",
  "EnglishLearner" = "english_learner", "English Learner" = "english_learner",
  "StudentswithDisabilities" = "special_education", "Students with Disabilities" = "special_education",
  "CombinedEthnicity" = "combined_ethnicity"
)

map_subgroup <- function(token) {
  out <- unname(subgroup_map[token])
  unmapped <- unique(token[!is.na(token) & is.na(out)])
  if (length(unmapped) > 0) stop("Unmapped subgroup token(s): ", paste(unmapped, collapse = ", "))
  if_else(is.na(token), "all", out)
}

# raw value string -> numeric value, or NA for anything non-numeric (status
# codes like "IS"/"Suppress:<reason>", or literal "NA"/"--" placeholders).
# SY 2020-2021 publishes some values with a literal trailing "%" (e.g.
# "65.9%") instead of a bare number like every other year; that's stripped
# before numeric coercion so it's still captured as a value.
parse_value <- function(x) {
  x <- str_squish(as.character(x))
  x[x %in% c("NA", "--", "")] <- NA
  suppressWarnings(as.numeric(str_remove(x, "%$")))
}

school_year_from_filename <- function(path) {
  code <- str_match(basename(path), "FutureReadyPerformance_(\\d{4})\\d{4}\\.xlsx")[, 2]
  as.integer(code)
}

# ---- wide format (SY 2021-2022 onward) ----

category_from_sheet <- c(
  "State Assessment Measures" = "state_assessment",
  "School On Track Measures" = "school_on_track",
  "College Career Measures" = "college_career"
)

# Column-name fixes applied before parsing, so every subgroup of a metric
# lands under the same key: two are typos within a single file (a missing
# "on"/"Percent", a "Compotent" misspelling), the rest are renames PDE made
# partway through the wide-format series (e.g. "Graduates" -> "12thGraders")
# for the same measure.
wide_rename_re <- c(
  "^PercentAdvancedELALiterature_" = "PercentAdvancedonELALiterature_",
  "^Graduation4YearCohort_" = "PercentGraduation4YearCohort_",
  "^NumberofgraduatesStudentsEnrolledinCTEProgram_" = "Numberof12thGradersStudentsEnrolledinCTEProgram_",
  "^PercentGraduatesCompetentorAdvancedIndustryStandardsBasedCompetencyAssessments_" = "Percent12thGradersCompetentorAdvancedIndustryStandardsBasedCompetencyAssessments_",
  "^PercentGraduatesRigorousCoursesofStudy_" = "Percent12thGradersRigorousCoursesofStudy_",
  "^PercentofGraduatesEarningIndustryRecognizedCredentials_" = "Percentof12thGradersEarningIndustryRecognizedCredentials_",
  "^PercentofGraduatesEarningScoringCompotentorAdvancedonNOCTINIMS_" = "Percentof12thGradersEarningScoringCompetentorAdvancedonNOCTINIMS_",
  "^PercentofGraduatesWhoCompletedWorkBasedLearningExperience_" = "Percentof12thGradersWhoCompletedWorkBasedLearningExperience_",
  "^PercentofGraduatesWhoTookAdvancedPlacementAPInternationalBaccalaureateIB_" = "Percentof12thGradersWhoTookAdvancedPlacementAPInternationalBaccalaureateIB_",
  "^PercentofGraduatesWhoTookinCollegeCourseOfferingsDualEnrollment_" = "Percentof12thGradersWhoTookinCollegeCourseOfferingsDualCreditEnrollment_"
)

# metric name (as published, camelCase) -> output slug
wide_metric_map <- c(
  # State Assessment Measures
  "PercentProficientorAdvancedonELALiterature" = "pct_proficient_or_advanced_ela",
  "PercentProficientorAdvancedonMathematicsAlgebra1" = "pct_proficient_or_advanced_math_algebra1",
  "PercentProficientorAdvancedonScienceBiology" = "pct_proficient_or_advanced_science_biology",
  "PercentAdvancedonELALiterature" = "pct_advanced_ela",
  "PercentAdvancedonMathematicsAlgebra1" = "pct_advanced_math_algebra1",
  "PercentAdvancedonScienceBiology" = "pct_advanced_science_biology",
  "PercentELALiteratureTestParticipation" = "pct_ela_test_participation",
  "PercentMathematicsAlgebraITestParticipation" = "pct_math_algebra1_test_participation",
  "PercentScienceBiologyTestParticipation" = "pct_science_biology_test_participation",
  "MeetingAnnualAcademicGrowthExpectations_PVAASELALiterature" = "pct_meeting_growth_expectations_ela",
  "MeetingAnnualAcademicGrowthExpectations_PVAASMathematicsAlgebra1" = "pct_meeting_growth_expectations_math_algebra1",
  "MeetingAnnualAcademicGrowthExpectations_PVAASScienceBiology" = "pct_meeting_growth_expectations_science_biology",
  # School On Track Measures
  "PercentEnglishLanguageProficiency" = "pct_english_language_proficiency",
  "PercentPersistentAttendance" = "pct_persistent_attendance",
  "NumberofStudentsChronicAbsent" = "num_students_chronic_absent",
  "PercentChronicAbsenteeism" = "pct_chronic_absenteeism",
  "PercentGrade3Reading" = "pct_grade3_reading",
  "PercentGrade7Mathematics" = "pct_grade7_mathematics",
  # College Career Measures
  "PercentGrade5Grade8andorGrade11CareerStandardsBenchmark" = "pct_career_standards_benchmark",
  "PercentGraduation4YearCohort" = "pct_graduation_4yr_cohort",
  "PercentGraduation5YearCohort" = "pct_graduation_5yr_cohort",
  "Percent12thGradersCompetentorAdvancedIndustryStandardsBasedCompetencyAssessments" = "pct_12th_competent_industry_competency_assessment",
  "PercentAdvancedonIndustryStandardsBasedCompetencyAssessments" = "pct_advanced_industry_competency_assessment",
  "Percent12thGradersRigorousCoursesofStudy" = "pct_12th_rigorous_courses_of_study",
  "PercentofAdvancedPlacementAPInternationalBaccalaureateIBCollegeCourseOfferings" = "pct_ap_ib_college_course_offerings",
  "PercentofGraduatesPostSecondaryTransitiontoSchoolMilitaryorWork" = "pct_grads_postsecondary_transition",
  "Percentof12thGradersEarningScoringCompetentorAdvancedonNOCTINIMS" = "pct_12th_competent_nocti_nims",
  "Percentof12thGradersEarningIndustryRecognizedCredentials" = "pct_12th_earned_industry_credential",
  "Percentof12thGradersWhoCompletedWorkBasedLearningExperience" = "pct_12th_completed_work_based_learning",
  "Percentof12thGradersWhoTookAdvancedPlacementAPInternationalBaccalaureateIB" = "pct_12th_took_ap_ib",
  "Percentof12thGradersWhoTookinCollegeCourseOfferingsDualCreditEnrollment" = "pct_12th_took_dual_credit",
  "PercentofGraduateConcentratorsCTEProgramofStudyEligibleforStatewideArticulatedPostsecondaryCredits" = "pct_cte_concentrators_eligible_postsecondary_credit",
  "PercentofGraduatestwoyearspriortoreportedyearEnlistedintheMilitary" = "pct_grads_enlisted_military",
  "PercentofGraduatestwoyearspriortoreportedyearEnrolledinaninstitutionofHigherEducation" = "pct_grads_enrolled_higher_ed",
  "PercentofGraduatestwoyearspriortoreportedyearEnteredinthePennsylvaniaWorkforce" = "pct_grads_entered_pa_workforce",
  "Numberof12thGradersWhoParticipatedAdvancedPlacementAPandorInternationalBaccalaureateIB" = "num_12th_participated_ap_ib",
  "Numberof12thGradersWhoParticipatedCollegeCourseOfferingsDualCreditEnrollment" = "num_12th_participated_dual_credit",
  "Numberof12thGradersthatCompletedCTEProgramofStudyandEligibleforStatewideArticulatedPostsecondaryCredits" = "num_12th_completed_cte_eligible_postsecondary_credit",
  "Numberof12thGradersStudentsEnrolledinCTEProgram" = "num_12th_enrolled_cte_program",
  "NumberofAdvancedPlacementAPCourses" = "num_ap_courses",
  "NumberofInternationalBaccalaureateIBCourses" = "num_ib_courses",
  "NumberofCollegeCourseOfferings" = "num_college_course_offerings",
  "NumberofAdvancedPlacementAPCoursesInternationalBaccalaureateIBandDualEnrollmentUniqueCourses" = "num_ap_ib_dual_enrollment_unique_courses"
)

read_wide_sheet <- function(path, sheet, school_year) {
  df <- suppressWarnings(read_excel(path, sheet = sheet, col_types = "text"))
  names(df) <- str_replace_all(names(df), wide_rename_re)

  value_cols <- setdiff(names(df), c("AUN", "Schl", "Name"))
  value_cols <- value_cols[!str_detect(value_cols, exclude_prefix_re)]

  long <- df %>%
    select(au_number = AUN, school_number = Schl, all_of(value_cols)) %>%
    pivot_longer(all_of(value_cols), names_to = "column", values_to = "raw_value") %>%
    filter(!is.na(raw_value)) %>%
    mutate(
      subgroup_token = str_extract(column, "(?<=_)[^_]+$"),
      metric_raw = if_else(is.na(subgroup_token), column, str_remove(column, "_[^_]+$"))
    )

  unmapped_metrics <- unique(long$metric_raw[!long$metric_raw %in% names(wide_metric_map)])
  if (length(unmapped_metrics) > 0) {
    stop("Unmapped wide metric(s) in ", sheet, ": ", paste(unmapped_metrics, collapse = ", "))
  }

  long %>%
    mutate(
      subgroup = map_subgroup(subgroup_token),
      metric = unname(wide_metric_map[metric_raw]),
      school_year = school_year,
      category = unname(category_from_sheet[sheet]),
      value = parse_value(raw_value)
    ) %>%
    select(school_year, au_number, school_number, category, metric, subgroup, value)
}

read_wide_file <- function(path) {
  school_year <- school_year_from_filename(path)
  map_dfr(names(category_from_sheet), \(sheet) read_wide_sheet(path, sheet, school_year))
}

# ---- long format (SY 2017-2018 through 2020-2021) ----

# label (as published) -> c(slug, category). Reuses a wide-format slug where
# the two eras' wording is clearly the same measure (see header comment);
# otherwise uses a distinct, "_legacy"-suffixed slug.
long_metric_map <- list(
  # State Assessment Measures -- same measures as the wide era, just worded
  # as plain English instead of camelCase column names
  "Percent Proficient or Advanced ELA/Literature" = c("pct_proficient_or_advanced_ela", "state_assessment"),
  "Percent Proficient or Advanced Mathematics/Algebra 1" = c("pct_proficient_or_advanced_math_algebra1", "state_assessment"),
  "Percent Proficient or Advanced Science/Biology" = c("pct_proficient_or_advanced_science_biology", "state_assessment"),
  "Percent Advanced ELA/Literature" = c("pct_advanced_ela", "state_assessment"),
  "Percent Advanced Mathematics/Algebra 1" = c("pct_advanced_math_algebra1", "state_assessment"),
  "Percent Advanced Science/Biology" = c("pct_advanced_science_biology", "state_assessment"),
  "Percent ELA/Literature Test Participation" = c("pct_ela_test_participation", "state_assessment"),
  "Percent Mathematics/Algebra I Test Participation" = c("pct_math_algebra1_test_participation", "state_assessment"),
  "Percent Science/Biology Test Participation" = c("pct_science_biology_test_participation", "state_assessment"),
  "Meeting Annual Academic Growth Expectations ELA/Literature" = c("pct_meeting_growth_expectations_ela", "state_assessment"),
  "Meeting Annual Academic Growth Expectations Mathematics/Algebra 1" = c("pct_meeting_growth_expectations_math_algebra1", "state_assessment"),
  "Meeting Annual Academic Growth Expectations Science/Biology" = c("pct_meeting_growth_expectations_science_biology", "state_assessment"),
  # School On Track Measures -- Grade 3/7 checkpoints are unchanged; regular
  # attendance and English language growth were redefined in the wide era
  # (persistent attendance, English language proficiency), so those keep
  # their own legacy slugs rather than being merged
  "Percent Grade 3 Reading" = c("pct_grade3_reading", "school_on_track"),
  "Percent Grade 7 Mathematics" = c("pct_grade7_mathematics", "school_on_track"),
  "Percent English Language Growth and Attainment" = c("pct_english_language_growth_attainment_legacy", "school_on_track"),
  "Percent Regular Attendance" = c("pct_regular_attendance_legacy", "school_on_track"),
  # College Career Measures
  "Percent Career Standards Benchmark" = c("pct_career_standards_benchmark", "college_career"),
  "Percent Graduation 4-Year Cohort" = c("pct_graduation_4yr_cohort", "college_career"),
  "Percent Graduation 5-Year Cohort" = c("pct_graduation_5yr_cohort", "college_career"),
  "Percent Advanced Industry Standards-Based Competency Assessments" = c("pct_advanced_industry_competency_assessment", "college_career"),
  "Number of Advanced Placement (AP)/ International Baccalaureate (IB) , and Dual Enrollment Unique Courses" = c("num_ap_ib_dual_enrollment_unique_courses", "college_career"),
  "Percent Graduates Enlisted in the Military" = c("pct_grads_enlisted_military", "college_career"),
  "Percent Graduates Entered Pennsylvania Workforce" = c("pct_grads_entered_pa_workforce", "college_career"),
  "Percent Graduates: Post Secondary Transition to School, Military, or Work" = c("pct_grads_postsecondary_transition", "college_career"),
  "Percent of Completed Work-based Learning Experience" = c("pct_12th_completed_work_based_learning", "college_career"),
  "Percent of Earned Industry-Recognized Credential" = c("pct_12th_earned_industry_credential", "college_career"),
  "Percent of Scoring Competent or Advanced on NOCTI/NIMS" = c("pct_12th_competent_nocti_nims", "college_career"),
  "Percent Rigorous Courses of Study" = c("pct_12th_rigorous_courses_of_study", "college_career"),
  # College Career Measures -- no clear wide-era equivalent, kept as their
  # own legacy measures
  "Number of Students Enrolled in a Concentrated POS Provided by CTC" = c("num_enrolled_cte_pos_ctc_legacy", "college_career"),
  "Number of Students Enrolled in a Concentrated POS provided in LEA" = c("num_enrolled_cte_pos_lea_legacy", "college_career"),
  "Percent AP/IB Participation" = c("pct_ap_ib_participation_legacy", "college_career"),
  "Percent College Course Enrollment" = c("pct_college_course_enrollment_legacy", "college_career"),
  "Percent CTE Program of Study Concentration" = c("pct_cte_program_concentration_legacy", "college_career"),
  "Percent Graduates Post Secondary Education" = c("pct_grads_post_secondary_education_legacy", "college_career"),
  "Percent Industry-Based Learning" = c("pct_industry_based_learning_legacy", "college_career"),
  # additional wording variants seen in some long-format years
  "Percent Advanced Industry-Based Competency Assessments" = c("pct_advanced_industry_competency_assessment", "college_career"),
  "Percent English Language Proficiency" = c("pct_english_language_proficiency", "school_on_track"),
  "Percent of Graduates: Post Secondary Transition to School, Military, or Work" = c("pct_grads_postsecondary_transition", "college_career"),
  "English Language Growth and Attainment" = c("pct_english_language_growth_attainment_legacy", "school_on_track")
)

# Fixes applied to DataElement labels before lookup: two are typos within a
# single file (a stray trailing "1", "Enlisted Military" missing "in the").
long_label_fixes <- c(
  "Meeting Annual Academic Growth Expectations Science/Biology1" = "Meeting Annual Academic Growth Expectations Science/Biology",
  "Percent Graduates Enlisted Military" = "Percent Graduates Enlisted in the Military"
)

read_long_file <- function(path) {
  school_year <- school_year_from_filename(path)

  read_one_sheet <- function(sheet) {
    df <- suppressWarnings(read_excel(path, sheet = sheet, col_types = "text"))
    names(df) <- tolower(names(df))
    df %>%
      select(au_number = aun, school_number = schl, dataelement, displayvalue) %>%
      mutate(dataelement = str_squish(dataelement)) %>%
      filter(
        !is.na(dataelement),
        !str_detect(dataelement, exclude_label_re),
        !str_remove(dataelement, "\\s*\\([^)]*\\)\\s*$") %in% long_non_performance_labels
      )
  }

  sheets <- excel_sheets(path)
  df <- map_dfr(sheets, read_one_sheet)

  df <- df %>%
    mutate(
      dataelement = str_squish(dataelement),
      subgroup_label = str_match(dataelement, "\\(([^)]*)\\)\\s*$")[, 2],
      metric_label = str_squish(str_remove(dataelement, "\\s*\\([^)]*\\)\\s*$")),
      metric_label = recode(metric_label, !!!long_label_fixes)
    )

  unmapped_metrics <- unique(df$metric_label[!df$metric_label %in% names(long_metric_map)])
  if (length(unmapped_metrics) > 0) {
    stop("Unmapped long-format metric(s) in ", basename(path), ": ", paste(unmapped_metrics, collapse = " | "))
  }

  metric_info <- do.call(rbind, long_metric_map[df$metric_label])

  df %>%
    mutate(
      subgroup = map_subgroup(subgroup_label),
      metric = metric_info[, 1],
      category = metric_info[, 2],
      school_year = school_year,
      value = parse_value(displayvalue)
    ) %>%
    select(school_year, au_number, school_number, category, metric, subgroup, value)
}

# ---- combine ----

files <- list.files(source_dir, pattern = "^FutureReadyPerformance_\\d{8}\\.xlsx$", full.names = TRUE)

read_performance_file <- function(path) {
  df <- suppressWarnings(read_excel(path, sheet = 1, n_max = 1))
  is_long <- "dataelement" %in% tolower(names(df))
  if (is_long) read_long_file(path) else read_wide_file(path)
}

school_performance <- map_dfr(files, read_performance_file) %>%
  mutate(
    school_year = as.integer(school_year),
    au_number = as.character(as.integer(au_number)),
    school_number = str_pad(as.character(as.integer(school_number)), width = 4, side = "left", pad = "0")
  ) %>%
  arrange(au_number, school_number, school_year, category, metric, subgroup)

# One parquet per measure category rather than a single combined table --
# `category` is dropped from each since it's constant within its own file.
dest_paths <- c(
  state_assessment = "public/performance_state_assessment.parquet",
  school_on_track = "public/performance_on_track.parquet",
  college_career = "public/performance_college_career.parquet"
)

for (cat in names(dest_paths)) {
  out <- school_performance %>% filter(category == cat) %>% select(-category)
  write_parquet(out, dest_paths[[cat]])
  message("Wrote ", nrow(out), " rows to ", dest_paths[[cat]])
}
