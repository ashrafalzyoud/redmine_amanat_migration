-- EXPLAIN ANALYZE for the queries the financial engine runs on every save.
-- Run on a COPY of the production database (MySQL 8.0.18+ / MariaDB 10.1+ for ANALYZE).
-- Replace the @variables with real ids from your data, then paste the plans
-- (before and after any index change) back for review. Nothing here writes.
--
--   mysql -u USER -p DB < explain_financial_queries.sql > plans.txt
--
-- The ids below are the plugin defaults (config/ids.yml); change them if yours differ.

SET @project_id      = 1;      -- a tenders / advances / direct_purchase project
SET @settlement_trk  = 1;      -- a settlement tracker (tender_settlement_tracker_ids)
SET @position_trk    = 184;    -- financial position
SET @reserve_trk     = 212;    -- annual reserve
SET @company_trk     = 126;    -- tender company
SET @parent_id       = 100;    -- a settlement item that has companies
SET @bucket_field    = 563;    -- 563 items / 564 trust
SET @bucket_value    = '2026';
SET @observed_field  = 68;
SET @referral_field  = 294;
SET @paid_field      = 292;

SELECT '1. sum of the six financial fields of every item of a tracker in a project (position calculation)' AS query_name;
EXPLAIN ANALYZE
SELECT cv.custom_field_id, SUM(CAST(NULLIF(cv.value, '') AS DECIMAL(20,3)))
FROM custom_values cv
WHERE cv.customized_type = 'Issue'
  AND cv.customized_id IN (SELECT i.id FROM issues i WHERE i.project_id = @project_id AND i.tracker_id = @settlement_trk)
  AND cv.custom_field_id IN (@observed_field, @referral_field, @paid_field)
GROUP BY cv.custom_field_id;

SELECT '2. children of one item: referral/paid of its companies (item rebuild)' AS query_name;
EXPLAIN ANALYZE
SELECT cv.custom_field_id, SUM(CAST(NULLIF(cv.value, '') AS DECIMAL(20,3)))
FROM custom_values cv
WHERE cv.customized_type = 'Issue'
  AND cv.customized_id IN (SELECT i.id FROM issues i WHERE i.parent_id = @parent_id AND i.tracker_id = @company_trk)
  AND cv.custom_field_id IN (@referral_field, @paid_field)
GROUP BY cv.custom_field_id;

SELECT '3. positions of one budget bucket (reserve calculation, allocation check)' AS query_name;
EXPLAIN ANALYZE
SELECT i.id
FROM issues i JOIN custom_values cv ON cv.customized_id = i.id AND cv.customized_type = 'Issue'
WHERE i.tracker_id = @position_trk AND cv.custom_field_id = @bucket_field AND cv.value = @bucket_value;

SELECT '4. reserve matching a position (outside the position project)' AS query_name;
EXPLAIN ANALYZE
SELECT i.id
FROM issues i JOIN custom_values cv ON cv.customized_id = i.id AND cv.customized_type = 'Issue'
WHERE i.tracker_id = @reserve_trk AND cv.custom_field_id = @bucket_field AND cv.value = @bucket_value
  AND i.project_id <> @project_id
ORDER BY i.id LIMIT 1;

SELECT '5. position matching a settlement item (by tracker type field)' AS query_name;
EXPLAIN ANALYZE
SELECT i.id
FROM issues i JOIN custom_values cv ON cv.customized_id = i.id AND cv.customized_type = 'Issue'
WHERE i.project_id = @project_id AND i.tracker_id = @position_trk
  AND cv.custom_field_id = 448 AND cv.value = CAST(@settlement_trk AS CHAR)
ORDER BY i.id LIMIT 1;

SELECT '6. existing indexes on the two hot tables' AS query_name;
SHOW INDEX FROM issues;
SHOW INDEX FROM custom_values;

-- Candidate indexes (the plugin's rake task amanat:financial_indexes lists which
-- are missing). Apply ONE at a time on the copy, re-run the plans above, keep
-- only the ones that change the plan (type=ref/range instead of ALL, fewer rows):
--
--   CREATE INDEX idx_amanat_issues_0 ON issues (project_id, tracker_id, status_id);
--   CREATE INDEX idx_amanat_issues_1 ON issues (parent_id, tracker_id, status_id);
--   CREATE INDEX idx_amanat_cv_0 ON custom_values (customized_type, customized_id, custom_field_id);
--   CREATE INDEX idx_amanat_cv_1 ON custom_values (customized_type, custom_field_id, customized_id);
--
-- Large indexes on custom_values.value need a prefix length, e.g. (custom_field_id, value(32)).
