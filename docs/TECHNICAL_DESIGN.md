# Technical Design Document
## Ontology on Snowflake — Beneficial Ownership & Counterparty Risk

**Status:** Working proof-of-concept on a Snowflake trial account. Demo scale, synthetic data.
**Audience:** Technical evaluators (data platform, financial-crime technology, solution architecture).
**Scope of this document:** the design as implemented in the repository, with a clearly separated
current-state / limitations / roadmap section. Every present-tense capability in this document is traced
to a specific repository file in the [Self-Review](#self-review) at the end.

> **Reading note on honesty.** This document distinguishes three states throughout: **verified** (built
> and confirmed by execution against the trial), **built but not independently re-verified** (marked
> `[VERIFY WITH AUTHOR]`), and **roadmap** (designed, not built). The [Current State, Limitations &
> Roadmap](#8-current-state-limitations--roadmap) section is the authoritative summary of these states.

---

## 1. Executive Summary

This system implements an **ontology and knowledge graph natively on Snowflake** — no external graph
database, no separate compute engine — to answer a class of question that a conventional star schema
cannot express without bespoke procedural code: **look-through (effective) beneficial ownership**.

Given a corporate ownership graph in which stakes are held through layers of intermediate entities, the
system computes, for any owner/target pair, the **effective ownership percentage** — the product of
stakes along each ownership path, summed across all distinct paths — and infers **Ultimate Beneficial
Owners (UBOs)** at a configurable regulatory threshold (seeded at 25%). It does this with recursive SQL
over a universal node/edge model, materialises the result into a closure table, and exposes the model to
natural-language questioning through Cortex Analyst semantic views and a Cortex Agent.

The architectural thesis is a clean separation of three concerns:

- **Facts are stored once** — a single physical node table (`KG_NODE`) and edge table (`KG_EDGE`).
- **Meaning is defined as metadata** — a FIBO-aligned class hierarchy and relationship definitions in
  dedicated `ONT_*` tables (the "T-Box").
- **Abstraction is generated dynamically** — polymorphic views and inference derived from the metadata,
  so the physical model stays stable while business semantics evolve.

**What is demonstrated vs. roadmap.** The ownership engine (physical model, ontology metadata,
polymorphic views, the effective-ownership closure, UBO inference, cycle detection, and the temporal
as-of function) is **built and verified by execution** against the trial. Three semantic views are
created, and a Cortex Agent answers questions correctly with intent-based routing in the
Snowsight/CoWork **agent playground**. GraphRAG on Cortex Search and graph analytics (centrality,
community detection) on Snowpark Container Services are **roadmap**, not built. The dataset is
**synthetic and demo-scale** (~750 entities, ~520 relationships); performance at production volume is a
design consideration, not a measured result.

---

## 2. Problem Statement

**Beneficial ownership** asks: *who are the natural persons who ultimately own or control a legal
entity?* This matters for anti-money-laundering (AML), know-your-customer (KYC), sanctions screening,
and counterparty-risk work. It is hard for two structural reasons that ordinary relational modelling
handles poorly:

1. **Ownership hides through layers.** A person rarely holds a company directly; they hold a holding
   company that holds another that holds the operating company. The *direct* register shows only the
   immediate shareholder (often itself a company). The person of interest is several hops away.

2. **The answer is a graph computation, not a join.** Determining the effective stake requires:
   - **Multiplying down each chain** — a 60% stake in a company that holds 60% of another that holds 90%
     of a third yields **0.60 × 0.60 × 0.90 = 32.4%** effective ownership, three tiers down.
   - **Summing across chains** — when the same person reaches a target through more than one path, the
     path stakes **add**. Two paths worth 14% and 15% are each *below* a 25% threshold, but together they
     reach **29%** and cross it. This owner is precisely the one a naïve single-path query misses.

A conventional star schema can store the edges, but expressing multiply-down-and-sum-across traversal
requires recursion and path bookkeeping that the dimensional model does not natively provide.

**The regulatory threshold.** Ownership-transparency regimes commonly use a **25% beneficial-ownership
threshold** to define a reportable beneficial owner. The system stores this threshold as configurable
metadata (see [§5](#5-the-ownership-engine-the-core)) rather than hard-coding it.

> `[VERIFY WITH AUTHOR]` — Before citing a *specific* statute or standard in customer-facing use (e.g.
> US Corporate Transparency Act, EU AML Directives, FATF Recommendations 24/25), confirm the exact
> citation and applicable threshold with the author. This document deliberately states only the general
> "25% threshold common across AML/KYC regimes," which the code implements.

---

## 3. Architecture Overview

The system is organised into six Snowflake schemas inside a single database, **`ONTOLOGY_POC`**,
following a five-layer ontology pattern plus an application schema. See the repository architecture
diagram, `docs/architecture.svg`.

| Layer | Schema | Role | Real objects |
|------|--------|------|--------------|
| **L1 — Physical** | `L1_PHYSICAL` | Instance storage (the A-Box): facts only | `KG_NODE`, `KG_EDGE` |
| **L2 — Ontology metadata** | `L2_METADATA` | Meaning (the T-Box): classes, relations, rules | `ONT_CLASS`, `ONT_RELATION_DEF`, `ONT_PROPERTY`, `ONT_PERMISSION`, `ONT_RULE` |
| **L3 — Generated views + inference** | `L3_VIEWS` | Polymorphic views, closure, inference, temporal | `VW_ONT_*` views, `OWNERSHIP_CLOSURE`, `INFERRED_EDGE`, `SP_GENERATE_ONTOLOGY_VIEWS`, `SP_RUN_UBO_INFERENCE`, `SP_DETECT_OWNERSHIP_CYCLES`, `FN_OWNERSHIP_CLOSURE_AS_OF` |
| **L4 — Semantic views** | `L4_SEMANTIC` | Business-friendly models for Cortex Analyst | `SEMANTIC_VIEW_KG`, `SEMANTIC_VIEW_ONTOLOGY`, `SEMANTIC_VIEW_GOVERNANCE` |
| **L5 — Agent** | `L5_AGENT` | Natural-language routing across the views | `FIBO_OWNERSHIP_AGENT` |
| **App** | `APP` | Demo UI | `OWNERSHIP_DEMO` (Streamlit), `STREAMLIT_STAGE` |

Supporting infrastructure (schema `L1_PHYSICAL`… created in `00_setup.sql`): a cost-controlled warehouse
**`ONTOLOGY_POC_WH`** (XSMALL, auto-suspend 60s, initially suspended) and an operational role
**`ONTOLOGY_POC_ROLE`**.

**Design principle across the layers:** facts stored once (L1) → meaning defined as metadata (L2) →
abstraction generated dynamically (L3–L4) → natural language on top (L5). Adding a new entity subtype is
an `INSERT` into `ONT_CLASS` plus a view regeneration — no change to the physical tables.

---

## 4. Data Model

### 4.1 Physical instance tables (L1)

The entire graph is stored in two universal tables. There are **no per-type tables** — type is a column,
attributes live in a `VARIANT`.

**`ONTOLOGY_POC.L1_PHYSICAL.KG_NODE`** — one row per real-world entity instance:

| Column | Type | Notes |
|--------|------|-------|
| `NODE_ID` | `STRING NOT NULL` | Primary key (informational; see §4.4) |
| `NODE_TYPE` | `STRING NOT NULL` | Concrete instance type (enumeration below) |
| `NAME` | `STRING` | Human-readable name (nullable) |
| `PROPS` | `VARIANT` | Per-type attributes as JSON (schema-on-read) |
| `TS_INGESTED` | `TIMESTAMP_NTZ` | Defaults to `CURRENT_TIMESTAMP()` |

Clustered by `NODE_TYPE`. Table comment records that this is the instance layer, not an RDF/OWL triple
store.

**`ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE`** — one row per directed relationship instance:

| Column | Type | Notes |
|--------|------|-------|
| `EDGE_ID` | `STRING NOT NULL` | Primary key (informational) |
| `SRC_ID` | `STRING NOT NULL` | "From" entity → `KG_NODE.NODE_ID` |
| `DST_ID` | `STRING NOT NULL` | "To" entity → `KG_NODE.NODE_ID` |
| `EDGE_TYPE` | `STRING NOT NULL` | Relationship type (enumeration below) |
| `PROPS` | `VARIANT` | Per-type attributes; for `OWNS`, carries numeric `PROPS:pct` |
| `EFFECTIVE_START` | `DATE` | Validity start (inclusive), nullable |
| `EFFECTIVE_END` | `DATE` | Validity end (exclusive); `NULL` = still valid |
| `TS_INGESTED` | `TIMESTAMP_NTZ` | Defaults to `CURRENT_TIMESTAMP()` |

Clustered by `EDGE_TYPE`. Temporal validity is carried inline so ownership as-of a date can be
reconstructed.

### 4.2 Type enumerations (must match L2 keys)

**Concrete `NODE_TYPE` values (12):**
`CORPORATION`, `FUND`, `TRUST`, `BANK`, `NATURAL_PERSON`, `EQUITY`, `BOND`, `DERIVATIVE`, `LOAN`,
`TRANSACTION`, `OWNERSHIP_CHANGE`, `DEFAULT_EVENT`.

**`EDGE_TYPE` values (7):**
`OWNS` (carries `pct`), `CONTROLS`, `GUARANTOR_OF`, `COUNTERPARTY_TO`, `ISSUED_BY`, `PARENT_OF`, and the
**inferred** `HAS_UBO` (derived in L3, never raw-loaded).

### 4.3 The `PROPS` VARIANT pattern

Per-type attributes are stored as JSON in `PROPS` rather than as typed columns, keeping L1 stable as new
attributes appear. Examples the generator populates: `CORPORATION`/`BANK` → `jurisdiction`, `lei`,
`incorporation_date`; `NATURAL_PERSON` → `nationality`, `dob`; `FUND` → `aum`; `BOND` → `coupon_rate`,
`maturity_date`; `DERIVATIVE` → `notional`; and, load-bearing, `OWNS` edges → `pct` (numeric percentage).
The declared attribute keys are catalogued in `ONT_PROPERTY` (L2). JSON payload keys are lower/snake
(a distinct namespace from the UPPER_SNAKE type keys).

### 4.4 Constraint semantics

Snowflake does **not** enforce `PRIMARY KEY` or `FOREIGN KEY` constraints; they are informational
(RELY) metadata. `NODE_ID` uniqueness and `SRC_ID`/`DST_ID` referential integrity are guaranteed by the
load logic, with orphan-edge and duplicate detection provided as smoke tests. This is a deliberate,
documented design point, not an oversight.

### 4.5 FIBO-aligned class hierarchy (L2 `ONT_CLASS`)

The ontology's class hierarchy is seeded as **17 configuration rows** in
`ONTOLOGY_POC.L2_METADATA.ONT_CLASS` (5 abstract, 12 concrete). Concrete `CLASS_KEY` values equal the
L1 `NODE_TYPE` strings — this is the **join contract** that lets L3 views map metadata to instances.

```
THING (abstract, root)
├── PARTY (abstract)
│   ├── LEGAL_ENTITY (abstract) → CORPORATION, FUND, TRUST, BANK   (concrete)
│   └── NATURAL_PERSON                                             (concrete)
├── FINANCIAL_INSTRUMENT (abstract) → EQUITY, BOND, DERIVATIVE, LOAN   (concrete)
└── EVENT (abstract) → TRANSACTION, OWNERSHIP_CHANGE, DEFAULT_EVENT     (concrete)
```

`ONT_CLASS` columns: `CLASS_KEY`, `LABEL`, `PARENT_KEY` (logical self-reference), `IS_ABSTRACT`,
`DEFINITION`, `FIBO_REF` (informational alignment label, not a resolvable IRI), `SORT_ORDER`.

Relationship semantics live in `ONT_RELATION_DEF` (7 rows): each edge type's domain/range
(`SRC_CLASS_KEY`, `DST_CLASS_KEY`), `IS_TRANSITIVE` (true for `OWNS`, `CONTROLS`, `PARENT_OF`),
`IS_INFERRED` (true for `HAS_UBO`), and `INVERSE_OF` (e.g. `COUNTERPARTY_TO` is symmetric). "FIBO-aligned"
means the vocabulary and recognisable structures borrow FIBO patterns; this is **not** a certified FIBO
implementation and does not store the FIBO OWL document as triples.

---

## 5. The Ownership Engine (the Core)

This is the section expert readers will scrutinise; it is written to match the actual SQL in
`05_effective_ownership.sql`.

### 5.1 What "effective ownership" means, precisely

For an owner *o* and a target *t*:

> **Effective ownership(o, t) = Σ over all simple paths p from o to t of ( Π over each `OWNS` edge e in p of `pct(e) / 100` ) × 100**

- **Multiply along each path** (a 60% → 60% → 90% chain contributes 0.324).
- **Sum across distinct paths** (two paths of 0.20 each contribute 0.40 = 40%).
- **Simple paths only** — a node may not repeat within a path, which is also the cycle guard.
- Only **`OWNS`** edges participate. `PARENT_OF` (structural corporate-group hierarchy, no percentage) is
  **excluded entirely** from ownership math — it is a separate concern and never blended in.

### 5.2 The recursive closure

`ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE` is a **materialised table** built by a recursive CTE
(`CREATE OR REPLACE TABLE … AS WITH RECURSIVE …`). Structure:

- **Anchor:** each currently-valid direct `OWNS` edge, at depth 1, with `PATH_FRACTION = pct/100` and a
  path array `ARRAY_CONSTRUCT(SRC_ID, DST_ID)`.
- **Recursive step:** extend by one `OWNS` hop, **multiply** the running fraction by the next
  `pct/100`, append the new node to the path array, increment depth. Guards:
  `NOT ARRAY_CONTAINS(e.DST_ID::VARIANT, path)` (simple-path / cycle safety) **and** `DEPTH < 20`
  (max-depth cap, sourced conceptually from the cycle-detection rule).
- **Aggregate:** `GROUP BY OWNER_ID, TARGET_ID`, `EFFECTIVE_PCT = ROUND(SUM(PATH_FRACTION) * 100, 4)`,
  plus `PATH_COUNT = COUNT(*)` and `MAX_DEPTH_REACHED = MAX(DEPTH)`.

"Currently valid" for the base closure means an edge whose `EFFECTIVE_END IS NULL OR EFFECTIVE_END >
CURRENT_DATE()`.

Result columns: `OWNER_ID`, `TARGET_ID`, `EFFECTIVE_PCT NUMBER(10,4)`, `PATH_COUNT`,
`MAX_DEPTH_REACHED`, `COMPUTED_AT`.

**Worked examples from the actual dataset:**

- **Chain:** `PERSON_0001 → … → CORP_0003` over 3 levels = 60% × 60% × 90% = **32.4%** (verified).
- **Diamond (sum-across-paths):** `PERSON_0012 → CORP_0029` via two paths of 14% and 15% = **29.0%**
  (verified) — each single path is below 25%, the sum crosses it.
- **Diamond:** `PERSON_0010 → CORP_0023` via two 20% paths = **40.0%** (verified).

### 5.3 Cycle safety

Circular ownership (A→B→C→A) is common in real corporate structures and, if unguarded, would loop the
recursion or inflate stakes. Two mechanisms handle it:

1. In the closure, the `ARRAY_CONTAINS` path-membership check enforces simple paths, so a cycle is never
   traversed a second time and never inflates a percentage.
2. A dedicated procedure, `SP_DETECT_OWNERSHIP_CYCLES()`, returns the detected rings as
   `TABLE(CYCLE_RING ARRAY, CYCLE_LENGTH NUMBER)` via a recursive search that flags when a node revisits
   its start, bounded by `ARRAY_SIZE(path) < 20`. The dataset seeds three deliberate cycles
   (`CORP_0030→31→32→30`, `CORP_0033→34→33`, `CORP_0035→36→37→35`) as detection targets.

### 5.4 UBO inference at the threshold

`SP_RUN_UBO_INFERENCE()` reads the threshold from metadata —
`ONT_RULE.PARAMS:threshold_pct` for `RULE_ID = 'RULE_UBO_THRESHOLD'` (seeded value **25**) — then writes
one `HAS_UBO` row per qualifying pair into `ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE`, where:

- the source is a `NATURAL_PERSON`,
- the target is a legal entity (`CORPORATION`/`FUND`/`TRUST`/`BANK`),
- and `EFFECTIVE_PCT >= threshold`.

Direction convention: in `INFERRED_EDGE`, `SRC_ID` is the **entity that has the UBO** and `DST_ID` is the
**natural person who is the UBO**; each row also records `EFFECTIVE_PCT`, `PATH_COUNT`, `PROVENANCE`, and
`COMPUTED_AT`. Inferred edges are stored in **L3 (derived)**, never written back into **L1 (raw facts)** —
this preserves the "facts stored once" principle. The procedure is idempotent (truncates before
re-writing).

### 5.5 Temporal as-of ownership

`FN_OWNERSHIP_CLOSURE_AS_OF(AS_OF_DATE DATE)` is a table function that recomputes the closure for edges
valid at a supplied date, adding `EFFECTIVE_START <= AS_OF_DATE AND (EFFECTIVE_END IS NULL OR
EFFECTIVE_END > AS_OF_DATE)` to both the anchor and recursive steps. It answers "who effectively owned X
as of date D." **This function is verified working.**

> **Usage requirement (verified):** the argument must be an explicit `DATE`. Call it as
> `FN_OWNERSHIP_CLOSURE_AS_OF('2024-06-30'::DATE)` or `FN_OWNERSHIP_CLOSURE_AS_OF(CURRENT_DATE())`. A bare
> string literal fails — Snowflake will not implicitly cast a `VARCHAR` to `DATE` for a table-function
> argument.

---

## 6. Semantic & Agent Layer

### 6.1 Three semantic views (L4)

Because no single semantic model serves all question shapes well, the model is split three ways. Each is
a `CREATE SEMANTIC VIEW` object in `L4_SEMANTIC` whose logical tables, dimensions, facts, metrics and
relationships map to the real L1/L2/L3 objects.

| Semantic view | Serves | Backed by |
|---------------|--------|-----------|
| `SEMANTIC_VIEW_KG` | Direct, single-hop, list-by-type, issuance questions | `KG_NODE`, `KG_EDGE`, `VW_ONT_RELATIONSHIP` |
| `SEMANTIC_VIEW_ONTOLOGY` *(the star)* | Effective ownership, ultimate/beneficial owner, polymorphic party | `VW_ONT_PARTY`, `OWNERSHIP_CLOSURE`, `INFERRED_EDGE` |
| `SEMANTIC_VIEW_GOVERNANCE` | Introspection of the ontology itself (abstract classes, transitive relations, rules, the threshold) | the five `ONT_*` tables |

`SEMANTIC_VIEW_ONTOLOGY` carries the relationships that resolve owner/target/UBO ids back to party
**names** via `VW_ONT_PARTY`. All numeric payloads are cast to scalars (no raw `VARIANT` exposed).

### 6.2 Cortex Agent and intent routing (L5)

`ONTOLOGY_POC.L5_AGENT.FIBO_OWNERSHIP_AGENT` is created `FROM SPECIFICATION` with three
`cortex_analyst_text_to_sql` tools, each wired to one semantic view via `tool_resources … semantic_view:`
and the `ONTOLOGY_POC_WH` warehouse:

- **AnalystOntology** → `SEMANTIC_VIEW_ONTOLOGY` — effective/ultimate/beneficial-owner questions.
- **AnalystKG** → `SEMANTIC_VIEW_KG` — direct/single-hop/list questions.
- **AnalystGovernance** → `SEMANTIC_VIEW_GOVERNANCE` — model-introspection questions.

The agent's orchestration instructions route by intent (e.g. "effective/ultimate/beneficial/really
controls" → AnalystOntology; "directly owns/list/issued" → AnalystKG; "which classes/relations/rules" →
AnalystGovernance) and include hand-verified sample questions. A commented `cortex_search` tool
placeholder is present for the roadmap GraphRAG capability, so it can be added without restructuring.

**Verification status of the agent.** The agent is **verified working in the Snowsight/CoWork agent
playground** — correct intent routing and correct answers were confirmed there (including the 29.0% and
32.4% cases). The orchestration model is set to `claude-4-sonnet`.

### 6.3 Streamlit demo application (APP)

`ONTOLOGY_POC.APP.OWNERSHIP_DEMO` runs `streamlit_ownership_app.py` inside Streamlit-in-Snowflake
(`get_active_session()`, no external credentials, state only in `st.session_state`). It has three tabs:

- **Ownership explorer** *(the demonstrated surface)* — deterministic **direct L3 SQL** for a chosen
  entity id: its direct owners (`KG_EDGE` `OWNS`), effective owners (`OWNERSHIP_CLOSURE`), and UBOs
  (`INFERRED_EDGE`), side by side. This always works and does not depend on the agent.
- **Why-not-a-star-schema** — the 29.0% diamond / CORP_0003 UBO narrative with buttons.
- **Ask-the-agent chat** — attempts the agent, **and currently falls back to deterministic direct-SQL**
  (see the limitation in [§8](#8-current-state-limitations--roadmap)).

> `[VERIFY WITH AUTHOR]` — **The in-Streamlit agent call is not the demonstrated surface.** The agent is
> demonstrated in the CoWork/Snowsight playground; inside the app it falls back to direct SQL. The
> deterministic **Ownership Explorer** is the reliable in-app demonstration. Do not present the Streamlit
> agent chat tab as a working agent integration without confirming the current in-app call path with the
> author.

---

## 7. Security & Governance

**What is implemented in the repository:**

- **Layered schemas** as a boundary of responsibility. Each layer (`L1_PHYSICAL` … `APP`) is a separate
  schema and can be granted or revoked independently.
- **A dedicated operational role, `ONTOLOGY_POC_ROLE`**, created in `00_setup.sql` with explicit
  `USAGE` on the database, warehouse, and each schema, and `CREATE TABLE`/`CREATE VIEW` where later
  phases build. Objects are fully qualified; the design does not rely on session context.
- **A cost-controlled warehouse, `ONTOLOGY_POC_WH`** (XSMALL, `AUTO_SUSPEND = 60`,
  `INITIALLY_SUSPENDED = TRUE`) to bound spend.
- **Governance metadata, `ONT_PERMISSION`** (6 seeded rows) — a **descriptive** catalogue of intended
  access (role × class × `READ`/`WRITE`/`NONE`, e.g. `RISK_ANALYST`, `COMPLIANCE`). This is queryable
  governance *documentation* exposed to the governance semantic view; it is **not** an enforcement
  mechanism. Its own comments and this document state that enforcement is Snowflake RBAC, which is
  separate.
- **A single security and governance model.** Because the graph, semantics, and agent all live in one
  Snowflake account, access control, lineage, and auditing are Snowflake's — there is no second system
  (graph database) with its own security model to reconcile.

**What is NOT implemented (available Snowflake capabilities that would apply in production):**

- **Row-access policies** (e.g. restrict `KG_NODE`/`KG_EDGE` rows by jurisdiction or business unit).
- **Dynamic data masking / column-masking policies** (e.g. mask `NATURAL_PERSON` PII such as `dob`).
- **Tag-based governance and classification**, **object tagging**, and **access history / audit**
  reporting.
- **Enforced RBAC hierarchies** mapping the descriptive `ONT_PERMISSION` intents to actual grants.

These are standard Snowflake features that the architecture is compatible with; they are listed here as
**production hardening**, explicitly separate from what the repository builds today.

---

## 8. Current State, Limitations & Roadmap

This section is deliberately plain. With expert evaluators it is a credibility asset, not a disclaimer.

### 8.1 Verified (built and confirmed by execution against the trial)

- Physical model (`KG_NODE`, `KG_EDGE`) loaded with synthetic data.
- Ontology metadata (`ONT_CLASS` and the other four `ONT_*` tables) seeded.
- Polymorphic views generated from metadata (`VW_ONT_PARTY`, `VW_ONT_LEGAL_ENTITY`,
  `VW_ONT_FINANCIAL_INSTRUMENT`, `VW_ONT_EVENT`, `VW_ONT_THING`, `VW_ONT_RELATIONSHIP`).
- The effective-ownership closure (`OWNERSHIP_CLOSURE`): multiply-along-path, sum-across-paths, cycle
  safe. Ground-truth numbers **32.4%** and **29.0%** confirmed; ~**65** UBO edges inferred at ≥25%
  (see the [Appendix](#10-appendix) validation table).
- UBO inference (`INFERRED_EDGE` via `SP_RUN_UBO_INFERENCE`) at the 25% threshold read from `ONT_RULE`.
- Cycle detection (`SP_DETECT_OWNERSHIP_CYCLES`).
- Temporal as-of function (`FN_OWNERSHIP_CLOSURE_AS_OF`) — **verified**, with the `::DATE` argument
  requirement noted in [§5.5](#55-temporal-as-of-ownership) and [§9](#9-deployment).
- Three semantic views created (`SEMANTIC_VIEW_KG`, `_ONTOLOGY`, `_GOVERNANCE`).
- Cortex Agent (`FIBO_OWNERSHIP_AGENT`) answering correctly with intent routing **in the Snowsight/CoWork
  agent playground**.

### 8.2 Built but treat as not fully verified

- **In-Streamlit agent call.** The Streamlit chat tab attempts the agent but currently **falls back to
  deterministic direct-SQL**; the agent is demonstrated in the playground, not necessarily inside the
  app. The reliable in-app surface is the **Ownership Explorer**. `[VERIFY WITH AUTHOR]` before
  presenting the app's agent chat as a live integration.

### 8.3 Roadmap (designed, not built)

- **GraphRAG on Cortex Search** — flattened per-entity ownership profiles indexed for hybrid retrieval,
  to serve fuzzy "tell me about / find entities like / what looks unusual" questions. A commented tool
  placeholder exists in the agent spec.
- **Graph analytics on Snowpark Container Services** — centrality ("systemically important
  counterparties"), community detection ("hidden related-party clusters") — added only where recursive
  SQL is not the right tool.

### 8.4 Scale and performance caveat

The dataset is **synthetic, deterministic (fixed seed `RANDOM_SEED = 42`), and demo-scale**: **750
nodes** and **521 edges** (of which 260 `OWNS`). No performance benchmarks exist and none are claimed.

The effective-ownership closure is a recursive, path-enumerating computation whose cost grows with graph
density and depth (it is `O(number of distinct paths)` in the worst case). At production volume this is a
real design consideration. Mitigations the architecture anticipates — none yet measured — include:
restricting the closure to a root-set of interest, incremental/materialised refresh, depth caps (a
`DEPTH < 20` cap already exists), and warehouse sizing. Treat production performance as **to be tested**,
not as a solved property.

---

## 9. Deployment

### 9.1 GA Snowflake features used

- **Recursive CTEs** (`WITH RECURSIVE`) — the closure and cycle search.
- **`VARIANT`** semi-structured storage and path arrays (`ARRAY_CONSTRUCT`, `ARRAY_APPEND`,
  `ARRAY_CONTAINS`).
- **SQL stored procedures** (`SP_GENERATE_ONTOLOGY_VIEWS`, `SP_RUN_UBO_INFERENCE`,
  `SP_DETECT_OWNERSHIP_CYCLES`) and a **table function** (`FN_OWNERSHIP_CLOSURE_AS_OF`).
- **Streamlit-in-Snowflake** for the demo UI.
- **`CREATE SEMANTIC VIEW`** and **`CREATE AGENT`** (with `cortex_analyst_text_to_sql` tools) — newer
  Snowflake surfaces. The DDL files carry inline `-- VERIFY:` markers pointing at the current
  documentation for exact clause grammar; confirm against your account/region.

### 9.2 Execution order

Scripts run via the operator's Snowflake tooling (the code was generated for review, not executed from a
local machine). Order:

1. `00_setup.sql` — database, six schemas, warehouse, role, grants.
2. `01_physical_model.sql` — `KG_NODE`, `KG_EDGE`.
3. `02_ontology_metadata.sql` — the five `ONT_*` tables, seeded (idempotent).
4. `03_generate_data.py` — deterministic Snowpark generator; bulk-loads ~750 nodes / ~520 edges
   (truncate-then-load; no `HAS_UBO` — that is inferred later).
5. `04_generated_views.sql` — polymorphic views + `VW_ONT_RELATIONSHIP` + the view generator procedure.
6. `05_effective_ownership.sql` — `OWNERSHIP_CLOSURE`, `INFERRED_EDGE`, `SP_RUN_UBO_INFERENCE`,
   `SP_DETECT_OWNERSHIP_CYCLES`, `FN_OWNERSHIP_CLOSURE_AS_OF`.
7. `06_semantic_views.sql` — the three semantic views.
8. `07_create_agent.sql` — the Cortex Agent.
9. `08_deploy_streamlit.sql` — stage + `CREATE STREAMLIT`.

Idempotency: DDL uses `CREATE OR REPLACE` / `CREATE … IF NOT EXISTS`; seed loads truncate before insert.

### 9.3 Usage note (verified)

Call the temporal function with an explicit date type:
`SELECT * FROM TABLE(ONTOLOGY_POC.L3_VIEWS.FN_OWNERSHIP_CLOSURE_AS_OF('2024-06-30'::DATE));`
A bare string literal will error (no implicit `VARCHAR`→`DATE` cast for the argument).

---

## 10. Appendix

### 10.1 Validation evidence (verified by execution)

UBO population: **~65** natural persons at or above the 25% effective-ownership threshold. Representative
verified cases:

| Case | Owner → Target | Structure | Effective % | Significance |
|------|----------------|-----------|-------------|--------------|
| Chain | `PERSON_0001 → CORP_0003` | 3 hops (60×60×90) | **32.4%** | Multiply-down correctness |
| Chain | `PERSON_0003 → CORP_0010` | 3 hops (100×50×60) | **30.0%** | Multiply-down |
| Chain | `PERSON_0002 → CORP_0007` | 4 hops | **27.72%** | Deeper chain, above threshold |
| Diamond | `PERSON_0010 → CORP_0023` | 2 paths (20+20) | **40.0%** | Sum-across-paths |
| Diamond | `PERSON_0011 → CORP_0026` | 2 paths (18+18) | **36.0%** | Sum-across-paths |
| Diamond | `PERSON_0012 → CORP_0029` | 2 paths (14+15) | **29.0%** | **Each path <25%, sum ≥25%** — the case single-path analysis misses |
| Deep chain | `PERSON_0107 → FUND_0028` | depth-6 traversal | **0.0082%** | Deep-chain correctness at very small effective stake |
| Threshold edge | (several) | — | **exactly 25.0%** | Boundary behaviour at the threshold |
| Below threshold | `PERSON_0004 → CORP_0013` | 3 hops (40×50×90) | **18.0%** | Correctly **excluded** from UBO |
| Below threshold | `PERSON_0005 → CORP_0016` | 3 hops (30×60×90) | **16.2%** | Correctly excluded |

Cycles detected: `CORP_0030→31→32→30`, `CORP_0033→34→33`, `CORP_0035→36→37→35` — no infinite recursion,
no inflated stakes.

Dataset composition (deterministic, seed 42): nodes — `CORPORATION` 250, `NATURAL_PERSON` 200, `FUND` 60,
`DERIVATIVE` 60, `TRUST` 40, `BOND` 40, `TRANSACTION` 30, `BANK` 20, `EQUITY` 20, `LOAN` 10,
`OWNERSHIP_CHANGE` 10, `DEFAULT_EVENT` 10 (total 750); edges — `OWNS` 260, `ISSUED_BY` 120, `CONTROLS`
52, `COUNTERPARTY_TO` 44, `PARENT_OF` 27, `GUARANTOR_OF` 18 (total 521); `HAS_UBO` is inferred, not
loaded.

### 10.2 Glossary

- **Ontology** — a model of a domain as classes, hierarchies, and typed relationships (its *meaning*),
  separate from the stored data. Here: the `ONT_*` tables (the "T-Box").
- **Knowledge graph** — the data as nodes and edges (the *instances*, or "A-Box"). Here: `KG_NODE` /
  `KG_EDGE`.
- **Effective (look-through) ownership** — the true ownership of a target by an owner across all
  intermediate holdings: the product of stakes along each path, summed across paths.
- **UBO (Ultimate Beneficial Owner)** — the natural person(s) whose effective ownership of an entity
  meets or exceeds the regulatory threshold (25% here).
- **Recursive CTE** — a SQL construct that repeatedly extends a result by joining it to itself, used
  here to traverse ownership chains.
- **Closure table** — a materialised table holding the transitively-computed result (here, effective
  ownership for every reachable owner/target pair).
- **Semantic view** — a Snowflake object that maps physical tables to business-friendly dimensions,
  facts, and metrics for natural-language querying via Cortex Analyst.
- **Cortex Agent** — a Snowflake agent that interprets a natural-language question and routes it to the
  right semantic view / tool to generate and run SQL.
- **A-Box / T-Box** — ontology terms for, respectively, the *assertions* (instance data) and the
  *terminology* (class/relationship definitions).

---

## Self-Review

Each present-tense capability claim is listed with the repository file that backs it. Claims backed only
by a built-but-unverified object are moved to §8.2 or marked `[VERIFY WITH AUTHOR]` in the body.

| # | Present-capability claim | Backing file | State |
|---|--------------------------|--------------|-------|
| 1 | Universal instance tables `KG_NODE` / `KG_EDGE` with the stated columns/types | `01_physical_model.sql` | Verified |
| 2 | Concrete node/edge type enumerations | `01_physical_model.sql`, `02_ontology_metadata.sql` | Verified |
| 3 | `PROPS` VARIANT attribute pattern (incl. `OWNS.pct`) | `01_physical_model.sql`, `03_generate_data.py`, `ONT_PROPERTY` in `02_ontology_metadata.sql` | Verified |
| 4 | 17-row FIBO-aligned `ONT_CLASS` hierarchy; other `ONT_*` tables | `02_ontology_metadata.sql` | Verified |
| 5 | Polymorphic views generated from metadata | `04_generated_views.sql` | Verified |
| 6 | Effective-ownership closure: multiply-along-path, sum-across-paths, cycle-safe | `05_effective_ownership.sql` | Verified |
| 7 | Worked numbers 32.4% and 29.0% (and 40.0%) | `05_effective_ownership.sql` + `03_data_manifest.md`; confirmed against trial | Verified |
| 8 | UBO inference at threshold read from `ONT_RULE` (25%), into `INFERRED_EDGE` | `05_effective_ownership.sql`, `02_ontology_metadata.sql` | Verified |
| 9 | ~65 UBO edges; depth-6 case (0.0082%); exact-25% edge cases | Execution evidence per author; §10.1 | Verified (author-confirmed) |
| 10 | Cycle detection procedure and seeded cycles | `05_effective_ownership.sql`, `03_data_manifest.md` | Verified |
| 11 | Temporal as-of function with `::DATE` requirement | `05_effective_ownership.sql`; author-confirmed | Verified |
| 12 | Three semantic views over the real objects | `06_semantic_views.sql` | Verified (created) |
| 13 | Cortex Agent with three tools + intent routing | `07_create_agent.sql`; playground | Verified in Snowsight/CoWork playground |
| 14 | Streamlit **Ownership Explorer** (direct L3 SQL) | `streamlit_ownership_app.py`, `08_deploy_streamlit.sql` | Verified as the demonstrated surface |
| 15 | Streamlit **agent chat** tab | `streamlit_ownership_app.py` | **Not the demonstrated surface** — falls back to direct-SQL; §8.2, `[VERIFY WITH AUTHOR]` |
| 16 | Layered schemas, `ONTOLOGY_POC_ROLE` RBAC, warehouse, `ONT_PERMISSION` descriptive governance | `00_setup.sql`, `02_ontology_metadata.sql` | Verified (RBAC = role + grants; `ONT_PERMISSION` = descriptive metadata, not enforcement — stated as such) |
| 17 | Row-access / masking / tagging | — (not in repo) | Listed as production capability, separated in §7 |
| 18 | GraphRAG; graph analytics on SPCS | — (not in repo) | Roadmap only, §8.3 |
| 19 | Scale ~750/~521, synthetic, no benchmarks | `03_data_manifest.md`, `03_generate_data.py` | Verified; performance explicitly not benchmarked |

**No present-tense capability in this document lacks a repository backing.** The two sensitive states are
handled explicitly: the in-app agent chat (claim #15) is described as *not* the demonstrated surface and
marked `[VERIFY WITH AUTHOR]`; the specific-regulation citation is withheld and marked `[VERIFY WITH
AUTHOR]`. Row-access/masking (#17), GraphRAG and graph analytics (#18) are confined to §7 (production
options) and §8.3 (roadmap) and never stated as present capability.

**Verdict: PASS** — the "what it does" narrative is backed entirely by verified repository objects; every
built-but-unverified or roadmap item is quarantined in §8 or marked in-line. Two `[VERIFY WITH AUTHOR]`
markers remain by design (in-app agent path; specific regulatory citation) for the author to resolve
before external distribution.
