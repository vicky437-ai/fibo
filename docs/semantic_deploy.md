# 05_semantic_deploy.md — Staging the Cortex Analyst Semantic Models

Runbook for putting the three Phase-5 semantic models in front of Cortex Analyst
on trial **`ssis_poc`**, database **`ONTOLOGY_POC`**. Claude Code CLI only
generated the YAML — everything below runs via **CoCo / Snowsight**.

> **Spec-conformance pass applied.** The three YAMLs were corrected to the
> current Cortex Analyst semantic-model spec:
> - Numeric columns use **`facts:`** (row-level) and **`metrics:`** (aggregation
>   written into `expr`, e.g. `COUNT(NODE_ID)`); the old `measures:` /
>   `default_aggregation:` form was removed.
> - Every verified query uses the spec field **`expr:`** (not `sql:`); the
>   flagship query in each model carries `use_as_onboarding_question: true`.
> - **No VARIANT/OBJECT/ARRAY** data types — `PROPS`/`PARAMS` are never exposed
>   raw, only as cast scalars (`PROPS:pct::number`, `PARAMS:threshold_pct::number`).
> - `relationships:`, `verified_queries:`, and `filters:` are confirmed real spec
>   keys (their earlier `# VERIFY:` uncertainty flags were dropped).
>
> Still confirm against the docs — the staged-YAML-vs-semantic-view **choice**:
> - Semantic model spec:
>   https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-analyst/semantic-model-spec
> - Cortex Analyst overview / getting started:
>   https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-analyst

## The three models

| File                        | Model name                      | Base objects (schema)                                   | Serves |
|-----------------------------|---------------------------------|---------------------------------------------------------|--------|
| `semantic_kg.yaml`          | `knowledge_graph`               | `L1_PHYSICAL.KG_NODE`, `KG_EDGE`, `L3_VIEWS.VW_ONT_RELATIONSHIP` | Concrete, direct, single-hop questions |
| `semantic_ontology.yaml`    | `ontology_effective_ownership`  | `L3_VIEWS.VW_ONT_PARTY`, `OWNERSHIP_CLOSURE`, `INFERRED_EDGE`    | Effective ownership + UBO (the star) |
| `semantic_governance.yaml`  | `ontology_governance`           | `L2_METADATA.ONT_CLASS`/`ONT_RELATION_DEF`/`ONT_PROPERTY`/`ONT_PERMISSION`/`ONT_RULE` | Ontology introspection / governance |

## Option A — staged YAML files (classic Cortex Analyst input)

1. Create an internal stage in the semantic schema (once):

   ```sql
   CREATE STAGE IF NOT EXISTS ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_MODELS
     DIRECTORY = (ENABLE = TRUE)
     COMMENT = 'Staged Cortex Analyst semantic-model YAML files (Phase 5).';
   ```

2. Upload the three YAMLs to that stage. Either:
   - **Snowsight**: Data » Databases » `ONTOLOGY_POC` » `L4_SEMANTIC` » Stages »
     `SEMANTIC_MODELS` » **+ Files**, or
   - **SnowSQL / CLI `PUT`** from the machine that has the files:

     ```sql
     PUT file:///Users/squadron/Projects/FIBO/semantic_kg.yaml
       @ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_MODELS AUTO_COMPRESS=FALSE OVERWRITE=TRUE;
     PUT file:///Users/squadron/Projects/FIBO/semantic_ontology.yaml
       @ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_MODELS AUTO_COMPRESS=FALSE OVERWRITE=TRUE;
     PUT file:///Users/squadron/Projects/FIBO/semantic_governance.yaml
       @ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_MODELS AUTO_COMPRESS=FALSE OVERWRITE=TRUE;
     ```
     (`AUTO_COMPRESS=FALSE` keeps them readable/selectable as `.yaml`.)

3. Confirm they landed:

   ```sql
   LIST @ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_MODELS;
   ```

4. Point Cortex Analyst at a model by its stage path
   (`@ONTOLOGY_POC.L4_SEMANTIC.SEMANTIC_MODELS/semantic_ontology.yaml`) — in
   Snowsight's Cortex Analyst UI, or via the Analyst REST API `semantic_model_file`
   parameter, or (Phase 6) as a tool on the Cortex Agent.

## Option B — semantic views (newer object form)

Snowflake also supports **`CREATE SEMANTIC VIEW`** as a first-class object.
`# VERIFY:` whether your account/region supports it and whether Analyst should
reference a semantic view instead of staged YAML — see the docs above. If you go
this route, translate each YAML into a `CREATE SEMANTIC VIEW` in `L4_SEMANTIC`
(same base tables, dimensions, metrics). Keep the YAMLs as the source of truth.

## Grants

The querying role needs `USAGE` on `ONTOLOGY_POC`, `L4_SEMANTIC`, and the
underlying schemas (`L1_PHYSICAL`, `L2_METADATA`, `L3_VIEWS`), plus `SELECT` on
the referenced tables/views, and `READ` on the stage. `ONTOLOGY_POC_ROLE` already
holds schema `USAGE` from `00_setup.sql`; add `SELECT`/stage `READ` as needed.

## Smoke-test the models (after staging)

Ask each model a verified-query question and confirm the known answer:

- `knowledge_graph`: "Who are the direct shareholders of CORP_0003?"
- `ontology_effective_ownership`: "What is PERSON_0012's effective ownership of
  CORP_0029?" → **29.0** ; "Who are the beneficial owners of CORP_0003?" →
  includes **PERSON_0001 at 32.4%**.
- `ontology_governance`: "Which classes are abstract?" → THING, PARTY,
  LEGAL_ENTITY, FINANCIAL_INSTRUMENT, EVENT.

These mirror the `verified_queries` embedded in each YAML.
