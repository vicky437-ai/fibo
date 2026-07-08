/* ============================================================================
   04_05_validation.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
   Phase        : 4 validation — Ground-truth checks
   Purpose      : Verify that the closure table and UBO inference reproduce
                  the HAND-VERIFIED numbers from 03_data_manifest.md exactly.
   Execution    : Run AFTER 04_generated_views.sql, 05_effective_ownership.sql,
                  SP_RUN_UBO_INFERENCE(), and SP_DETECT_OWNERSHIP_CYCLES().

   IF THE DIAMONDS RETURN 20.0/14.0 INSTEAD OF 40.0/29.0:
     The sum-over-paths aggregation is broken (only keeping one path).
   IF THE QUERY ERRORS OR HANGS:
     The cycle guard is broken (infinite recursion into CORP_0030-0032 ring).
   ============================================================================ */

-- (1) Chain #1: PERSON_0001 → CORP_0003 = 32.4% (60% × 60% × 90%)
SELECT OWNER_ID, TARGET_ID, EFFECTIVE_PCT, PATH_COUNT, MAX_DEPTH_REACHED
FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
WHERE OWNER_ID = 'PERSON_0001' AND TARGET_ID = 'CORP_0003';
-- EXPECT: EFFECTIVE_PCT = 32.4, PATH_COUNT = 1, MAX_DEPTH_REACHED = 3

-- (2) Chain #3: PERSON_0003 → CORP_0010 = 30.0% (100% × 50% × 60%)
SELECT OWNER_ID, TARGET_ID, EFFECTIVE_PCT, PATH_COUNT, MAX_DEPTH_REACHED
FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
WHERE OWNER_ID = 'PERSON_0003' AND TARGET_ID = 'CORP_0010';
-- EXPECT: EFFECTIVE_PCT = 30.0, PATH_COUNT = 1, MAX_DEPTH_REACHED = 3

-- (3) Diamond #1: PERSON_0010 → CORP_0023 = 40.0% (two 20% paths SUMMED)
SELECT OWNER_ID, TARGET_ID, EFFECTIVE_PCT, PATH_COUNT, MAX_DEPTH_REACHED
FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
WHERE OWNER_ID = 'PERSON_0010' AND TARGET_ID = 'CORP_0023';
-- EXPECT: EFFECTIVE_PCT = 40.0, PATH_COUNT >= 2
-- FAILURE MODE: if returns 20.0, sum-over-paths is broken.

-- (4) Diamond #3: PERSON_0012 → CORP_0029 = 29.0% (14% + 15% SUMMED)
--     THE CORRECTNESS DISCRIMINATOR: each single path is < 25%, but the
--     SUM crosses the threshold. A naive single-path engine would exclude this.
SELECT OWNER_ID, TARGET_ID, EFFECTIVE_PCT, PATH_COUNT, MAX_DEPTH_REACHED
FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
WHERE OWNER_ID = 'PERSON_0012' AND TARGET_ID = 'CORP_0029';
-- EXPECT: EFFECTIVE_PCT = 29.0, PATH_COUNT >= 2
-- FAILURE MODE: if returns 14.0 or 15.0, only one path was kept.

-- (5) Chain #4: expect 18.0% and assert NOT in HAS_UBO output
SELECT OWNER_ID, TARGET_ID, EFFECTIVE_PCT
FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
WHERE OWNER_ID = 'PERSON_0004' AND TARGET_ID = 'CORP_0013';
-- EXPECT: EFFECTIVE_PCT = 18.0 (below 25% threshold)

SELECT COUNT(*) AS should_be_zero
FROM ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE
WHERE DST_ID = 'PERSON_0004' AND SRC_ID = 'CORP_0013';
-- EXPECT: 0 (correctly excluded from HAS_UBO)

-- (6) Cycle detection: the three known rings must be detected
CALL ONTOLOGY_POC.L3_VIEWS.SP_DETECT_OWNERSHIP_CYCLES();
-- EXPECT: rows containing:
--   CORP_0030 -> CORP_0031 -> CORP_0032 -> CORP_0030 (len 3)
--   CORP_0033 -> CORP_0034 -> CORP_0033             (len 2)
--   CORP_0035 -> CORP_0036 -> CORP_0037 -> CORP_0035 (len 3)
-- AND the query terminates (no hang/infinite loop).

-- (7) HAS_UBO sanity: count > 0 and every inferred row >= 25%
SELECT COUNT(*) AS total_ubo_edges,
       MIN(EFFECTIVE_PCT) AS min_pct,
       MAX(EFFECTIVE_PCT) AS max_pct
FROM ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE
WHERE EDGE_TYPE = 'HAS_UBO';
-- EXPECT: total_ubo_edges > 0, min_pct >= 25.0

-- (8) Polymorphic view spot-check: VW_ONT_PARTY has all 5 subtypes
SELECT NODE_TYPE, COUNT(*) AS n
FROM ONTOLOGY_POC.L3_VIEWS.VW_ONT_PARTY
GROUP BY NODE_TYPE
ORDER BY NODE_TYPE;
-- EXPECT: BANK=20, CORPORATION=250, FUND=60, NATURAL_PERSON=200, TRUST=40

-- (9) VW_ONT_RELATIONSHIP covers all edge types
SELECT EDGE_TYPE, COUNT(*) AS n
FROM ONTOLOGY_POC.L3_VIEWS.VW_ONT_RELATIONSHIP
GROUP BY EDGE_TYPE
ORDER BY EDGE_TYPE;
-- EXPECT: 6 edge types (CONTROLS, COUNTERPARTY_TO, GUARANTOR_OF, ISSUED_BY, OWNS, PARENT_OF)
-- NOTE: HAS_UBO is in INFERRED_EDGE, not KG_EDGE, so not in this view.
