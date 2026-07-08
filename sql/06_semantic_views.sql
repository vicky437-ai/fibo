/* ============================================================================
   06_semantic_views.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
   Phase        : 7 (Part A) — Semantic VIEW objects (the form a Cortex Agent's
                  Analyst tool consumes via `semantic_view:`)
   Purpose      : Translate the three staged Cortex Analyst YAML models into
                  first-class CREATE SEMANTIC VIEW objects in L4_SEMANTIC:
                    - SEMANTIC_VIEW_KG         <- semantic_kg.yaml
                    - SEMANTIC_VIEW_ONTOLOGY   <- semantic_ontology.yaml  (the star)
                    - SEMANTIC_VIEW_GOVERNANCE <- semantic_governance.yaml
   Dependencies : Phases 0-5 (L1 tables, L2 ONT_* tables, L3 views/closure/
                  inferred) built and loaded on trial `ssis_poc`.
   Execution    : Run via CoCo against `ssis_poc`. Idempotent (CREATE OR REPLACE).
   Guardrails   : GA features only. Fully-qualified. Every semantic-view column
                  maps to a REAL L1/L2/L3 column (cross-checked vs the DDL).

   -- VERIFY: CREATE SEMANTIC VIEW is a newer object. Confirm the exact clause
   --         grammar (TABLES / RELATIONSHIPS / FACTS / DIMENSIONS / METRICS /
   --         WITH SYNONYMS / COMMENT) against the current docs before running:
   --   https://docs.snowflake.com/en/sql-reference/sql/create-semantic-view
   --   https://docs.snowflake.com/en/user-guide/views-semantic/overview
   -- NOTE: CREATE SEMANTIC VIEW has TABLES/DIMENSIONS/FACTS/METRICS but NO
   --       separate TIME_DIMENSIONS clause — the YAML time_dimensions are folded
   --       into DIMENSIONS here (DATE/TIMESTAMP-typed dimensions).
   -- NOTE: Expressions reference the base physical columns (unqualified inside
   --       each logical-table's clause entry); VARIANT payloads are cast to
   --       scalars exactly as in the YAML (no VARIANT/OBJECT/ARRAY exposed).
   -- FALLBACK: if this account cannot create SEMANTIC VIEWs, keep the agent
   --           Analyst tools pointed at the staged YAML files instead (see
   --           README_PHASE_7_8.md "Semantic-view vs staged-YAML" section).
   ============================================================================ */

USE ROLE      ONTOLOGY_POC_ROLE;
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.L4_SEMANTIC;


/* ============================================================================
   6.1  SEMANTIC_VIEW_KG  — concrete knowledge graph (KG_NODE, KG_EDGE, enriched)
   Serves direct / single-hop / list-by-type / issuance questions.
   ============================================================================ */
CREATE OR REPLACE SEMANTIC VIEW ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_KG
  TABLES (
    kg_node AS ONTOLOGY_POC.L1_PHYSICAL.KG_NODE
      PRIMARY KEY (NODE_ID)
      WITH SYNONYMS = ('entities', 'companies', 'parties', 'instruments')
      COMMENT = 'Financial entity instances (the A-Box).',
    kg_edge AS ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE
      PRIMARY KEY (EDGE_ID)
      WITH SYNONYMS = ('relationships', 'links', 'connections')
      COMMENT = 'Directed relationship instances between entities.',
    relationship_enriched AS ONTOLOGY_POC.L3_VIEWS.VW_ONT_RELATIONSHIP
      PRIMARY KEY (EDGE_ID)
      WITH SYNONYMS = ('relationships with meaning', 'semantic edges')
      COMMENT = 'Edges joined to their ontology relationship definition.'
  )
  RELATIONSHIPS (
    -- -- VERIFY: relationship grammar `name AS many(col) REFERENCES one(col)`.
    edge_source_to_node AS kg_edge (SRC_ID) REFERENCES kg_node (NODE_ID),
    edge_target_to_node AS kg_edge (DST_ID) REFERENCES kg_node (NODE_ID)
  )
  FACTS (
    -- Row-level numeric attributes (cast from PROPS VARIANT — never raw VARIANT).
    kg_node.assets_under_management AS PROPS:aum::number
      WITH SYNONYMS = ('aum', 'fund size', 'managed assets')
      COMMENT = 'Assets under management of a fund (PROPS:aum).',
    kg_node.derivative_notional AS PROPS:notional::number
      WITH SYNONYMS = ('notional', 'contract notional', 'face amount')
      COMMENT = 'Notional amount of a derivative (PROPS:notional).',
    kg_node.bond_coupon_rate AS PROPS:coupon_rate::number
      WITH SYNONYMS = ('coupon', 'interest rate')
      COMMENT = 'Annual coupon rate percent of a bond (PROPS:coupon_rate).',
    kg_node.loan_principal AS PROPS:principal::number
      WITH SYNONYMS = ('principal', 'loan amount', 'facility size')
      COMMENT = 'Principal amount of a loan (PROPS:principal).',
    kg_node.transaction_amount AS PROPS:amount::number
      WITH SYNONYMS = ('amount', 'deal size', 'transaction value')
      COMMENT = 'Monetary amount of a transaction (PROPS:amount).',
    kg_edge.ownership_pct AS PROPS:pct::number
      WITH SYNONYMS = ('ownership percentage', 'stake', 'holding', 'direct stake', 'percent owned')
      COMMENT = 'DIRECT ownership percentage on an OWNS edge (PROPS:pct) — not look-through.'
  )
  DIMENSIONS (
    kg_node.node_id AS NODE_ID
      WITH SYNONYMS = ('entity id', 'company id', 'person id')
      COMMENT = 'Unique entity id.',
    kg_node.node_type AS NODE_TYPE
      WITH SYNONYMS = ('entity type', 'kind of party', 'classification', 'category')
      COMMENT = 'Concrete entity type (CORPORATION, FUND, BANK, NATURAL_PERSON, ...).',
    kg_node.name AS NAME
      WITH SYNONYMS = ('entity name', 'company name', 'person name', 'who')
      COMMENT = 'Human-readable entity name.',
    kg_node.jurisdiction AS PROPS:jurisdiction::string
      WITH SYNONYMS = ('country', 'domicile', 'country of incorporation')
      COMMENT = 'Jurisdiction of incorporation/domicile (PROPS:jurisdiction).',
    kg_node.lei AS PROPS:lei::string
      WITH SYNONYMS = ('legal entity identifier', 'lei code')
      COMMENT = 'Legal Entity Identifier (PROPS:lei).',
    kg_node.nationality AS PROPS:nationality::string
      WITH SYNONYMS = ('citizenship', 'passport country')
      COMMENT = 'Nationality of a natural person (PROPS:nationality).',
    kg_node.ticker AS PROPS:ticker::string
      WITH SYNONYMS = ('symbol', 'stock symbol')
      COMMENT = 'Equity ticker (PROPS:ticker).',
    kg_node.currency AS PROPS:currency::string
      WITH SYNONYMS = ('ccy', 'denomination currency')
      COMMENT = 'Currency of a loan/transaction (PROPS:currency).',
    kg_node.default_severity AS PROPS:severity::string
      WITH SYNONYMS = ('default type', 'severity of default')
      COMMENT = 'Severity of a default event (PROPS:severity).',
    -- YAML time_dimensions -> DATE dimensions here.
    kg_node.incorporation_date AS PROPS:incorporation_date::date
      WITH SYNONYMS = ('founding date', 'date incorporated')
      COMMENT = 'Incorporation date (PROPS:incorporation_date).',
    kg_node.establishment_date AS PROPS:establishment_date::date
      WITH SYNONYMS = ('trust start date', 'date established')
      COMMENT = 'Trust establishment date (PROPS:establishment_date).',
    kg_node.date_of_birth AS PROPS:dob::date
      WITH SYNONYMS = ('dob', 'birth date', 'born')
      COMMENT = 'Date of birth (PROPS:dob).',
    kg_node.bond_maturity_date AS PROPS:maturity_date::date
      WITH SYNONYMS = ('maturity', 'redemption date')
      COMMENT = 'Bond maturity date (PROPS:maturity_date).',
    kg_node.transaction_date AS PROPS:txn_date::date
      WITH SYNONYMS = ('trade date', 'deal date')
      COMMENT = 'Transaction date (PROPS:txn_date).',
    kg_node.default_event_date AS PROPS:event_date::date
      WITH SYNONYMS = ('date of default', 'default date')
      COMMENT = 'Default event date (PROPS:event_date).',
    kg_node.ingested_at AS TS_INGESTED
      WITH SYNONYMS = ('load time', 'ingestion time')
      COMMENT = 'Load-lineage timestamp.',
    kg_edge.edge_id AS EDGE_ID
      WITH SYNONYMS = ('relationship id', 'edge identifier')
      COMMENT = 'Unique relationship id.',
    kg_edge.source_id AS SRC_ID
      WITH SYNONYMS = ('from entity', 'source entity', 'owner id', 'parent id')
      COMMENT = 'From-entity of the relationship.',
    kg_edge.target_id AS DST_ID
      WITH SYNONYMS = ('to entity', 'target entity', 'owned entity', 'child id')
      COMMENT = 'To-entity of the relationship.',
    kg_edge.edge_type AS EDGE_TYPE
      WITH SYNONYMS = ('relationship type', 'link type', 'how they are related')
      COMMENT = 'OWNS, CONTROLS, GUARANTOR_OF, COUNTERPARTY_TO, ISSUED_BY, PARENT_OF.',
    kg_edge.effective_start AS EFFECTIVE_START
      WITH SYNONYMS = ('start date', 'valid from', 'since when')
      COMMENT = 'Relationship valid-from date.',
    kg_edge.effective_end AS EFFECTIVE_END
      WITH SYNONYMS = ('end date', 'valid until', 'divested on', 'expiry')
      COMMENT = 'Relationship valid-until date (NULL = still valid).',
    relationship_enriched.relation_label AS RELATION_LABEL
      WITH SYNONYMS = ('relationship name', 'readable relationship')
      COMMENT = 'Human-readable relationship label.',
    relationship_enriched.is_transitive AS IS_TRANSITIVE
      WITH SYNONYMS = ('transitive', 'chains', 'multi-hop')
      COMMENT = 'Whether the relationship composes along a chain.'
  )
  METRICS (
    -- Aggregation lives inside the metric expression.
    kg_node.node_count AS COUNT(kg_node.NODE_ID)
      WITH SYNONYMS = ('number of entities', 'how many', 'count of nodes')
      COMMENT = 'Count of entity instances.',
    kg_edge.edge_count AS COUNT(kg_edge.EDGE_ID)
      WITH SYNONYMS = ('number of relationships', 'how many edges')
      COMMENT = 'Count of relationship instances.',
    relationship_enriched.enriched_edge_count AS COUNT(relationship_enriched.EDGE_ID)
      WITH SYNONYMS = ('number of relationships')
      COMMENT = 'Count of enriched relationship rows.'
  )
  COMMENT = 'Knowledge-graph semantic view: concrete/direct/single-hop questions off raw L1 instances.';


/* ============================================================================
   6.2  SEMANTIC_VIEW_ONTOLOGY  — THE STAR: polymorphic party + effective
        ownership (closure) + inferred UBO. Serves look-through / ultimate /
        beneficial-owner questions a star schema cannot answer.
   ============================================================================ */
CREATE OR REPLACE SEMANTIC VIEW ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_ONTOLOGY
  TABLES (
    party AS ONTOLOGY_POC.L3_VIEWS.VW_ONT_PARTY
      PRIMARY KEY (NODE_ID)
      WITH SYNONYMS = ('parties', 'owners', 'shareholders', 'persons or companies')
      COMMENT = 'Polymorphic party spanning corporation/fund/trust/bank/natural person.',
    ownership_closure AS ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
      PRIMARY KEY (OWNER_ID, TARGET_ID)
      WITH SYNONYMS = ('effective ownership', 'look-through ownership')
      COMMENT = 'Effective ownership: sum over all paths of the product of stakes.',
    ultimate_beneficial_owner AS ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE
      PRIMARY KEY (EDGE_ID)
      WITH SYNONYMS = ('ubo', 'beneficial owners', 'controlling persons')
      COMMENT = 'Inferred HAS_UBO links (>= 25%): SRC_ID = entity, DST_ID = UBO person.'
  )
  RELATIONSHIPS (
    -- Resolve owner/target/UBO ids to party NAMES (many closure/inferred -> one party).
    closure_owner_to_party  AS ownership_closure (OWNER_ID)  REFERENCES party (NODE_ID),
    closure_target_to_party AS ownership_closure (TARGET_ID) REFERENCES party (NODE_ID),
    ubo_person_to_party     AS ultimate_beneficial_owner (DST_ID) REFERENCES party (NODE_ID),
    ubo_entity_to_party     AS ultimate_beneficial_owner (SRC_ID) REFERENCES party (NODE_ID)
  )
  FACTS (
    ownership_closure.effective_pct AS EFFECTIVE_PCT
      WITH SYNONYMS = ('effective ownership', 'ultimate stake', 'look-through ownership', 'beneficial percentage', 'real ownership', 'indirect ownership')
      COMMENT = 'Look-through effective ownership % (Σ over paths). Not a single direct stake.',
    ownership_closure.path_count AS PATH_COUNT
      WITH SYNONYMS = ('number of paths', 'how many routes')
      COMMENT = 'Distinct ownership paths (>1 = diamond).',
    ownership_closure.max_depth_reached AS MAX_DEPTH_REACHED
      WITH SYNONYMS = ('chain length', 'number of tiers', 'how many hops')
      COMMENT = 'Longest contributing chain length.',
    ultimate_beneficial_owner.ubo_effective_pct AS EFFECTIVE_PCT
      WITH SYNONYMS = ('ubo ownership', 'beneficial ownership percentage', 'controlling percentage')
      COMMENT = 'Effective ownership % of the beneficial owner (>= 25%).'
  )
  DIMENSIONS (
    party.node_id AS NODE_ID
      WITH SYNONYMS = ('party id', 'owner id', 'entity id')
      COMMENT = 'Unique party id.',
    party.node_type AS NODE_TYPE
      WITH SYNONYMS = ('party type', 'kind of owner', 'is it a person or a company')
      COMMENT = 'Concrete party subtype under the PARTY abstraction.',
    party.name AS NAME
      WITH SYNONYMS = ('party name', 'owner name', 'shareholder name', 'who')
      COMMENT = 'Human-readable party name.',
    party.class_key AS CLASS_KEY
      WITH SYNONYMS = ('ontology class', 'abstract class', 'superclass')
      COMMENT = 'Abstract class this row is exposed under (PARTY).',
    party.nationality AS PROPS:nationality::string
      WITH SYNONYMS = ('citizenship', 'person nationality')
      COMMENT = 'Nationality (natural persons).',
    party.jurisdiction AS PROPS:jurisdiction::string
      WITH SYNONYMS = ('country', 'domicile')
      COMMENT = 'Jurisdiction (legal entities).',
    ownership_closure.owner_id AS OWNER_ID
      WITH SYNONYMS = ('owner', 'ultimate owner', 'beneficial owner id', 'who owns')
      COMMENT = 'The indirect/ultimate owner party id.',
    ownership_closure.target_id AS TARGET_ID
      WITH SYNONYMS = ('owned entity', 'target company', 'what is owned')
      COMMENT = 'The owned target entity id.',
    ownership_closure.computed_at AS COMPUTED_AT
      WITH SYNONYMS = ('computed time', 'as of computation')
      COMMENT = 'When the closure was computed.',
    ultimate_beneficial_owner.edge_id AS EDGE_ID
      WITH SYNONYMS = ('ubo link id')
      COMMENT = 'Inferred UBO link id.',
    ultimate_beneficial_owner.entity_id AS SRC_ID
      WITH SYNONYMS = ('owned entity', 'company', 'which company')
      COMMENT = 'The legal entity that has the UBO.',
    ultimate_beneficial_owner.ubo_person_id AS DST_ID
      WITH SYNONYMS = ('ultimate beneficial owner', 'ubo', 'beneficial owner', 'controlling person', 'who ultimately owns')
      COMMENT = 'The natural person who is the UBO.',
    ultimate_beneficial_owner.edge_type AS EDGE_TYPE
      WITH SYNONYMS = ('relationship type')
      COMMENT = 'Always HAS_UBO.',
    ultimate_beneficial_owner.provenance AS PROVENANCE
      WITH SYNONYMS = ('derivation', 'how inferred')
      COMMENT = 'How the UBO link was derived.'
  )
  METRICS (
    party.party_count AS COUNT(party.NODE_ID)
      WITH SYNONYMS = ('number of parties', 'how many owners')
      COMMENT = 'Count of parties of any subtype.',
    ultimate_beneficial_owner.ubo_count AS COUNT(ultimate_beneficial_owner.EDGE_ID)
      WITH SYNONYMS = ('number of ubos', 'how many beneficial owners')
      COMMENT = 'Count of inferred UBO links.'
  )
  COMMENT = 'Ontology semantic view (the star): polymorphic party + effective ownership + inferred UBO.';


/* ============================================================================
   6.3  SEMANTIC_VIEW_GOVERNANCE  — the ontology itself as queryable metadata.
        Serves introspection: abstract classes, transitive relations, rules.
   ============================================================================ */
CREATE OR REPLACE SEMANTIC VIEW ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_GOVERNANCE
  TABLES (
    ontology_class AS ONTOLOGY_POC.L2_METADATA.ONT_CLASS
      PRIMARY KEY (CLASS_KEY)
      WITH SYNONYMS = ('classes', 'entity types', 'class hierarchy')
      COMMENT = 'Ontology class hierarchy.',
    ontology_relation AS ONTOLOGY_POC.L2_METADATA.ONT_RELATION_DEF
      PRIMARY KEY (RELATION_KEY)
      WITH SYNONYMS = ('relationships', 'relation definitions')
      COMMENT = 'Relationship-type definitions with domain/range and flags.',
    ontology_property AS ONTOLOGY_POC.L2_METADATA.ONT_PROPERTY
      WITH SYNONYMS = ('attributes', 'declared properties')
      COMMENT = 'Declared attributes per class/relation.',
    ontology_permission AS ONTOLOGY_POC.L2_METADATA.ONT_PERMISSION
      PRIMARY KEY (PERMISSION_ID)
      WITH SYNONYMS = ('access rules', 'governance', 'permissions')
      COMMENT = 'Descriptive governance access intents (not real RBAC).',
    ontology_rule AS ONTOLOGY_POC.L2_METADATA.ONT_RULE
      PRIMARY KEY (RULE_ID)
      WITH SYNONYMS = ('rules', 'inference rules')
      COMMENT = 'Declarative inference rules (definitions only).'
  )
  -- NOTE: no cross-table RELATIONSHIPS declared for governance — each ONT_*
  --       table is queried independently for introspection.
  DIMENSIONS (
    ontology_class.class_key AS CLASS_KEY
      WITH SYNONYMS = ('class', 'entity type', 'class name')
      COMMENT = 'Class identifier.',
    ontology_class.label AS LABEL
      WITH SYNONYMS = ('class label', 'readable name')
      COMMENT = 'Human-readable class label.',
    ontology_class.parent_key AS PARENT_KEY
      WITH SYNONYMS = ('parent class', 'superclass', 'inherits from', 'is a kind of')
      COMMENT = 'Superclass (NULL only for root THING).',
    ontology_class.is_abstract AS IS_ABSTRACT
      WITH SYNONYMS = ('abstract', 'conceptual', 'non-instantiable')
      COMMENT = 'Whether the class is abstract vs concrete.',
    ontology_class.definition AS DEFINITION
      WITH SYNONYMS = ('meaning', 'what it means')
      COMMENT = 'Business meaning of the class.',
    ontology_class.fibo_ref AS FIBO_REF
      WITH SYNONYMS = ('fibo alignment', 'standard reference')
      COMMENT = 'Informational FIBO alignment label (not an IRI).',
    ontology_relation.relation_key AS RELATION_KEY
      WITH SYNONYMS = ('relationship', 'relation', 'edge type')
      COMMENT = 'Relationship type identifier.',
    ontology_relation.rel_label AS LABEL
      WITH SYNONYMS = ('relationship name', 'readable relationship')
      COMMENT = 'Human-readable relationship label.',
    ontology_relation.source_class_key AS SRC_CLASS_KEY
      WITH SYNONYMS = ('domain', 'from class', 'source class')
      COMMENT = 'Domain class of the relationship.',
    ontology_relation.target_class_key AS DST_CLASS_KEY
      WITH SYNONYMS = ('range', 'to class', 'target class')
      COMMENT = 'Range class of the relationship.',
    ontology_relation.is_transitive AS IS_TRANSITIVE
      WITH SYNONYMS = ('transitive', 'chained', 'multi-hop', 'composes')
      COMMENT = 'Whether the relationship composes along a path.',
    ontology_relation.is_inferred AS IS_INFERRED
      WITH SYNONYMS = ('inferred', 'derived', 'computed', 'not raw loaded')
      COMMENT = 'Whether the relationship is derived by inference.',
    ontology_relation.inverse_of AS INVERSE_OF
      WITH SYNONYMS = ('inverse', 'reverse relationship', 'opposite of')
      COMMENT = 'Inverse relationship where one exists.',
    ontology_relation.rel_definition AS DEFINITION
      WITH SYNONYMS = ('meaning', 'description')
      COMMENT = 'Business meaning of the relationship.',
    ontology_property.owner_kind AS OWNER_KIND
      WITH SYNONYMS = ('owner kind', 'class or relation')
      COMMENT = 'Whether the attribute belongs to a CLASS or a RELATION.',
    ontology_property.owner_key AS OWNER_KEY
      WITH SYNONYMS = ('owning class', 'owning relation', 'belongs to')
      COMMENT = 'The class or relation the attribute belongs to.',
    ontology_property.property_key AS PROPERTY_KEY
      WITH SYNONYMS = ('attribute', 'property', 'field', 'json key')
      COMMENT = 'JSON payload attribute name.',
    ontology_property.data_type_declared AS DATA_TYPE
      WITH SYNONYMS = ('attribute type', 'value type')
      COMMENT = 'Logical type of the attribute value.',
    ontology_property.is_required AS IS_REQUIRED
      WITH SYNONYMS = ('required', 'mandatory', 'must be present')
      COMMENT = 'Whether the attribute is required.',
    ontology_permission.permission_id AS PERMISSION_ID
      WITH SYNONYMS = ('permission id')
      COMMENT = 'Governance descriptor id.',
    ontology_permission.role_name AS ROLE_NAME
      WITH SYNONYMS = ('role', 'user role', 'who')
      COMMENT = 'The role the descriptor concerns.',
    ontology_permission.perm_class_key AS CLASS_KEY
      WITH SYNONYMS = ('class', 'entity type', 'applies to')
      COMMENT = 'The class the access rule applies to.',
    ontology_permission.access_level AS ACCESS_LEVEL
      WITH SYNONYMS = ('access', 'permission level', 'can they read or write')
      COMMENT = 'Intended access level (READ/WRITE/NONE).',
    ontology_permission.perm_definition AS DEFINITION
      WITH SYNONYMS = ('reason', 'description')
      COMMENT = 'Why the governance intent exists.',
    ontology_rule.rule_id AS RULE_ID
      WITH SYNONYMS = ('rule id')
      COMMENT = 'Rule identifier.',
    ontology_rule.rule_type AS RULE_TYPE
      WITH SYNONYMS = ('rule category', 'kind of rule', 'type of rule')
      COMMENT = 'TRANSITIVE_OWNERSHIP, UBO_THRESHOLD, CYCLE_DETECTION, INVERSE.',
    ontology_rule.rule_relation_key AS RELATION_KEY
      WITH SYNONYMS = ('relationship', 'acts on')
      COMMENT = 'The relationship the rule acts on.',
    ontology_rule.is_active AS IS_ACTIVE
      WITH SYNONYMS = ('active', 'enabled', 'turned on')
      COMMENT = 'Whether the rule is active.',
    ontology_rule.ubo_threshold_pct AS PARAMS:threshold_pct::number
      WITH SYNONYMS = ('threshold', 'ubo threshold', 'beneficial ownership threshold', 'regulatory percentage')
      COMMENT = 'UBO threshold percent (25) from rule params.',
    ontology_rule.rule_definition AS DEFINITION
      WITH SYNONYMS = ('meaning', 'description')
      COMMENT = 'What the rule does and produces.'
  )
  METRICS (
    ontology_class.class_count AS COUNT(ontology_class.CLASS_KEY)
      WITH SYNONYMS = ('number of classes', 'how many types')
      COMMENT = 'Count of ontology classes.',
    ontology_relation.relation_count AS COUNT(ontology_relation.RELATION_KEY)
      WITH SYNONYMS = ('number of relationships', 'how many relations')
      COMMENT = 'Count of relationship definitions.',
    ontology_property.property_count AS COUNT(ontology_property.PROPERTY_KEY)
      WITH SYNONYMS = ('number of attributes', 'how many properties')
      COMMENT = 'Count of declared attributes.',
    ontology_permission.permission_count AS COUNT(ontology_permission.PERMISSION_ID)
      WITH SYNONYMS = ('number of rules', 'how many permissions')
      COMMENT = 'Count of governance descriptors.',
    ontology_rule.rule_count AS COUNT(ontology_rule.RULE_ID)
      WITH SYNONYMS = ('number of rules', 'how many rules')
      COMMENT = 'Count of inference rules.'
  )
  COMMENT = 'Governance semantic view: the ontology (T-Box) as queryable metadata.';


/* ============================================================================
   6.4  SMOKE TESTS  (commented — run after creating the views)
   ----------------------------------------------------------------------------
   -- VERIFY: exact SEMANTIC_VIEW(...) query grammar against the docs:
   --   https://docs.snowflake.com/en/sql-reference/sql/select (SEMANTIC_VIEW)
   ============================================================================ */

-- (1) List the created semantic views.
-- SHOW SEMANTIC VIEWS IN SCHEMA ONTOLOGY_POC.L4_SEMANTIC;

-- (2) KG view: count entities by type (metric + dimension).
-- SELECT * FROM SEMANTIC_VIEW(
--   ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_KG
--     DIMENSIONS kg_node.node_type
--     METRICS    kg_node.node_count
-- );

-- (3) GOVERNANCE view: which classes are abstract (anchor).
-- SELECT * FROM SEMANTIC_VIEW(
--   ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_GOVERNANCE
--     DIMENSIONS ontology_class.class_key, ontology_class.label, ontology_class.is_abstract
-- ) WHERE is_abstract = TRUE;

-- (4) ONTOLOGY view anchor — 29.0 for PERSON_0012 -> CORP_0029.
--     -- VERIFY: whether a FACT can be projected directly in SEMANTIC_VIEW(...)
--     --         or must be aggregated via a METRIC. The deterministic base-table
--     --         check below always returns 29.0 regardless of that grammar:
-- SELECT EFFECTIVE_PCT
-- FROM   ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
-- WHERE  OWNER_ID = 'PERSON_0012' AND TARGET_ID = 'CORP_0029';   -- expect 29.0

-- (5) ONTOLOGY view anchor — beneficial owners of CORP_0003 (includes PERSON_0001 @ 32.4).
-- SELECT DST_ID AS ubo_person_id, EFFECTIVE_PCT
-- FROM   ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE
-- WHERE  EDGE_TYPE = 'HAS_UBO' AND SRC_ID = 'CORP_0003'
-- ORDER  BY EFFECTIVE_PCT DESC;


/* ============================================================================
   WHAT RAN (summary)
   - Semantic view: SEMANTIC_VIEW_KG          (KG_NODE, KG_EDGE, VW_ONT_RELATIONSHIP)
   - Semantic view: SEMANTIC_VIEW_ONTOLOGY    (VW_ONT_PARTY, OWNERSHIP_CLOSURE, INFERRED_EDGE)
   - Semantic view: SEMANTIC_VIEW_GOVERNANCE  (the five ONT_* tables)
   NEXT: 07_create_agent.sql wires these three views to a Cortex Agent.
   ============================================================================ */
