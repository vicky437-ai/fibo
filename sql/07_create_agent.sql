/* ============================================================================
   07_create_agent.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
   Phase        : 7 (Part B) — Cortex Agent that routes across the three
                  semantic views built in 06_semantic_views.sql.
   Purpose      : Create ONTOLOGY_POC.L5_AGENT.FIBO_OWNERSHIP_AGENT — a
                  beneficial-ownership / counterparty-risk assistant that routes
                  NL questions to the right Analyst tool (ontology / kg /
                  governance).
   Dependencies : 06_semantic_views.sql (the three SEMANTIC_VIEW_* objects).
   Execution    : Run via CoCo against `ssis_poc`. Idempotent (CREATE OR REPLACE).
   Guardrails   : GA. Analyst-only (GraphRAG/Cortex Search DEFERRED — placeholder
                  left commented so it can be added later without rework).

   -- VERIFY: CREATE AGENT is a newer object; confirm grammar against docs:
   --   https://docs.snowflake.com/en/sql-reference/sql/create-agent
   --   https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-manage
   -- The agent-spec YAML keys below (models.orchestration, instructions.*,
   --   tools[].tool_spec, tool_resources.<name>.semantic_view /
   --   execution_environment) match the fetched spec; anything uncertain is
   --   flagged inline.
   ============================================================================ */

USE ROLE      ONTOLOGY_POC_ROLE;
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.L5_AGENT;


CREATE OR REPLACE AGENT ONTOLOGY_POC.L5_AGENT.FIBO_OWNERSHIP_AGENT
  COMMENT = 'FS beneficial-ownership & counterparty-risk assistant over a FIBO-aligned ontology on Snowflake.'
  -- -- VERIFY: PROFILE JSON key names (display_name / avatar) against the docs.
  PROFILE = '{ "display_name": "Beneficial Ownership Assistant" }'
  FROM SPECIFICATION $$
models:
  # -- VERIFY: `claude-4-sonnet` is the canonical spec example; if this account
  # -- supports it, `auto` may be substituted for portable model routing.
  orchestration: claude-4-sonnet

orchestration:
  budget:
    seconds: 60
    tokens: 16000

instructions:
  system: >-
    You are a financial-services assistant for beneficial-ownership and
    counterparty-risk analysis over a FIBO-aligned knowledge graph on Snowflake.
    The graph holds companies, funds, trusts, banks, natural persons, financial
    instruments and events, plus ownership, control, guarantee, counterparty,
    issuance and corporate-parent relationships. Ultimate beneficial owners
    (HAS_UBO, >= 25% effective ownership) are INFERRED, not raw. Answer precisely
    and never invent entities or numbers; if a question is ambiguous, ask which
    entity id is meant.

  orchestration: >-
    Route by intent to exactly one Analyst tool:
    (1) Use AnalystOntology for EFFECTIVE / ULTIMATE / LOOK-THROUGH / BENEFICIAL-
    OWNER / UBO / "who really controls" / "indirect ownership" / sum-over-paths
    questions — anything requiring the ownership closure or inferred UBO.
    (2) Use AnalystKG for DIRECT / single-hop questions — "who directly owns X",
    "list all banks", "which entities issued bonds", direct shareholders, the
    percentage on one edge.
    (3) Use AnalystGovernance for questions ABOUT THE MODEL — which classes are
    abstract, which relationships are transitive or inferred, what inference
    rules or access rules exist, the UBO threshold.
    Prefer AnalystOntology whenever "effective", "ultimate", "beneficial", or
    "really controls" appears; prefer AnalystKG for "directly".

  response: >-
    Be concise. State the numeric result and name the entities (not just ids).
    Always clarify whether a percentage is EFFECTIVE (look-through, summed across
    ownership paths) or a single DIRECT stake. When listing beneficial owners,
    show the effective percentage and note the 25% threshold.

  sample_questions:
    - question: Who are the beneficial owners of CORP_0003?
    - question: What is PERSON_0012's effective ownership of CORP_0029?
    - question: What is PERSON_0010's effective ownership of CORP_0023?
    - question: Who are the direct shareholders of CORP_0003?
    - question: Which relationships in the ontology are transitive?

tools:
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: AnalystOntology
      description: >-
        Effective (look-through) ownership, ultimate beneficial owners (UBO,
        >= 25%), and polymorphic party questions. Backed by the ownership
        closure and inferred UBO. Use for "effective", "ultimate", "beneficial
        owner", "who really controls".
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: AnalystKG
      description: >-
        Direct, single-hop, concrete questions: direct shareholders, list
        entities by type, issuance, the percentage on a single OWNS edge.
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: AnalystGovernance
      description: >-
        Questions about the ontology model itself: abstract classes, transitive
        or inferred relationships, inference/access rules, the UBO threshold.
  # ---------------------------------------------------------------------------
  # PLACEHOLDER — future GraphRAG / Cortex Search tool (Phase 6, DEFERRED).
  # Enable later by (a) creating a CORTEX SEARCH SERVICE over entity/edge text,
  # (b) uncommenting this tool_spec, and (c) adding its tool_resources entry
  # below. No restructuring of the agent is required to add it.
  # - tool_spec:
  #     type: cortex_search
  #     name: GraphSearch
  #     description: >-
  #       Free-text / semantic search over entity names, descriptions and
  #       relationship narratives (GraphRAG). Use when the question names an
  #       entity by description rather than by id.
  # ---------------------------------------------------------------------------

tool_resources:
  # Each Analyst tool -> its semantic VIEW from 06_semantic_views.sql.
  # -- VERIFY: resource key `semantic_view` and the execution_environment shape
  # -- (type/warehouse/query_timeout) against the current docs.
  AnalystOntology:
    semantic_view: ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_ONTOLOGY
    execution_environment:
      type: warehouse
      warehouse: ONTOLOGY_POC_WH
      query_timeout: 60
  AnalystKG:
    semantic_view: ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_KG
    execution_environment:
      type: warehouse
      warehouse: ONTOLOGY_POC_WH
      query_timeout: 60
  AnalystGovernance:
    semantic_view: ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_VIEW_GOVERNANCE
    execution_environment:
      type: warehouse
      warehouse: ONTOLOGY_POC_WH
      query_timeout: 60
  # GraphSearch:
  #   cortex_search_service: ONTOLOGY_POC.L5_AGENT.<SEARCH_SERVICE_NAME>   -- future
$$;


/* ============================================================================
   POST-CREATE VERIFICATION + PLAYGROUND TEST  (commented)
   ============================================================================ */

-- Inspect the agent definition / tools.
-- DESCRIBE AGENT ONTOLOGY_POC.L5_AGENT.FIBO_OWNERSHIP_AGENT;
-- SHOW AGENTS IN SCHEMA ONTOLOGY_POC.L5_AGENT;

-- Test in the Snowsight Agent playground:
--   Snowsight > AI & ML > Agents > FIBO_OWNERSHIP_AGENT > Open in playground.
--   Try the sample questions; confirm routing:
--     "What is PERSON_0012's effective ownership of CORP_0029?"  -> AnalystOntology -> 29.0
--     "Who are the direct shareholders of CORP_0003?"            -> AnalystKG
--     "Which relationships are transitive?"                      -> AnalystGovernance
--   -- VERIFY: agents generate SQL directly (Apr 2026+); responses carry
--   --         `system_execute_sql` blocks. The Streamlit app parses for those,
--   --         with a fallback to `cortex_analyst_text_to_sql` for older behavior.


/* ============================================================================
   WHAT RAN (summary)
   - Agent: ONTOLOGY_POC.L5_AGENT.FIBO_OWNERSHIP_AGENT
   - Tools: AnalystOntology (star), AnalystKG, AnalystGovernance
   - GraphRAG/Cortex Search tool: PLACEHOLDER left commented (deferred).
   NEXT: streamlit_ownership_app.py + 08_deploy_streamlit.sql (the demo UI).
   ============================================================================ */
