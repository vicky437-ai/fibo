/* ============================================================================
   00_setup.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
                  (beneficial ownership + counterparty risk)
   Phase        : 0 — Foundations
   Purpose      : Create the database, layered schemas, a cost-controlled
                  warehouse, and a demo role. Establish the Phase-0 region /
                  feature-availability checklist the operator must confirm
                  before proceeding.
   Dependencies : None. This is the first script to run.
   Execution    : Run FIRST, before 01_physical_model.sql.
   Run via      : CoCo (Snowflake Cortex Code) against trial `ss_poc`.
                  Claude Code CLI generates this file only — it does NOT execute.
   Guardrails   : Snowflake GA features only. Idempotent / re-runnable.
                  Fully-qualified object names. Comments explain WHY.

   WHY a single universal DB with layered schemas: the ontology pattern keeps
   facts stored once (physical), meaning defined as metadata, and abstraction
   generated dynamically. Each layer lives in its own schema so responsibility
   boundaries stay explicit and later phases can be granted/dropped in isolation.
   ============================================================================ */


/* ----------------------------------------------------------------------------
   0.0  SESSION ROLE
   Use an account-level role capable of creating databases, warehouses and
   roles. ACCOUNTADMIN is used on the trial for simplicity; downgrade to a
   dedicated admin role in a hardened environment.
   ---------------------------------------------------------------------------- */
-- EDIT: change if your provisioning role differs on the ss_poc trial.
USE ROLE ACCOUNTADMIN;


/* ----------------------------------------------------------------------------
   0.1  DATABASE
   IF NOT EXISTS keeps the script re-runnable during demo prep without dropping
   any objects already created by later phases.
   ---------------------------------------------------------------------------- */
CREATE DATABASE IF NOT EXISTS ONTOLOGY_POC
  COMMENT = 'Ontology on Snowflake POC (Financial Services): beneficial ownership + counterparty risk. Facts stored once; meaning as metadata; abstraction generated.';


/* ----------------------------------------------------------------------------
   0.2  LAYERED SCHEMAS
   One schema per layer of the 5-layer ontology pattern, plus an APP schema for
   the Streamlit-in-Snowflake UI. Phase 0-1 only populate L1_PHYSICAL; the rest
   are created now so grants and structure are stable across the whole build.
   ---------------------------------------------------------------------------- */
CREATE SCHEMA IF NOT EXISTS ONTOLOGY_POC.L1_PHYSICAL
  COMMENT = 'Layer 1 — Physical model. Universal instance tables (KG_NODE, KG_EDGE). Instances only: no inheritance, no business meaning.';

CREATE SCHEMA IF NOT EXISTS ONTOLOGY_POC.L2_METADATA
  COMMENT = 'Layer 2 — Ontology metadata. Class hierarchy, relationship types, inheritance rules (ONT_* tables). Populated in Phase 2.';

CREATE SCHEMA IF NOT EXISTS ONTOLOGY_POC.L3_VIEWS
  COMMENT = 'Layer 3 — Generated views + native graph traversal. Per-class VW_* views and recursive-CTE / closure-table graph logic. Phase 4+.';

CREATE SCHEMA IF NOT EXISTS ONTOLOGY_POC.L4_SEMANTIC
  COMMENT = 'Layer 4 — Semantic models. Cortex Analyst semantic YAML models built over L3 views. Phase 5+.';

CREATE SCHEMA IF NOT EXISTS ONTOLOGY_POC.L5_AGENT
  COMMENT = 'Layer 5 — Cortex Agent. Agent + Cortex Search / Analyst tool wiring for natural-language Q&A. Phase 6+.';

CREATE SCHEMA IF NOT EXISTS ONTOLOGY_POC.APP
  COMMENT = 'Streamlit-in-Snowflake UI objects for the customer-facing demo. Phase 10.';


/* ----------------------------------------------------------------------------
   0.3  WAREHOUSE
   Demo-scoped and cost-controlled. XSMALL is ample for POC data volumes;
   auto-suspend at 60s and INITIALLY_SUSPENDED prevent idle credit burn.
   CREATE OR REPLACE is safe here — the warehouse holds no state.
   ---------------------------------------------------------------------------- */
CREATE OR REPLACE WAREHOUSE ONTOLOGY_POC_WH
  WAREHOUSE_SIZE      = 'XSMALL'
  AUTO_SUSPEND        = 60
  AUTO_RESUME         = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Demo-scoped, cost-controlled warehouse for the Ontology POC. XSMALL; suspends after 60s idle; starts suspended.';


/* ----------------------------------------------------------------------------
   0.4  ROLE + GRANTS
   A dedicated role isolates POC privileges. USAGE (not OWNERSHIP) is granted so
   the role can operate within objects owned by the provisioning admin role.
   ---------------------------------------------------------------------------- */
CREATE ROLE IF NOT EXISTS ONTOLOGY_POC_ROLE
  COMMENT = 'Operational role for the Ontology on Snowflake POC.';

-- Database + warehouse usage.
GRANT USAGE ON DATABASE  ONTOLOGY_POC     TO ROLE ONTOLOGY_POC_ROLE;
GRANT USAGE ON WAREHOUSE ONTOLOGY_POC_WH  TO ROLE ONTOLOGY_POC_ROLE;

-- Schema usage (per-schema; explicit is clearer than blanket future grants here).
GRANT USAGE ON SCHEMA ONTOLOGY_POC.L1_PHYSICAL TO ROLE ONTOLOGY_POC_ROLE;
GRANT USAGE ON SCHEMA ONTOLOGY_POC.L2_METADATA TO ROLE ONTOLOGY_POC_ROLE;
GRANT USAGE ON SCHEMA ONTOLOGY_POC.L3_VIEWS    TO ROLE ONTOLOGY_POC_ROLE;
GRANT USAGE ON SCHEMA ONTOLOGY_POC.L4_SEMANTIC TO ROLE ONTOLOGY_POC_ROLE;
GRANT USAGE ON SCHEMA ONTOLOGY_POC.L5_AGENT    TO ROLE ONTOLOGY_POC_ROLE;
GRANT USAGE ON SCHEMA ONTOLOGY_POC.APP         TO ROLE ONTOLOGY_POC_ROLE;

-- Allow the role to create the objects each phase needs, in the schemas it owns.
-- (DDL privileges granted where later phases will build; extend per phase.)
GRANT CREATE TABLE, CREATE VIEW ON SCHEMA ONTOLOGY_POC.L1_PHYSICAL TO ROLE ONTOLOGY_POC_ROLE;
GRANT CREATE TABLE, CREATE VIEW ON SCHEMA ONTOLOGY_POC.L2_METADATA TO ROLE ONTOLOGY_POC_ROLE;
GRANT CREATE VIEW                ON SCHEMA ONTOLOGY_POC.L3_VIEWS    TO ROLE ONTOLOGY_POC_ROLE;

-- Grant the role to the human operator so they can assume it.
-- EDIT: set to your username on the ss_poc trial (do not leave the placeholder).
GRANT ROLE ONTOLOGY_POC_ROLE TO USER <YOUR_USERNAME>;


/* ============================================================================
   0.5  PHASE-0 REGION / FEATURE-AVAILABILITY CHECK  (OPERATOR ACTION REQUIRED)
   ----------------------------------------------------------------------------
   The later phases depend on Cortex features whose availability varies by
   cloud/region. Confirm all three below in the ss_poc account/region BEFORE
   investing in Phases 4-6. Do NOT assume availability.

   Run each check, record PASS/FAIL, and if any FAIL note the fallback plan
   (e.g. GraphRAG-on-Cortex-Search variant, or defer the agent layer).
   ---------------------------------------------------------------------------- */

-- (a) Current account / region context — record these alongside your results.
SELECT
  CURRENT_ACCOUNT()               AS account,
  CURRENT_REGION()                AS region,
  CURRENT_AVAILABLE_ROLES()       AS available_roles;

-- (b) CORTEX ANALYST availability.
--     Cortex Analyst is consumed as a REST endpoint over a semantic model; it
--     has no single GA "is-enabled" scalar function. Verify via the manual
--     checklist below.
-- VERIFY: In Snowsight, confirm the "Cortex Analyst" feature is listed/enabled
--         for this account & region (Snowsight > AI & ML / Cortex). Cross-check
--         against the Snowflake "Cortex Analyst regional availability" docs for
--         CURRENT_REGION() above. Record PASS/FAIL.

-- (c) CORTEX SEARCH availability.
--     Backs the GraphRAG variant. Availability is regional.
-- VERIFY: Confirm CREATE CORTEX SEARCH SERVICE is permitted in this region
--         (Snowsight > AI & ML, or attempt a throwaway service create in a
--         scratch schema and drop it). Cross-check the "Cortex Search regional
--         availability" docs for CURRENT_REGION(). Record PASS/FAIL.
--     NOTE: A definitive create/drop probe is deferred to the phase that owns
--           Cortex Search — do not create objects from this setup script.

-- (d) CORTEX AGENT (`auto` model routing) availability.
--     GOTCHA: the Cortex Agent `auto` model choice is NOT available in every
--     region; where absent, an explicit supported model must be pinned instead.
-- VERIFY: Confirm Cortex Agent is available for CURRENT_REGION() and whether the
--         `auto` model option is offered (Snowsight > AI & ML > Agents, and the
--         "Cortex Agents regional availability" docs). If `auto` is unavailable,
--         record the specific model to pin in Phase 6. Record PASS/FAIL + model.

-- (e) OPTIONAL: list foundation models visible to this account, if the GA
--     Cortex model catalog view is present. This view may not exist in all
--     regions; treat a "does not exist" error as inconclusive, not as failure.
-- VERIFY: run and, if it errors, fall back to the Snowsight model list.
--   SELECT * FROM SNOWFLAKE.INFORMATION_SCHEMA.CORTEX_FUNCTIONS;  -- VERIFY: view name/availability varies; confirm before relying on it.


/* ============================================================================
   WHAT RAN (summary)
   ----------------------------------------------------------------------------
   - Database  : ONTOLOGY_POC
   - Schemas   : L1_PHYSICAL, L2_METADATA, L3_VIEWS, L4_SEMANTIC, L5_AGENT, APP
   - Warehouse : ONTOLOGY_POC_WH (XSMALL, auto-suspend 60s, starts suspended)
   - Role      : ONTOLOGY_POC_ROLE (+ usage/DDL grants; granted to <YOUR_USERNAME>)
   - Checklist : Phase-0 feature checks for Cortex Analyst / Search / Agent
                 are OPERATOR ACTIONS — complete them before Phases 4-6.

   NEXT: run 01_physical_model.sql to create the L1_PHYSICAL instance tables.
   ============================================================================ */
