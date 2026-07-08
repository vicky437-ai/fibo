/* ============================================================================
   01_physical_model.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
                  (beneficial ownership + counterparty risk)
   Phase        : 1 — Physical model (Layer 1)
   Purpose      : Create the two universal INSTANCE tables that store the actual
                  financial graph: real entities (KG_NODE) and real relationship
                  instances between them (KG_EDGE).
   Dependencies : 00_setup.sql (database, schema ONTOLOGY_POC.L1_PHYSICAL,
                  warehouse, role) — already executed successfully.
   Execution    : Run SECOND, after 00_setup.sql. This is a re-run: both tables
                  are CREATE OR REPLACE, so re-running is safe.
   Run via      : CoCo (Snowflake Cortex Code) against trial `ss_poc`.
   Guardrails   : Snowflake GA features only. Idempotent. Fully-qualified names.
                  No data (INSERTs are Phase 3).

   WHAT THIS LAYER IS (and is NOT):
   Layer 1 is the INSTANCE layer (the "A-Box"): rows are specific things in the
   world — "Acme Holdings Ltd" (a CORPORATION), "Jane Doe" (a NATURAL_PERSON),
   and specific relationships like "Acme OWNS 60% of Beta, effective 2021-03-01".

   Layer 1 is NOT an RDF/OWL triple store. There are NO IRIs, NO owl:Class rows,
   NO rdfs:subClassOf predicates, NO ontology axioms. The FIBO class hierarchy
   (Thing -> Party -> LegalEntity -> Corporation ...) is METADATA and lives in the
   Layer 2 ONT_CLASS table (Phase 2), NOT here. "FIBO-aligned" means our concrete
   NODE_TYPE / EDGE_TYPE names borrow FIBO vocabulary — it does NOT mean we store
   the FIBO OWL document as triples.

   LITMUS TEST: `SELECT NODE_TYPE, COUNT(*) FROM KG_NODE GROUP BY NODE_TYPE` must
   return concrete FS entity types with counts (CORPORATION, FUND, BANK, ...),
   never owl:Class / owl:ObjectProperty. If it can't, this table is wrong.
   ============================================================================ */

USE ROLE      ONTOLOGY_POC_ROLE;   -- EDIT: use ACCOUNTADMIN if grants from 00_setup are not yet active in your session.
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.L1_PHYSICAL;


/* ----------------------------------------------------------------------------
   1.1  KG_NODE — financial ENTITY INSTANCES
   ----------------------------------------------------------------------------
   One row per real-world entity: a specific corporation, fund, trust, bank,
   person, instrument, or event — NOT a class definition. NODE_TYPE is the
   concrete instance type as a plain string. Attributes are schema-on-read in
   PROPS (VARIANT); no per-type columns are kept in L1.
   CLUSTER BY (NODE_TYPE) because downstream queries filter/project by type.
   CREATE OR REPLACE: structure is the source of truth here; Phase 3 loads data.
   ---------------------------------------------------------------------------- */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L1_PHYSICAL.KG_NODE (
    NODE_ID       STRING          NOT NULL
                  COMMENT 'Stable global id for THIS SPECIFIC entity instance (e.g. an id for "Acme Holdings Ltd"). Primary key. Referenced by KG_EDGE.SRC_ID / DST_ID.',
    NODE_TYPE     STRING          NOT NULL
                  COMMENT 'Concrete type of this INSTANCE (not an owl:Class). One of: CORPORATION | FUND | TRUST | BANK | NATURAL_PERSON | EQUITY | BOND | DERIVATIVE | LOAN | TRANSACTION | OWNERSHIP_CHANGE | DEFAULT_EVENT. The FIBO class hierarchy/abstraction lives in L2_METADATA (ONT_CLASS, Phase 2), never here.',
    NAME          STRING
                  COMMENT 'Human-readable name of the entity, e.g. "Acme Holdings Ltd" or "Jane Doe" (nullable; some event instances may have none).',
    PROPS         VARIANT
                  COMMENT 'Per-type entity attributes as a JSON object, e.g. {"jurisdiction":"GB","lei":"...","incorporation_date":"2011-06-02","notional":1000000}. Schema-on-read; varies by NODE_TYPE.',
    TS_INGESTED   TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
                  COMMENT 'Ingestion timestamp (load lineage). Defaulted at insert time.',

    CONSTRAINT PK_KG_NODE PRIMARY KEY (NODE_ID)
    -- NOTE: Snowflake does NOT enforce PRIMARY KEY (informational/RELY only).
    --       NODE_ID uniqueness must be guaranteed by the Phase-3 load logic.
)
CLUSTER BY (NODE_TYPE)
COMMENT = 'L1 physical layer: financial ENTITY INSTANCES (the A-Box). Rows are specific real-world entities, NOT class/ontology definitions. No IRIs, no OWL. Concrete type in NODE_TYPE; attributes in PROPS VARIANT. Column comments feed Phase-5 semantic-model generation.';


/* ----------------------------------------------------------------------------
   1.2  KG_EDGE — RELATIONSHIP INSTANCES between entities
   ----------------------------------------------------------------------------
   One row per directed relationship between two entity instances, e.g.
   "<Acme> OWNS 60% of <Beta>, effective 2021-03-01". SRC_ID/DST_ID point at
   real KG_NODE rows — these are NOT subject/predicate/object IRI triples.
   Temporal validity is carried inline so ownership/control as-of a date can be
   reconstructed (essential for beneficial-ownership history).
   ---------------------------------------------------------------------------- */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE (
    EDGE_ID          STRING          NOT NULL
                     COMMENT 'Stable global id for THIS SPECIFIC relationship instance. Primary key.',
    SRC_ID           STRING          NOT NULL
                     COMMENT 'The "from" entity of the directed relationship.',
                     -- NOTE: FK-style reference to KG_NODE.NODE_ID. Snowflake does not
                     --       enforce FOREIGN KEY constraints, so this is documented, not
                     --       enforced. Orphan detection is in the SMOKE TEST below.
    DST_ID           STRING          NOT NULL
                     COMMENT 'The "to" entity of the directed relationship.',
                     -- NOTE: FK-style reference to KG_NODE.NODE_ID (not enforced by Snowflake).
    EDGE_TYPE        STRING          NOT NULL
                     COMMENT 'Relationship type between two entity instances. One of: OWNS | CONTROLS | GUARANTOR_OF | COUNTERPARTY_TO | ISSUED_BY | PARENT_OF | HAS_UBO. These are FS relationships, NOT rdfs:subClassOf-style ontology predicates. HAS_UBO is INFERRED (derived in a later phase) — never seeded as raw data.',
    PROPS            VARIANT
                     COMMENT 'Per-type edge attributes as a JSON object. IMPORTANT: for EDGE_TYPE = OWNS, PROPS MUST carry a numeric "pct" (ownership percentage), i.e. PROPS:pct. This pct is the input to multiplicative effective-ownership math and the Phase-4 closure table (product of pct along each ownership path) — it is load-bearing, not optional.',
    EFFECTIVE_START  DATE
                     COMMENT 'Date the relationship became valid (temporal validity, inclusive).',
    EFFECTIVE_END    DATE
                     COMMENT 'Date the relationship ceased to be valid (exclusive). NULL = still valid / open-ended.',
    TS_INGESTED      TIMESTAMP_NTZ   DEFAULT CURRENT_TIMESTAMP()
                     COMMENT 'Ingestion timestamp (load lineage). Defaulted at insert time.',

    CONSTRAINT PK_KG_EDGE PRIMARY KEY (EDGE_ID)
    -- NOTE: PRIMARY KEY is informational only in Snowflake (not enforced).
)
CLUSTER BY (EDGE_TYPE)
COMMENT = 'L1 physical layer: RELATIONSHIP INSTANCES (the A-Box) between entity instances. Directed edges with temporal validity. SRC_ID/DST_ID reference KG_NODE.NODE_ID (FKs not enforced). Not RDF triples. OWNS edges carry PROPS:pct for effective-ownership math.';


/* ============================================================================
   1.3  SMOKE TEST  (run AFTER Phase-3 load — NOT part of Phase 1 execution)
   ----------------------------------------------------------------------------
   Intentionally COMMENTED so this Phase-1 script inserts and returns nothing.
   No data is created here — data generation is owned by Phase 3.
   ---------------------------------------------------------------------------- */

-- (1) Instances by concrete type. EXPECTED SHAPE = concrete FS entity types with
--     counts, e.g.:
--         CORPORATION     | 120
--         FUND            |  40
--         TRUST           |  15
--         BANK            |  12
--         NATURAL_PERSON  |  85
--         DERIVATIVE      |  30
--         BOND            |  25
--         ...
--     It must NEVER return owl:Class / owl:ObjectProperty rows. If it does, this
--     table has regressed into a triple store and must be rebuilt.
-- SELECT NODE_TYPE, COUNT(*) AS n
-- FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE
-- GROUP BY NODE_TYPE
-- ORDER BY n DESC;

-- (2) Relationship instances by type (OWNS, CONTROLS, GUARANTOR_OF, ...).
-- SELECT EDGE_TYPE, COUNT(*) AS n
-- FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE
-- GROUP BY EDGE_TYPE
-- ORDER BY n DESC;

-- (3) Orphan-edge detection — edges whose SRC_ID or DST_ID has no matching node.
--     Expect ZERO rows. Any result indicates a broken reference from the load.
-- SELECT e.EDGE_ID,
--        e.EDGE_TYPE,
--        e.SRC_ID,
--        e.DST_ID,
--        CASE WHEN sn.NODE_ID IS NULL THEN 'MISSING_SRC' END AS src_problem,
--        CASE WHEN dn.NODE_ID IS NULL THEN 'MISSING_DST' END AS dst_problem
-- FROM        ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE  e
-- LEFT JOIN   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE  sn ON sn.NODE_ID = e.SRC_ID
-- LEFT JOIN   ONTOLOGY_POC.L1_PHYSICAL.KG_NODE  dn ON dn.NODE_ID = e.DST_ID
-- WHERE       sn.NODE_ID IS NULL
--    OR       dn.NODE_ID IS NULL;

-- (4) OWNS-percentage data-quality gate (Phase-3 load must satisfy this).
--     Every OWNS edge must carry a NUMERIC PROPS:pct, since effective-ownership
--     math depends on it. Expect ZERO rows (no offenders).
-- SELECT e.EDGE_ID,
--        e.PROPS
-- FROM   ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE e
-- WHERE  e.EDGE_TYPE = 'OWNS'
--   AND (e.PROPS:pct IS NULL
--        OR TRY_TO_DOUBLE(e.PROPS:pct::STRING) IS NULL);


/* ============================================================================
   WHAT RAN (summary)
   ----------------------------------------------------------------------------
   - Table : ONTOLOGY_POC.L1_PHYSICAL.KG_NODE  (entity instances;   PK NODE_ID, CLUSTER BY NODE_TYPE)
   - Table : ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE  (relationship insts; PK EDGE_ID, CLUSTER BY EDGE_TYPE)
   - Data  : none created (INSERTs are Phase 3).
   - Smoke tests (commented) provided for post-load validation, incl. OWNS:pct gate.

   NEXT: Phase 2 — ontology metadata (ONT_* tables in L2_METADATA), where the
         FIBO class hierarchy / T-Box actually lives.
   ============================================================================ */
