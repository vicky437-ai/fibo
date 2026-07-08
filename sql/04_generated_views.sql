/* ============================================================================
   04_generated_views.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
   Phase        : 4a — Polymorphic ontology views (Layer 3)
   Purpose      : Generate views driven by L2 metadata that provide polymorphic
                  access to L1 instances grouped by their abstract superclass.
                  Adding a new concrete subtype requires only an ONT_CLASS row +
                  a regen — no hand-written SQL.
   Dependencies : 00_setup.sql, 01_physical_model.sql, 02_ontology_metadata.sql,
                  03_generate_data.py (750 nodes / 521 edges loaded).
   Execution    : Run via CoCo against `ssis_poc`.
   Guardrails   : GA only. Idempotent (CREATE OR REPLACE). Fully-qualified.
   ============================================================================ */

USE ROLE      ONTOLOGY_POC_ROLE;
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.L3_VIEWS;


/* ============================================================================
   4.1  SP_GENERATE_ONTOLOGY_VIEWS — metadata-driven polymorphic view generator
   ----------------------------------------------------------------------------
   Reads ONT_CLASS hierarchy to find each ABSTRACT class and its CONCRETE
   descendants, then emits CREATE OR REPLACE VIEW statements that UNION ALL
   the matching KG_NODE rows. This is the metadata-driven abstraction payoff:
   extend the ontology by inserting a row, regen, done.
   ============================================================================ */
CREATE OR REPLACE PROCEDURE ONTOLOGY_POC.L3_VIEWS.SP_GENERATE_ONTOLOGY_VIEWS()
RETURNS STRING
LANGUAGE SQL
EXECUTE AS CALLER
AS
$$
DECLARE
    v_abstract_key STRING;
    v_view_name STRING;
    v_sql STRING;
    v_concrete_list STRING;
    v_count NUMBER DEFAULT 0;
    c_abstract CURSOR FOR
        SELECT CLASS_KEY
        FROM ONTOLOGY_POC.L2_METADATA.ONT_CLASS
        WHERE IS_ABSTRACT = TRUE
        ORDER BY SORT_ORDER;
BEGIN
    OPEN c_abstract;
    FOR rec IN c_abstract DO
        v_abstract_key := rec.CLASS_KEY;
        v_view_name := 'ONTOLOGY_POC.L3_VIEWS.VW_ONT_' || v_abstract_key;

        -- Find all concrete descendants (recursive walk down the hierarchy).
        SELECT LISTAGG('''' || CLASS_KEY || '''', ', ')
        INTO :v_concrete_list
        FROM (
            WITH RECURSIVE descendants AS (
                SELECT CLASS_KEY, IS_ABSTRACT
                FROM ONTOLOGY_POC.L2_METADATA.ONT_CLASS
                WHERE PARENT_KEY = :v_abstract_key
                UNION ALL
                SELECT c.CLASS_KEY, c.IS_ABSTRACT
                FROM ONTOLOGY_POC.L2_METADATA.ONT_CLASS c
                JOIN descendants d ON c.PARENT_KEY = d.CLASS_KEY
            )
            SELECT CLASS_KEY FROM descendants WHERE IS_ABSTRACT = FALSE
        );

        -- Skip if no concrete descendants (shouldn't happen, but safety).
        IF (v_concrete_list IS NULL OR v_concrete_list = '') THEN
            CONTINUE;
        END IF;

        v_sql := 'CREATE OR REPLACE VIEW ' || v_view_name || ' AS ' ||
                 'SELECT NODE_ID, NODE_TYPE, NAME, PROPS, TS_INGESTED, ' ||
                 '''' || v_abstract_key || ''' AS CLASS_KEY ' ||
                 'FROM ONTOLOGY_POC.L1_PHYSICAL.KG_NODE ' ||
                 'WHERE NODE_TYPE IN (' || v_concrete_list || ')';

        EXECUTE IMMEDIATE v_sql;
        v_count := v_count + 1;
    END FOR;
    CLOSE c_abstract;
    RETURN 'Generated ' || v_count::STRING || ' polymorphic views.';
END;
$$;


/* ============================================================================
   4.2  Concrete CREATE VIEW fallback statements
   ----------------------------------------------------------------------------
   Generated equivalent — kept in sync with SP_GENERATE_ONTOLOGY_VIEWS.
   These guarantee a runnable artifact without invoking the generator.
   ============================================================================ */

-- VW_ONT_PARTY: all instances whose NODE_TYPE is a concrete descendant of PARTY
-- (CORPORATION, FUND, TRUST, BANK, NATURAL_PERSON).
CREATE OR REPLACE VIEW ONTOLOGY_POC.L3_VIEWS.VW_ONT_PARTY AS
SELECT NODE_ID, NODE_TYPE, NAME, PROPS, TS_INGESTED,
       'PARTY' AS CLASS_KEY
FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE
WHERE  NODE_TYPE IN ('CORPORATION', 'FUND', 'TRUST', 'BANK', 'NATURAL_PERSON');

-- VW_ONT_LEGAL_ENTITY: concrete descendants of LEGAL_ENTITY
-- (CORPORATION, FUND, TRUST, BANK).
CREATE OR REPLACE VIEW ONTOLOGY_POC.L3_VIEWS.VW_ONT_LEGAL_ENTITY AS
SELECT NODE_ID, NODE_TYPE, NAME, PROPS, TS_INGESTED,
       'LEGAL_ENTITY' AS CLASS_KEY
FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE
WHERE  NODE_TYPE IN ('CORPORATION', 'FUND', 'TRUST', 'BANK');

-- VW_ONT_FINANCIAL_INSTRUMENT: concrete descendants of FINANCIAL_INSTRUMENT
-- (EQUITY, BOND, DERIVATIVE, LOAN).
CREATE OR REPLACE VIEW ONTOLOGY_POC.L3_VIEWS.VW_ONT_FINANCIAL_INSTRUMENT AS
SELECT NODE_ID, NODE_TYPE, NAME, PROPS, TS_INGESTED,
       'FINANCIAL_INSTRUMENT' AS CLASS_KEY
FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE
WHERE  NODE_TYPE IN ('EQUITY', 'BOND', 'DERIVATIVE', 'LOAN');

-- VW_ONT_EVENT: concrete descendants of EVENT
-- (TRANSACTION, OWNERSHIP_CHANGE, DEFAULT_EVENT).
CREATE OR REPLACE VIEW ONTOLOGY_POC.L3_VIEWS.VW_ONT_EVENT AS
SELECT NODE_ID, NODE_TYPE, NAME, PROPS, TS_INGESTED,
       'EVENT' AS CLASS_KEY
FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE
WHERE  NODE_TYPE IN ('TRANSACTION', 'OWNERSHIP_CHANGE', 'DEFAULT_EVENT');

-- VW_ONT_THING: all instances (the root covers everything).
CREATE OR REPLACE VIEW ONTOLOGY_POC.L3_VIEWS.VW_ONT_THING AS
SELECT NODE_ID, NODE_TYPE, NAME, PROPS, TS_INGESTED,
       'THING' AS CLASS_KEY
FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE;


/* ============================================================================
   4.3  VW_ONT_RELATIONSHIP — edge + semantic definition join
   ----------------------------------------------------------------------------
   Exposes KG_EDGE joined to ONT_RELATION_DEF for governance/introspection:
   each edge carries its semantic metadata (label, domain/range, transitivity).
   ============================================================================ */
CREATE OR REPLACE VIEW ONTOLOGY_POC.L3_VIEWS.VW_ONT_RELATIONSHIP AS
SELECT e.EDGE_ID,
       e.SRC_ID,
       e.DST_ID,
       e.EDGE_TYPE,
       e.PROPS,
       e.EFFECTIVE_START,
       e.EFFECTIVE_END,
       e.TS_INGESTED,
       r.LABEL          AS RELATION_LABEL,
       r.SRC_CLASS_KEY,
       r.DST_CLASS_KEY,
       r.IS_TRANSITIVE,
       r.IS_INFERRED,
       r.DEFINITION     AS RELATION_DEFINITION
FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
JOIN   ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF r
  ON   r.RELATION_KEY = e.EDGE_TYPE;


/* ============================================================================
   WHAT RAN (summary)
   - Procedure: SP_GENERATE_ONTOLOGY_VIEWS (metadata-driven view generator)
   - Views: VW_ONT_PARTY, VW_ONT_LEGAL_ENTITY, VW_ONT_FINANCIAL_INSTRUMENT,
            VW_ONT_EVENT, VW_ONT_THING (concrete fallbacks)
   - View: VW_ONT_RELATIONSHIP (edge + semantic definition join)
   ============================================================================ */
