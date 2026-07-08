/* ============================================================================
   05_effective_ownership.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
   Phase        : 4b — Effective-ownership closure + UBO inference (Layer 3)
   Purpose      : Compute the multiplicative effective-ownership closure over
                  OWNS edges (sum over all simple paths), infer HAS_UBO edges
                  where effective ownership >= 25%, and detect ownership cycles.
   Dependencies : Phases 0-3 complete; 04_generated_views.sql executed.
   Execution    : Run via CoCo against `ssis_poc`.
   Guardrails   : GA only (WITH RECURSIVE). Idempotent (CREATE OR REPLACE +
                  TRUNCATE). Fully-qualified. No preview graph features.

   CRITICAL SEMANTIC DISTINCTIONS:
   - OWNS edges carry PROPS:pct and compose MULTIPLICATIVELY along a path.
   - PARENT_OF is structural (corporate group hierarchy) with NO pct — it is
     NOT blended into effective-ownership math. Separate concern entirely.
   - Effective ownership = SUM over all simple paths (Π of pct/100 per path).
     Diamonds produce multiple paths that ADD together (20%+20% = 40%).
   - Cycles are guarded via path-array membership check (simple-path semantics)
     and a max_depth cap. Cycles are detected and reported, never inflated.
   ============================================================================ */

USE ROLE      ONTOLOGY_POC_ROLE;
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.L3_VIEWS;


/* ============================================================================
   5.1  OWNERSHIP_CLOSURE — the load-bearing effective-ownership table
   ----------------------------------------------------------------------------
   Built via recursive CTE over currently-valid OWNS edges.
   - Anchor: each direct OWNS edge (depth 1, fraction = pct/100).
   - Recurse: extend by one OWNS hop, MULTIPLY fraction, track visited path.
   - Aggregate: SUM fractions grouped by (OWNER_ID, TARGET_ID) = effective %.
   - EFFECTIVE_PCT = Σ(per-path fractions) × 100.

   This correctly handles:
   - Multi-tier chains: 60% × 60% × 90% = 32.4%
   - Diamonds (sum-over-paths): two 20% paths → 40%, not 20%
   - Cycles: excluded by ARRAY_CONTAINS path guard → no inflation/looping

   Production caveat: closure can be O(paths) at scale; for large graphs
   restrict to root-set-of-interest or materialize incrementally.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE AS
WITH RECURSIVE ownership_paths AS (
    -- Anchor: direct OWNS edges (currently valid).
    SELECT
        e.SRC_ID                          AS OWNER_ID,
        e.DST_ID                          AS TARGET_ID,
        e.PROPS:pct::NUMBER(10,4) / 100   AS PATH_FRACTION,
        1                                 AS DEPTH,
        ARRAY_CONSTRUCT(e.SRC_ID, e.DST_ID) AS PATH
    FROM ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
    WHERE e.EDGE_TYPE = 'OWNS'
      AND (e.EFFECTIVE_END IS NULL OR e.EFFECTIVE_END > CURRENT_DATE())

    UNION ALL

    -- Recursive: extend by one OWNS hop, multiply fraction, guard cycles.
    SELECT
        op.OWNER_ID,
        e.DST_ID                                        AS TARGET_ID,
        op.PATH_FRACTION * (e.PROPS:pct::NUMBER(10,4) / 100) AS PATH_FRACTION,
        op.DEPTH + 1                                    AS DEPTH,
        ARRAY_APPEND(op.PATH, e.DST_ID)                AS PATH
    FROM ownership_paths op
    JOIN ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
      ON e.SRC_ID = op.TARGET_ID
      AND e.EDGE_TYPE = 'OWNS'
      AND (e.EFFECTIVE_END IS NULL OR e.EFFECTIVE_END > CURRENT_DATE())
    WHERE NOT ARRAY_CONTAINS(e.DST_ID::VARIANT, op.PATH)  -- cycle guard: simple-path only
      AND op.DEPTH < 20                                    -- max_depth from ONT_RULE
)
SELECT
    OWNER_ID,
    TARGET_ID,
    ROUND(SUM(PATH_FRACTION) * 100, 4)  AS EFFECTIVE_PCT,
    COUNT(*)                              AS PATH_COUNT,
    MAX(DEPTH)                            AS MAX_DEPTH_REACHED,
    CURRENT_TIMESTAMP()                   AS COMPUTED_AT
FROM ownership_paths
GROUP BY OWNER_ID, TARGET_ID;


/* ============================================================================
   5.2  INFERRED_EDGE — dedicated table for derived HAS_UBO edges
   ----------------------------------------------------------------------------
   Design decision: inferred edges are stored in L3 (derived layer), NOT in L1
   (raw facts). This keeps L1 = raw loaded data, L3 = computed/derived. Matches
   the "facts stored once, abstraction generated" principle. HAS_UBO direction:
   TARGET (legal entity) HAS_UBO OWNER (natural person) — the entity "has" the
   person as its UBO.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE (
    EDGE_ID          STRING    NOT NULL,
    SRC_ID           STRING    NOT NULL  COMMENT 'The legal entity that HAS the UBO.',
    DST_ID           STRING    NOT NULL  COMMENT 'The natural person who IS the UBO.',
    EDGE_TYPE        STRING    NOT NULL  COMMENT 'Always HAS_UBO for this table.',
    EFFECTIVE_PCT    NUMBER(10,4)        COMMENT 'Computed effective ownership percentage.',
    PATH_COUNT       NUMBER              COMMENT 'Number of ownership paths contributing.',
    PROVENANCE       STRING              COMMENT 'How this edge was derived.',
    COMPUTED_AT      TIMESTAMP_NTZ       COMMENT 'When the inference ran.'
);


/* ============================================================================
   5.3  SP_RUN_UBO_INFERENCE — produce HAS_UBO edges from the closure
   ----------------------------------------------------------------------------
   Reads UBO_THRESHOLD from ONT_RULE.PARAMS (default 25). Selects closure rows
   where OWNER is a NATURAL_PERSON, TARGET is a LEGAL_ENTITY, and
   EFFECTIVE_PCT >= threshold. Writes to INFERRED_EDGE. Idempotent: clears
   prior HAS_UBO before writing.
   ============================================================================ */
CREATE OR REPLACE PROCEDURE ONTOLOGY_POC.L3_VIEWS.SP_RUN_UBO_INFERENCE()
RETURNS STRING
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    v_threshold NUMBER DEFAULT 25;
    v_count NUMBER;
BEGIN
    -- Read threshold from ONT_RULE (the regulatory 25% line).
    SELECT PARAMS:threshold_pct::NUMBER
    INTO :v_threshold
    FROM ONTOLOGY_POC.L2_METADATA.ONT_RULE
    WHERE RULE_ID = 'RULE_UBO_THRESHOLD' AND IS_ACTIVE = TRUE;

    -- Idempotent: clear prior inferred HAS_UBO edges.
    TRUNCATE TABLE ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE;

    -- Insert HAS_UBO where natural person effectively owns >= threshold in a legal entity.
    INSERT INTO ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE
        (EDGE_ID, SRC_ID, DST_ID, EDGE_TYPE, EFFECTIVE_PCT, PATH_COUNT, PROVENANCE, COMPUTED_AT)
    SELECT
        'UBO_' || oc.TARGET_ID || '_' || oc.OWNER_ID   AS EDGE_ID,
        oc.TARGET_ID                                     AS SRC_ID,
        oc.OWNER_ID                                      AS DST_ID,
        'HAS_UBO'                                        AS EDGE_TYPE,
        oc.EFFECTIVE_PCT,
        oc.PATH_COUNT,
        'SP_RUN_UBO_INFERENCE: closure >= ' || :v_threshold || '%' AS PROVENANCE,
        CURRENT_TIMESTAMP()
    FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE oc
    JOIN ONTOLOGY_POC.L1_PHYSICAL.KG_NODE owner_node
      ON owner_node.NODE_ID = oc.OWNER_ID
      AND owner_node.NODE_TYPE = 'NATURAL_PERSON'
    JOIN ONTOLOGY_POC.L1_PHYSICAL.KG_NODE target_node
      ON target_node.NODE_ID = oc.TARGET_ID
      AND target_node.NODE_TYPE IN ('CORPORATION', 'FUND', 'TRUST', 'BANK')
    WHERE oc.EFFECTIVE_PCT >= :v_threshold;

    SELECT COUNT(*) INTO :v_count FROM ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE;
    RETURN 'Inferred ' || v_count::STRING || ' HAS_UBO edges (threshold=' || v_threshold::STRING || '%).';
END;
$$;


/* ============================================================================
   5.4  SP_DETECT_OWNERSHIP_CYCLES — find circular ownership rings
   ----------------------------------------------------------------------------
   Uses recursive traversal that flags when a node is revisited on a path.
   Returns detected cycles as ring membership. These are financial-crime red
   flags. Terminates via max_depth + visited guard.
   ============================================================================ */
CREATE OR REPLACE PROCEDURE ONTOLOGY_POC.L3_VIEWS.SP_DETECT_OWNERSHIP_CYCLES()
RETURNS TABLE (CYCLE_RING ARRAY, CYCLE_LENGTH NUMBER)
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    res RESULTSET;
BEGIN
    res := (
        WITH RECURSIVE cycle_search AS (
            -- Anchor: start from every node that is a source of an OWNS edge.
            SELECT
                e.SRC_ID                             AS START_NODE,
                e.DST_ID                             AS CURRENT_NODE,
                ARRAY_CONSTRUCT(e.SRC_ID, e.DST_ID)  AS PATH,
                FALSE                                AS CYCLE_FOUND
            FROM ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
            WHERE e.EDGE_TYPE = 'OWNS'
              AND (e.EFFECTIVE_END IS NULL OR e.EFFECTIVE_END > CURRENT_DATE())

            UNION ALL

            SELECT
                cs.START_NODE,
                e.DST_ID                             AS CURRENT_NODE,
                ARRAY_APPEND(cs.PATH, e.DST_ID)      AS PATH,
                (e.DST_ID = cs.START_NODE)            AS CYCLE_FOUND
            FROM cycle_search cs
            JOIN ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
              ON e.SRC_ID = cs.CURRENT_NODE
              AND e.EDGE_TYPE = 'OWNS'
              AND (e.EFFECTIVE_END IS NULL OR e.EFFECTIVE_END > CURRENT_DATE())
            WHERE cs.CYCLE_FOUND = FALSE
              AND ARRAY_SIZE(cs.PATH) < 20
              AND (e.DST_ID = cs.START_NODE
                   OR NOT ARRAY_CONTAINS(e.DST_ID::VARIANT, cs.PATH))
        )
        SELECT
            PATH     AS CYCLE_RING,
            ARRAY_SIZE(PATH) - 1 AS CYCLE_LENGTH
        FROM cycle_search
        WHERE CYCLE_FOUND = TRUE
    );
    RETURN TABLE(res);
END;
$$;


/* ============================================================================
   5.5  VW_OWNERSHIP_CLOSURE_AS_OF — parameterized temporal view pattern
   ----------------------------------------------------------------------------
   AS-OF-date support: a table function that recomputes the closure for edges
   valid at a given date. Default (NULL) = current date.
   ============================================================================ */
CREATE OR REPLACE FUNCTION ONTOLOGY_POC.L3_VIEWS.FN_OWNERSHIP_CLOSURE_AS_OF(AS_OF_DATE DATE)
RETURNS TABLE (OWNER_ID STRING, TARGET_ID STRING, EFFECTIVE_PCT NUMBER(10,4), PATH_COUNT NUMBER, MAX_DEPTH_REACHED NUMBER)
LANGUAGE SQL
AS
$$
    WITH RECURSIVE ownership_paths AS (
        SELECT
            e.SRC_ID                          AS OWNER_ID,
            e.DST_ID                          AS TARGET_ID,
            e.PROPS:pct::NUMBER(10,4) / 100   AS PATH_FRACTION,
            1                                 AS DEPTH,
            ARRAY_CONSTRUCT(e.SRC_ID, e.DST_ID) AS PATH
        FROM ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
        WHERE e.EDGE_TYPE = 'OWNS'
          AND (e.EFFECTIVE_START IS NULL OR e.EFFECTIVE_START <= AS_OF_DATE)
          AND (e.EFFECTIVE_END IS NULL OR e.EFFECTIVE_END > AS_OF_DATE)

        UNION ALL

        SELECT
            op.OWNER_ID,
            e.DST_ID,
            op.PATH_FRACTION * (e.PROPS:pct::NUMBER(10,4) / 100),
            op.DEPTH + 1,
            ARRAY_APPEND(op.PATH, e.DST_ID)
        FROM ownership_paths op
        JOIN ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
          ON e.SRC_ID = op.TARGET_ID
          AND e.EDGE_TYPE = 'OWNS'
          AND (e.EFFECTIVE_START IS NULL OR e.EFFECTIVE_START <= AS_OF_DATE)
          AND (e.EFFECTIVE_END IS NULL OR e.EFFECTIVE_END > AS_OF_DATE)
        WHERE NOT ARRAY_CONTAINS(e.DST_ID::VARIANT, op.PATH)
          AND op.DEPTH < 20
    )
    SELECT
        OWNER_ID,
        TARGET_ID,
        ROUND(SUM(PATH_FRACTION) * 100, 4)  AS EFFECTIVE_PCT,
        COUNT(*)                              AS PATH_COUNT,
        MAX(DEPTH)                            AS MAX_DEPTH_REACHED
    FROM ownership_paths
    GROUP BY OWNER_ID, TARGET_ID
$$;


/* ============================================================================
   WHAT RAN (summary)
   - Table: OWNERSHIP_CLOSURE (effective ownership: Σ-over-paths of Π-pct)
   - Table: INFERRED_EDGE (dedicated L3 store for HAS_UBO derived edges)
   - Procedure: SP_RUN_UBO_INFERENCE (closure → HAS_UBO where >= threshold)
   - Procedure: SP_DETECT_OWNERSHIP_CYCLES (ring detection via recursive CTE)
   - Function: FN_OWNERSHIP_CLOSURE_AS_OF (temporal AS-OF parameterization)
   ============================================================================ */
