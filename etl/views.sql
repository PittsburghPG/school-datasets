-- Saved views for the pa_schools database.
--
-- etl/build_db.R runs this file after loading the tables, so the views are
-- rebuilt along with the database. Views created by hand in DBeaver or
-- Positron are lost on the next rebuild; add them here instead.
--
-- Rules:
--   * One statement per view, each ending with a semicolon at the end of a line.
--   * Use CREATE OR REPLACE VIEW.
--   * A PIVOT inside a view must list its values (ON col IN (...)); DuckDB
--     won't save a pivot that works out its columns from the data.
--   * If a view has an error (a renamed column, a missing table), the build
--     stops before anything is published.


-- Enrollment by grade, one row per school per year, with school names.
CREATE OR REPLACE VIEW enrollment_by_grade AS
SELECT s.school_name, s.district, s.county, s.school_type, e.*
FROM (
    PIVOT enrollment
    ON grade IN (
        'pk' AS pk, 'k4' AS k4, 'k5' AS k5,
        '1' AS grade_1, '2' AS grade_2, '3' AS grade_3, '4' AS grade_4,
        '5' AS grade_5, '6' AS grade_6, '7' AS grade_7, '8' AS grade_8,
        '9' AS grade_9, '10' AS grade_10, '11' AS grade_11, '12' AS grade_12,
        'ungraded' AS ungraded
    )
    USING sum(enrollment)
    GROUP BY school_year, au_number, school_number
) e
LEFT JOIN schools s USING (au_number, school_number);

COMMENT ON VIEW enrollment_by_grade IS 'Enrollment pivoted wide by grade, one row per school per year, with school name, district, county and type.';


-- State assessment proficiency for all students, one column per subject.
CREATE OR REPLACE VIEW proficiency_all_students AS
SELECT s.school_name, s.district, s.county, p.*
FROM (
    PIVOT (FROM performance_state_assessment WHERE subgroup = 'all')
    ON metric IN (
        'pct_proficient_or_advanced_ela'             AS pct_proficient_ela,
        'pct_proficient_or_advanced_math_algebra1'   AS pct_proficient_math,
        'pct_proficient_or_advanced_science_biology' AS pct_proficient_science
    )
    USING first(value)
    GROUP BY school_year, au_number, school_number
) p
LEFT JOIN schools s USING (au_number, school_number);

COMMENT ON VIEW proficiency_all_students IS 'Percent proficient or advanced in ELA, math/Algebra 1 and science/biology, all students, one row per school per year.';


-- Open Pittsburgh Public Schools buildings.
CREATE OR REPLACE VIEW pittsburgh_sd_schools AS
SELECT *
FROM schools
WHERE au_number = '102027451'  -- Pittsburgh SD
  AND status = 'Open';

COMMENT ON VIEW pittsburgh_sd_schools IS 'Open schools in the Pittsburgh School District (AUN 102027451).';
