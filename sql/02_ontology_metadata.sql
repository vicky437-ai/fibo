/* ============================================================================
   02_ontology_metadata.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
                  (beneficial ownership + counterparty risk)
   Phase        : 2 — Ontology metadata (Layer 2, the "T-Box")
   Purpose      : Encode the FIBO-aligned class hierarchy and the business
                  meaning of the graph as METADATA ROWS in schema L2_METADATA:
                  ONT_CLASS (class hierarchy), ONT_RELATION_DEF (edge semantics +
                  domain/range), ONT_PROPERTY (declared attributes), ONT_PERMISSION
                  (governance descriptors), ONT_RULE (declarative inference rules).
   Dependencies : 00_setup.sql (database, schema ONTOLOGY_POC.L2_METADATA, wh, role)
                  and 01_physical_model.sql (Layer-1 KG_NODE/KG_EDGE enumerations
                  that the KEYS here must join to). Both already executed.
   Execution    : Run THIRD, after 00_setup.sql and 01_physical_model.sql.
                  Optionally uncomment the "01a comment reconciliation" prepend
                  below to run both in ONE CoCo session (saves a day under the
                  1-CoCo-credit/day allowance).
   Run via      : CoCo (Snowflake Cortex Code) against trial `ss_poc`.
                  Claude Code CLI generates this file only — it does NOT execute.
   Guardrails   : Snowflake GA features only. Idempotent (CREATE OR REPLACE +
                  TRUNCATE-then-INSERT). Fully-qualified names. Comments explain WHY.

   WHAT THIS LAYER IS (and is NOT):
   Layer 2 is the ONTOLOGY-METADATA layer (the "T-Box"): rows describe what the
   TYPES mean, how classes inherit (Thing -> Party -> LegalEntity -> Corporation),
   what each relationship means and constrains, and which business/inference rules
   apply. It is the abstraction that Layer 1 deliberately does NOT hold.

   Layer 2 is NOT an RDF/OWL triple store and does NOT import the FIBO OWL
   document. There are NO IRIs, NO owl:Class rows, NO subclass predicates as data.
   The class hierarchy is CONFIGURATION ROWS in ONT_CLASS: inserting a class row
   is how you extend the ontology — no DDL change. FIBO_REF columns hold plain-text
   informational alignment labels only, never resolvable IRIs.

   THE JOIN CONTRACT (why the KEYS are UPPER_SNAKE):
   Every CONCRETE ONT_CLASS.CLASS_KEY equals a Layer-1 KG_NODE.NODE_TYPE string,
   and every ONT_RELATION_DEF.RELATION_KEY equals a Layer-1 KG_EDGE.EDGE_TYPE
   string, so Phase-4 views (e.g. VW_ONT_PARTY) can join this metadata to those
   instances. Type keys are therefore UPPER_SNAKE, matching Layer 1 exactly.

   NAMING RULE: All TYPE identifiers/enumerated values are UPPER_SNAKE
   (CORPORATION, OWNS, NATURAL_PERSON). No camelCase OWL-property styling
   (isX / hasX / subClassOf) appears in any key, value, or comment. Human-readable
   LABELs may be Title Case prose ("Natural Person"). JSON payload keys inside
   PROPS (e.g. jurisdiction, pct) are lower/snake JSON attribute names — a
   DIFFERENT namespace from type keys — and are labeled as such in ONT_PROPERTY.
   ============================================================================ */


/* ============================================================================
   -- OPTIONAL PREPEND: 01a comment reconciliation
   ----------------------------------------------------------------------------
   COMMENTED OUT BY DEFAULT. The Layer-1 column comments on KG_NODE.NODE_TYPE and
   KG_EDGE.EDGE_TYPE are the canonical statement of the concrete enumerations that
   THIS file's KEYS must match. If the operator wants to (re)assert those comments
   AND seed Layer-2 metadata in a SINGLE CoCo session — worthwhile now that the
   CoCo allowance is 1 credit/day, so batching saves a day — uncomment this block.
   It only runs COMMENT ON statements (metadata-only, no data change) and is safe
   to re-run. Text reconstructed from 01_physical_model.sql (KG_NODE / KG_EDGE).
   ----------------------------------------------------------------------------
-- USE ROLE      ONTOLOGY_POC_ROLE;
-- USE WAREHOUSE ONTOLOGY_POC_WH;
--
-- COMMENT ON COLUMN ONTOLOGY_POC.L1_PHYSICAL.KG_NODE.NODE_TYPE IS
--   'Concrete type of this INSTANCE (not an owl:Class). One of: CORPORATION | FUND | TRUST | BANK | NATURAL_PERSON | EQUITY | BOND | DERIVATIVE | LOAN | TRANSACTION | OWNERSHIP_CHANGE | DEFAULT_EVENT. These are UPPER_SNAKE FS type names, NOT camelCase OWL classes. The FIBO class hierarchy/abstraction lives in L2_METADATA.ONT_CLASS (Phase 2), never here.';
--
-- COMMENT ON COLUMN ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE.EDGE_TYPE IS
--   'Relationship type between two entity instances. One of: OWNS | CONTROLS | GUARANTOR_OF | COUNTERPARTY_TO | ISSUED_BY | PARENT_OF | HAS_UBO. UPPER_SNAKE FS relationships, NOT camelCase OWL object properties (no isX / hasX / subClassOf). HAS_UBO is INFERRED (derived in a later phase) — never seeded as raw data.';
   ============================================================================ */


/* ----------------------------------------------------------------------------
   SESSION CONTEXT
   ---------------------------------------------------------------------------- */
USE ROLE      ONTOLOGY_POC_ROLE;   -- EDIT: use ACCOUNTADMIN if grants from 00_setup are not yet active in your session.
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.L2_METADATA;


/* ============================================================================
   2.1  ONT_CLASS — the FIBO-aligned class hierarchy (T-Box)
   ----------------------------------------------------------------------------
   One row per class. Abstract classes organize/inherit and have NO Layer-1
   instances; concrete classes' CLASS_KEY equals a Layer-1 KG_NODE.NODE_TYPE so
   metadata joins to instances. PARENT_KEY is a LOGICAL self-reference — Snowflake
   does not enforce FOREIGN KEY, so hierarchy integrity is checked in the smoke
   test, not enforced by a constraint.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L2_METADATA.ONT_CLASS (
    CLASS_KEY    STRING   NOT NULL
                 COMMENT 'UPPER_SNAKE class identifier (the T-Box key). For CONCRETE classes this EQUALS a Layer-1 KG_NODE.NODE_TYPE value (the join contract). Not an owl:Class / IRI.',
    LABEL        STRING
                 COMMENT 'Human-readable Title Case prose label, e.g. "Natural Person". Display only; never a join key.',
    PARENT_KEY   STRING
                 COMMENT 'Logical self-reference to ONT_CLASS.CLASS_KEY (the superclass). NULL only for the single root THING.',
    IS_ABSTRACT  BOOLEAN  NOT NULL
                 COMMENT 'TRUE = abstract organizing class with NO direct Layer-1 instances (THING, PARTY, LEGAL_ENTITY, FINANCIAL_INSTRUMENT, EVENT). FALSE = concrete class mapping to a NODE_TYPE.',
    DEFINITION   STRING
                 COMMENT 'Business meaning of the class in FIBO-aligned prose. No OWL/IRI syntax.',
    FIBO_REF     STRING
                 COMMENT 'Informational alignment ONLY: plain-text label of the corresponding FIBO concept (FIBO uses its own CamelCase concept naming, e.g. "LegalEntity"). NOT a resolvable IRI, NOT a stored ontology import, and NOT one of our UPPER_SNAKE type keys.',
    SORT_ORDER   NUMBER
                 COMMENT 'Stable display ordering (depth-first over the hierarchy).',

    CONSTRAINT PK_ONT_CLASS PRIMARY KEY (CLASS_KEY)
    -- NOTE: PRIMARY KEY is informational (RELY) only in Snowflake — not enforced.
    -- NOTE: PARENT_KEY is a LOGICAL self-FK to CLASS_KEY; Snowflake does not
    --       enforce FOREIGN KEY, so "no dangling parent" is a smoke-test check.
)
COMMENT = 'L2 ontology metadata: FIBO-aligned class hierarchy (T-Box). Rows are class DEFINITIONS, not instances. Concrete CLASS_KEY = Layer-1 NODE_TYPE (join contract). Extend the ontology by INSERTing a row — no DDL change.';

TRUNCATE TABLE ONTOLOGY_POC.L2_METADATA.ONT_CLASS;   -- idempotent seed: clear then re-insert (no duplicate-key growth on re-run).
-- VERIFY: FIBO_REF module codes below are best-effort informational alignment
--         labels; confirm exact FIBO module names against the current FIBO spec
--         if precise citation is required. They are non-load-bearing (display only).
INSERT INTO ONTOLOGY_POC.L2_METADATA.ONT_CLASS
    (CLASS_KEY, LABEL, PARENT_KEY, IS_ABSTRACT, DEFINITION, FIBO_REF, SORT_ORDER)
VALUES
    ('THING',                'Thing',                NULL,                   TRUE,  'Abstract root of the ontology; every class descends from it. Organizes the hierarchy only — no direct instances.',                                        'FIBO-FND: Thing (informational alignment)', 10),
    ('PARTY',                'Party',                'THING',                TRUE,  'Abstract superclass for anything that can hold a role in a financial arrangement — an organization or a person.',                                       'FIBO-FND-AAP-PTY: Party',                    20),
    ('LEGAL_ENTITY',         'Legal Entity',         'PARTY',                TRUE,  'Abstract organization recognized in law as a bearer of rights and obligations — can own, be owned, and issue instruments.',                             'FIBO-BE-LE-LEI: LegalEntity',                30),
    ('CORPORATION',          'Corporation',          'LEGAL_ENTITY',         FALSE, 'A for-profit incorporated company. Concrete; maps to Layer-1 NODE_TYPE CORPORATION.',                                                                    'FIBO-BE-Corp: Corporation',                  40),
    ('FUND',                 'Fund',                 'LEGAL_ENTITY',         FALSE, 'A pooled investment vehicle. Concrete; maps to Layer-1 NODE_TYPE FUND.',                                                                                 'FIBO-FBC-FI: Fund',                          50),
    ('TRUST',                'Trust',                'LEGAL_ENTITY',         FALSE, 'A fiduciary arrangement holding assets for beneficiaries. Concrete; maps to Layer-1 NODE_TYPE TRUST.',                                                    'FIBO-BE-Trust: Trust',                       60),
    ('BANK',                 'Bank',                 'LEGAL_ENTITY',         FALSE, 'A deposit-taking / lending institution. Concrete; maps to Layer-1 NODE_TYPE BANK.',                                                                      'FIBO-FBC-FCT: Bank',                         70),
    ('NATURAL_PERSON',       'Natural Person',       'PARTY',                FALSE, 'A human individual. Ultimate beneficial owners resolve to natural persons. Concrete; maps to Layer-1 NODE_TYPE NATURAL_PERSON.',                         'FIBO-FND-AAP-PPL: NaturalPerson',            80),
    ('FINANCIAL_INSTRUMENT', 'Financial Instrument', 'THING',                TRUE,  'Abstract tradable / holdable financial contract or security.',                                                                                          'FIBO-FBC-FI: FinancialInstrument',           90),
    ('EQUITY',               'Equity',               'FINANCIAL_INSTRUMENT', FALSE, 'An ownership share in a legal entity. Concrete; maps to Layer-1 NODE_TYPE EQUITY.',                                                                      'FIBO-SEC-EQ: EquityInstrument',             100),
    ('BOND',                 'Bond',                 'FINANCIAL_INSTRUMENT', FALSE, 'A debt security. Concrete; maps to Layer-1 NODE_TYPE BOND.',                                                                                            'FIBO-SEC-DBT: DebtInstrument',              110),
    ('DERIVATIVE',           'Derivative',           'FINANCIAL_INSTRUMENT', FALSE, 'A contract deriving value from an underlying. Concrete; maps to Layer-1 NODE_TYPE DERIVATIVE.',                                                          'FIBO-DER: Derivative',                      120),
    ('LOAN',                 'Loan',                 'FINANCIAL_INSTRUMENT', FALSE, 'A credit facility / loan contract. Concrete; maps to Layer-1 NODE_TYPE LOAN.',                                                                          'FIBO-LOAN: Loan',                           130),
    ('EVENT',                'Event',                'THING',                TRUE,  'Abstract dated occurrence affecting entities or their relationships.',                                                                                  'FIBO-FND-DT-OC: Occurrence',                140),
    ('TRANSACTION',          'Transaction',          'EVENT',                FALSE, 'A financial transaction between parties. Concrete; maps to Layer-1 NODE_TYPE TRANSACTION.',                                                              'FIBO-FBC-PAS: Transaction',                 150),
    ('OWNERSHIP_CHANGE',     'Ownership Change',     'EVENT',                FALSE, 'A change in an ownership stake over time. Concrete; maps to Layer-1 NODE_TYPE OWNERSHIP_CHANGE.',                                                        'FIBO-BE: OwnershipChange',                  160),
    ('DEFAULT_EVENT',        'Default Event',        'EVENT',                FALSE, 'A credit default / obligation-failure event. Concrete; maps to Layer-1 NODE_TYPE DEFAULT_EVENT.',                                                        'FIBO-FBC-DAP: DefaultEvent',                170);


/* ============================================================================
   2.2  ONT_RELATION_DEF — what each edge type MEANS (domain / range / behavior)
   ----------------------------------------------------------------------------
   One row per Layer-1 EDGE_TYPE. RELATION_KEY equals the Layer-1 KG_EDGE.EDGE_TYPE
   (join contract). SRC_CLASS_KEY / DST_CLASS_KEY constrain the domain/range using
   ONT_CLASS keys (may be abstract). IS_TRANSITIVE drives Phase-4 traversal/closure;
   IS_INFERRED marks relations that are DERIVED, never raw-loaded.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF (
    RELATION_KEY   STRING   NOT NULL
                   COMMENT 'UPPER_SNAKE relation identifier. EQUALS a Layer-1 KG_EDGE.EDGE_TYPE value (the join contract). Not an OWL object property / IRI.',
    LABEL          STRING
                   COMMENT 'Human-readable Title Case prose label, e.g. "Owns". Display only.',
    SRC_CLASS_KEY  STRING
                   COMMENT 'Domain: the class the SOURCE (KG_EDGE.SRC_ID) node must be (references ONT_CLASS.CLASS_KEY; may be an abstract superclass).',
    DST_CLASS_KEY  STRING
                   COMMENT 'Range: the class the TARGET (KG_EDGE.DST_ID) node must be (references ONT_CLASS.CLASS_KEY; may be an abstract superclass).',
    IS_INFERRED    BOOLEAN  NOT NULL
                   COMMENT 'TRUE = derived by a later phase, never raw-loaded (HAS_UBO). FALSE = raw relationship loaded in Phase 3.',
    IS_TRANSITIVE  BOOLEAN
                   COMMENT 'TRUE where the relation composes along a path (OWNS/CONTROLS/PARENT_OF chains). Drives Phase-4 recursive traversal / closure.',
    INVERSE_OF     STRING
                   COMMENT 'UPPER_SNAKE relation key of the inverse relation, only where a real inverse exists in our edge set (e.g. COUNTERPARTY_TO is symmetric = its own inverse). NULL otherwise.',
    DEFINITION     STRING
                   COMMENT 'Business meaning and the domain/range rationale in FIBO-aligned prose. No OWL/IRI syntax.',

    CONSTRAINT PK_ONT_RELATION_DEF PRIMARY KEY (RELATION_KEY)
    -- NOTE: PRIMARY KEY informational only; SRC/DST_CLASS_KEY and INVERSE_OF are
    --       logical references to other L2 rows (not enforced by Snowflake).
)
COMMENT = 'L2 ontology metadata: relationship-type definitions with domain/range and transitivity/inference flags. RELATION_KEY = Layer-1 EDGE_TYPE (join contract).';

TRUNCATE TABLE ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF;
INSERT INTO ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF
    (RELATION_KEY, LABEL, SRC_CLASS_KEY, DST_CLASS_KEY, IS_INFERRED, IS_TRANSITIVE, INVERSE_OF, DEFINITION)
VALUES
    ('OWNS',            'Owns',                            'PARTY',                'LEGAL_ENTITY',         FALSE, TRUE,  NULL,              'A party holds an ownership stake (JSON payload key PROPS:pct) in a legal entity. Domain PARTY — both persons and organizations can own; range LEGAL_ENTITY — only legal entities can be owned (you cannot own a natural person). TRANSITIVE: stakes compose MULTIPLICATIVELY along a chain, the basis of the Phase-4 effective-ownership closure.'),
    ('CONTROLS',        'Controls',                        'PARTY',                'LEGAL_ENTITY',         FALSE, TRUE,  NULL,              'A party exercises control (voting rights, board, veto) over a legal entity, independent of raw ownership percentage. TRANSITIVE along control chains.'),
    ('GUARANTOR_OF',    'Guarantor Of',                    'PARTY',                'FINANCIAL_INSTRUMENT', FALSE, FALSE, NULL,              'A party guarantees a financial instrument / obligation (typically a LOAN or BOND) — the basis of guarantor-exposure analysis. Not transitive.'),
    ('COUNTERPARTY_TO', 'Counterparty To',                 'PARTY',                'PARTY',                FALSE, FALSE, 'COUNTERPARTY_TO', 'A party is a counterparty to another party in a trade / contract. SYMMETRIC: it is its own inverse (recorded in INVERSE_OF). Not transitive.'),
    ('ISSUED_BY',       'Issued By',                       'FINANCIAL_INSTRUMENT', 'LEGAL_ENTITY',         FALSE, FALSE, NULL,              'A financial instrument is issued by a legal entity (the issuer). Domain FINANCIAL_INSTRUMENT, range LEGAL_ENTITY. Not transitive.'),
    ('PARENT_OF',       'Parent Of',                       'LEGAL_ENTITY',         'LEGAL_ENTITY',         FALSE, TRUE,  NULL,              'Corporate-hierarchy parent: a legal entity is the parent of a subsidiary legal entity. TRANSITIVE up/down the group tree. No child relation exists in our edge set, so INVERSE_OF is NULL.'),
    ('HAS_UBO',         'Has Ultimate Beneficial Owner',   'LEGAL_ENTITY',         'NATURAL_PERSON',       TRUE,  FALSE, NULL,              'INFERRED: collapses a multi-hop ownership/control chain to the ultimate beneficial owner — always a natural person — above the regulatory threshold. Derived in Phase 4, never raw-loaded. Not transitive (already the collapsed result).');


/* ============================================================================
   2.3  ONT_PROPERTY — declared attributes per class or relation
   ----------------------------------------------------------------------------
   Documents which keys are expected inside KG_NODE.PROPS / KG_EDGE.PROPS. An owner
   is either a CLASS or a RELATION, distinguished by OWNER_KIND + OWNER_KEY.
   IMPORTANT NAMESPACE NOTE: PROPERTY_KEY values are JSON PAYLOAD KEYS (the literal
   keys that appear inside the PROPS VARIANT JSON, e.g. "jurisdiction", "pct").
   They are lower/snake JSON attribute names and are a DIFFERENT namespace from the
   UPPER_SNAKE TYPE keys (CLASS_KEY / RELATION_KEY). The OWL-naming ban applies to
   TYPE keys, NOT to these JSON attribute names.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L2_METADATA.ONT_PROPERTY (
    OWNER_KIND    STRING   NOT NULL
                  COMMENT 'Owner discriminator: CLASS | RELATION. Says whether OWNER_KEY references ONT_CLASS.CLASS_KEY or ONT_RELATION_DEF.RELATION_KEY.',
    OWNER_KEY     STRING   NOT NULL
                  COMMENT 'UPPER_SNAKE key of the owning class or relation (per OWNER_KIND).',
    PROPERTY_KEY  STRING   NOT NULL
                  COMMENT 'JSON PAYLOAD KEY as it appears INSIDE the PROPS VARIANT (e.g. "jurisdiction", "pct"). A JSON attribute name (lower/snake), NOT an UPPER_SNAKE type key — the OWL-naming ban does not apply here.',
    DATA_TYPE     STRING
                  COMMENT 'Logical type of the JSON value: STRING | NUMBER | DATE | BOOLEAN.',
    IS_REQUIRED   BOOLEAN
                  COMMENT 'TRUE where the Phase-3 load MUST populate this payload key (e.g. OWNS.pct is load-bearing for effective-ownership math).',
    DEFINITION    STRING
                  COMMENT 'What the attribute means. No OWL/IRI syntax.',

    CONSTRAINT PK_ONT_PROPERTY PRIMARY KEY (OWNER_KIND, OWNER_KEY, PROPERTY_KEY)
    -- NOTE: PRIMARY KEY informational only. OWNER_KEY is a logical reference to
    --       ONT_CLASS / ONT_RELATION_DEF depending on OWNER_KIND (not enforced).
)
COMMENT = 'L2 ontology metadata: representative (not exhaustive) declared attributes for classes and relations. PROPERTY_KEY values are JSON payload keys inside PROPS, distinct from UPPER_SNAKE type keys.';

TRUNCATE TABLE ONTOLOGY_POC.L2_METADATA.ONT_PROPERTY;
INSERT INTO ONTOLOGY_POC.L2_METADATA.ONT_PROPERTY
    (OWNER_KIND, OWNER_KEY, PROPERTY_KEY, DATA_TYPE, IS_REQUIRED, DEFINITION)
VALUES
    ('CLASS',    'CORPORATION',    'jurisdiction',        'STRING',  FALSE, 'ISO country / jurisdiction of incorporation (JSON payload key PROPS:jurisdiction).'),
    ('CLASS',    'CORPORATION',    'lei',                 'STRING',  FALSE, 'Legal Entity Identifier (JSON payload key PROPS:lei).'),
    ('CLASS',    'CORPORATION',    'incorporation_date',  'DATE',    FALSE, 'Date of incorporation (JSON payload key PROPS:incorporation_date).'),
    ('CLASS',    'BANK',           'lei',                 'STRING',  FALSE, 'Legal Entity Identifier of the bank (JSON payload key PROPS:lei).'),
    ('CLASS',    'FUND',           'aum',                 'NUMBER',  FALSE, 'Assets under management (JSON payload key PROPS:aum).'),
    ('CLASS',    'NATURAL_PERSON', 'nationality',         'STRING',  FALSE, 'Nationality of the individual (JSON payload key PROPS:nationality).'),
    ('CLASS',    'NATURAL_PERSON', 'dob',                 'DATE',    FALSE, 'Date of birth (JSON payload key PROPS:dob).'),
    ('CLASS',    'BOND',           'coupon_rate',         'NUMBER',  FALSE, 'Annual coupon rate percent (JSON payload key PROPS:coupon_rate).'),
    ('CLASS',    'BOND',           'maturity_date',       'DATE',    FALSE, 'Maturity date (JSON payload key PROPS:maturity_date).'),
    ('CLASS',    'DERIVATIVE',     'notional',            'NUMBER',  FALSE, 'Notional amount of the derivative contract (JSON payload key PROPS:notional).'),
    ('RELATION', 'OWNS',           'pct',                 'NUMBER',  TRUE,  'Ownership percentage carried on every OWNS edge (JSON payload key PROPS:pct). REQUIRED and load-bearing: the multiplicand in multiplicative effective-ownership math and the Phase-4 closure table.');


/* ============================================================================
   2.4  ONT_PERMISSION — governance descriptors (queryable governance metadata)
   ----------------------------------------------------------------------------
   These rows DESCRIBE intended, per-class access for introspection in the Phase-4
   Governance model. They are demo governance METADATA, NOT real access control:
   actual enforcement is Snowflake RBAC (grants/roles), which is a SEPARATE
   mechanism. Nothing here grants or revokes anything.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L2_METADATA.ONT_PERMISSION (
    PERMISSION_ID  STRING   NOT NULL
                   COMMENT 'Stable id of this governance descriptor row. Primary key.',
    ROLE_NAME      STRING
                   COMMENT 'Name of the (demo) role the descriptor is about, e.g. RISK_ANALYST, COMPLIANCE, ONTOLOGY_POC_ROLE. Descriptive text — not a live grant.',
    CLASS_KEY      STRING
                   COMMENT 'Class the descriptor applies to (references ONT_CLASS.CLASS_KEY; may be abstract, meaning it covers the subtree).',
    ACCESS_LEVEL   STRING
                   COMMENT 'Intended access: READ | WRITE | NONE. Descriptive only.',
    DEFINITION     STRING
                   COMMENT 'Why this governance intent exists. No OWL/IRI syntax.',

    CONSTRAINT PK_ONT_PERMISSION PRIMARY KEY (PERMISSION_ID)
    -- NOTE: PRIMARY KEY informational only. These rows do NOT enforce security;
    --       real enforcement is Snowflake RBAC, configured separately.
)
COMMENT = 'L2 ontology metadata: DESCRIPTIVE governance intents per role/class for introspection (Phase-4 Governance model). Not real RBAC — Snowflake grants enforce access separately.';

TRUNCATE TABLE ONTOLOGY_POC.L2_METADATA.ONT_PERMISSION;
INSERT INTO ONTOLOGY_POC.L2_METADATA.ONT_PERMISSION
    (PERMISSION_ID, ROLE_NAME, CLASS_KEY, ACCESS_LEVEL, DEFINITION)
VALUES
    ('PERM_001', 'RISK_ANALYST',      'PARTY',                'READ',  'Risk analysts may read all party data for counterparty-exposure analysis (covers the PARTY subtree).'),
    ('PERM_002', 'RISK_ANALYST',      'FINANCIAL_INSTRUMENT', 'READ',  'Risk analysts may read instrument data for exposure aggregation (covers the FINANCIAL_INSTRUMENT subtree).'),
    ('PERM_003', 'RISK_ANALYST',      'NATURAL_PERSON',       'NONE',  'Risk analysts have no default access to natural-person PII; UBO identity is handled by Compliance.'),
    ('PERM_004', 'COMPLIANCE',        'NATURAL_PERSON',       'READ',  'Compliance may read natural-person / UBO identity data for KYC and beneficial-ownership review.'),
    ('PERM_005', 'COMPLIANCE',        'LEGAL_ENTITY',         'WRITE', 'Compliance may maintain legal-entity records (covers the LEGAL_ENTITY subtree).'),
    ('PERM_006', 'ONTOLOGY_POC_ROLE', 'THING',                'READ',  'Operational POC role: read access across the whole ontology (root THING = all classes).');


/* ============================================================================
   2.5  ONT_RULE — declarative inference / business rules (as metadata)
   ----------------------------------------------------------------------------
   Each row DEFINES a rule the Phase-4 inference logic READS and applies. These are
   declarative DEFINITIONS ONLY — the rule EXECUTION (recursive CTEs, closure math,
   HAS_UBO derivation) is Phase 4 and is explicitly NOT in scope here. PARAMS is a
   VARIANT so rule-type-specific parameters (thresholds, depth caps) stay flexible.
   ----------------------------------------------------------------------------
   NOTE: PARAMS is seeded via INSERT ... SELECT with PARSE_JSON() because Snowflake
   does not accept function calls (like PARSE_JSON) in an INSERT ... VALUES clause.
   ============================================================================ */
CREATE OR REPLACE TABLE ONTOLOGY_POC.L2_METADATA.ONT_RULE (
    RULE_ID       STRING   NOT NULL
                  COMMENT 'Stable id of the rule definition. Primary key.',
    RULE_TYPE     STRING
                  COMMENT 'Rule category: TRANSITIVE_OWNERSHIP | CYCLE_DETECTION | UBO_THRESHOLD | INVERSE.',
    RELATION_KEY  STRING
                  COMMENT 'The relation the rule acts on (references ONT_RELATION_DEF.RELATION_KEY), e.g. OWNS for transitive/threshold rules.',
    PARAMS        VARIANT
                  COMMENT 'Rule-type-specific parameters as JSON, e.g. {"threshold_pct":25} for the UBO regulatory line. JSON payload keys (lower/snake), not type keys.',
    IS_ACTIVE     BOOLEAN
                  COMMENT 'TRUE if Phase-4 inference should apply this rule.',
    DEFINITION    STRING
                  COMMENT 'What the rule does and what it produces. Declarative definition consumed by Phase-4 logic — not executable code. No OWL/IRI syntax.',

    CONSTRAINT PK_ONT_RULE PRIMARY KEY (RULE_ID)
    -- NOTE: PRIMARY KEY informational only; RELATION_KEY is a logical reference
    --       to ONT_RELATION_DEF (not enforced by Snowflake).
)
COMMENT = 'L2 ontology metadata: declarative inference/business rule DEFINITIONS read by the Phase-4 inference engine. Rule rows only — rule execution is Phase 4, out of scope here.';

TRUNCATE TABLE ONTOLOGY_POC.L2_METADATA.ONT_RULE;
INSERT INTO ONTOLOGY_POC.L2_METADATA.ONT_RULE
    (RULE_ID, RULE_TYPE, RELATION_KEY, PARAMS, IS_ACTIVE, DEFINITION)
SELECT 'RULE_TRANSITIVE_OWNERSHIP',      'TRANSITIVE_OWNERSHIP', 'OWNS',            PARSE_JSON('{"multiply_pct": true}'), TRUE, 'Compose OWNS edges along each path, MULTIPLYING PROPS:pct to yield effective ownership percent. Consumed by the Phase-4 closure table.'                     UNION ALL
SELECT 'RULE_UBO_THRESHOLD',             'UBO_THRESHOLD',        'OWNS',            PARSE_JSON('{"threshold_pct": 25}'),  TRUE, 'Flag a natural person as an ultimate beneficial owner (produces the inferred HAS_UBO relation) when cumulative effective ownership reaches the regulatory 25% line.' UNION ALL
SELECT 'RULE_CYCLE_DETECTION_OWNS',      'CYCLE_DETECTION',      'OWNS',            PARSE_JSON('{"max_depth": 20}'),      TRUE, 'Detect circular ownership so Phase-4 recursive traversal terminates; max_depth caps runaway recursion.'                                                       UNION ALL
SELECT 'RULE_CYCLE_DETECTION_CONTROLS',  'CYCLE_DETECTION',      'CONTROLS',        PARSE_JSON('{"max_depth": 20}'),      TRUE, 'Detect circular control chains during Phase-4 control-graph traversal.'                                                                                       UNION ALL
SELECT 'RULE_INVERSE_COUNTERPARTY',      'INVERSE',              'COUNTERPARTY_TO', PARSE_JSON('{"symmetric": true}'),     TRUE, 'COUNTERPARTY_TO is symmetric; materialize the reverse direction during Phase-4 traversal so exposure is visible from both parties.';


/* ============================================================================
   2.6  SMOKE TEST  (run AFTER this script — verifies metadata self-consistency)
   ----------------------------------------------------------------------------
   Intentionally COMMENTED so the seed script itself only creates + seeds. These
   queries need NO Layer-1 instance data (Phase 3): checks 1 and 2 compare the
   metadata KEYS against the KNOWN Layer-1 type enumerations (hardcoded here as the
   contract), and checks 3 and 4 validate the hierarchy shape. Each expects the
   result noted; any other result is a FAIL to fix before Phase 3/4.
   ============================================================================ */

-- (1) JOIN CONTRACT — concrete classes vs known Layer-1 NODE_TYPE set.
--     Every CONCRETE ONT_CLASS.CLASS_KEY must equal a Layer-1 NODE_TYPE, and every
--     Layer-1 NODE_TYPE must have a concrete class. EXPECT ZERO rows (both sides).
-- WITH expected_node_types(node_type) AS (
--     SELECT * FROM VALUES
--       ('CORPORATION'),('FUND'),('TRUST'),('BANK'),('NATURAL_PERSON'),
--       ('EQUITY'),('BOND'),('DERIVATIVE'),('LOAN'),
--       ('TRANSACTION'),('OWNERSHIP_CHANGE'),('DEFAULT_EVENT')
-- )
-- SELECT 'CONCRETE_CLASS_NOT_IN_NODE_TYPES' AS problem, c.CLASS_KEY AS key
-- FROM   ONTOLOGY_POC.L2_METADATA.ONT_CLASS c
-- LEFT JOIN expected_node_types e ON e.node_type = c.CLASS_KEY
-- WHERE  c.IS_ABSTRACT = FALSE AND e.node_type IS NULL
-- UNION ALL
-- SELECT 'NODE_TYPE_HAS_NO_CONCRETE_CLASS' AS problem, e.node_type AS key
-- FROM   expected_node_types e
-- LEFT JOIN ONTOLOGY_POC.L2_METADATA.ONT_CLASS c
--        ON c.CLASS_KEY = e.node_type AND c.IS_ABSTRACT = FALSE
-- WHERE  c.CLASS_KEY IS NULL;

-- (2) RELATION_KEY set exactly matches the known Layer-1 EDGE_TYPE set.
--     EXPECT ZERO rows (both directions).
-- WITH expected_edge_types(edge_type) AS (
--     SELECT * FROM VALUES
--       ('OWNS'),('CONTROLS'),('GUARANTOR_OF'),('COUNTERPARTY_TO'),
--       ('ISSUED_BY'),('PARENT_OF'),('HAS_UBO')
-- )
-- SELECT 'RELATION_NOT_IN_EDGE_TYPES' AS problem, r.RELATION_KEY AS key
-- FROM   ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF r
-- LEFT JOIN expected_edge_types e ON e.edge_type = r.RELATION_KEY
-- WHERE  e.edge_type IS NULL
-- UNION ALL
-- SELECT 'EDGE_TYPE_HAS_NO_RELATION' AS problem, e.edge_type AS key
-- FROM   expected_edge_types e
-- LEFT JOIN ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF r ON r.RELATION_KEY = e.edge_type
-- WHERE  r.RELATION_KEY IS NULL;

-- (3) No dangling PARENT_KEY — every non-root parent resolves to a CLASS_KEY.
--     EXPECT ZERO rows.
-- SELECT c.CLASS_KEY, c.PARENT_KEY
-- FROM   ONTOLOGY_POC.L2_METADATA.ONT_CLASS c
-- LEFT JOIN ONTOLOGY_POC.L2_METADATA.ONT_CLASS p ON p.CLASS_KEY = c.PARENT_KEY
-- WHERE  c.PARENT_KEY IS NOT NULL AND p.CLASS_KEY IS NULL;

-- (4) Exactly one root, and it is THING. EXPECT one row: THING | 1.
-- SELECT MAX(CLASS_KEY) AS root_class, COUNT(*) AS root_count
-- FROM   ONTOLOGY_POC.L2_METADATA.ONT_CLASS
-- WHERE  PARENT_KEY IS NULL;
--   -- PASS iff root_count = 1 AND root_class = 'THING'.


/* ============================================================================
   WHAT RAN (summary)
   ----------------------------------------------------------------------------
   - Table : ONTOLOGY_POC.L2_METADATA.ONT_CLASS         (17 rows: 5 abstract + 12 concrete)
   - Table : ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF  ( 7 rows: one per EDGE_TYPE)
   - Table : ONTOLOGY_POC.L2_METADATA.ONT_PROPERTY      (11 rows: representative attrs incl. OWNS.pct required)
   - Table : ONTOLOGY_POC.L2_METADATA.ONT_PERMISSION    ( 6 rows: descriptive governance intents)
   - Table : ONTOLOGY_POC.L2_METADATA.ONT_RULE          ( 5 rows: transitive/UBO/cycle/inverse defs)
   - Seeding: idempotent (CREATE OR REPLACE + TRUNCATE-then-INSERT) — re-run yields identical rows.
   - Smoke tests (commented) validate the join contract and hierarchy shape.

   NEXT: Phase 3 — synthetic FS graph loaded into Layer 1 (KG_NODE / KG_EDGE),
         satisfying the enumerations this metadata layer joins to.
   ============================================================================ */
