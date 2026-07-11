# Ontology on Snowflake — Beneficial Ownership & Counterparty Risk

## Modeling real-world financial relationships natively in the Snowflake AI Data Cloud

This repository is a Snowflake-native ontology platform for a **Financial Services** domain —
**beneficial ownership and counterparty risk**. It turns Snowflake from a system that stores rows and
columns into one that **models parties, ownership, control, and the look-through structures regulators
actually care about** — and answers questions about them in natural language.

The signature capability: given a corporate ownership graph, it computes **effective (look-through)
ownership** — the multiplicative stake along each path, summed across all paths — and infers
**Ultimate Beneficial Owners (UBOs)** at the 25% regulatory threshold. This is a question a traditional
star schema cannot answer without bespoke code, because it requires recursive, multiplicative,
sum-over-paths traversal of the ownership graph.

> **Design note — native-first.** This implementation runs the graph traversal **natively in Snowflake
> using recursive CTEs and a materialized ownership-closure table** — no external graph database and no
> container service required for the core. Graph-native algorithms (centrality, community detection) and
> a GraphRAG retrieval layer are documented as **roadmap** items, not shipped here (see
> [Roadmap](#roadmap)).
>
> **Deployment status.** The core ownership engine (Layers 1–3) is **executed and verified against a live
> Snowflake trial**, with hand-checked ground-truth numbers (e.g. the 29.0% diamond, 32.4% UBO, ~65 UBO
> edges, a depth-6 traversal — see [Verify](#verify) and the [technical design](docs/TECHNICAL_DESIGN.md)).
> The three semantic views are **created**, and the Cortex Agent answers correctly with intent routing **in
> the Snowsight/CoWork agent playground**. The one surface **not** demonstrated is the *in-app Streamlit
> agent chat* — it currently falls back to direct SQL; the deterministic Streamlit **Ownership Explorer**
> is the reliable in-app view. Data is **synthetic and demo-scale** (~750 nodes / ~520 edges); the
> recursive closure is O(paths), so production performance is a design consideration, not a tested result.
> Newer Snowflake surfaces (`CREATE SEMANTIC VIEW`, `CREATE AGENT`, `CREATE STREAMLIT`) carry inline
> `-- VERIFY:` markers — confirm them for your account/region before a live demo.

---

## Architecture at a glance

![Five-layer ontology-on-Snowflake architecture](docs/architecture.svg)

---

## Documentation

- **[Technical design document](docs/TECHNICAL_DESIGN.md)** — the full design: data model, the ownership
  engine (recursive closure, UBO inference, temporal), security/governance, and an honest
  current-state / limitations / roadmap section with a claim-to-file traceability table.
- **[Demo deck](docs/DEMO_DECK.md)** — a ~15–20 min customer walkthrough (Markdown slides + speaker
  notes with exact demo questions and their verified answers).
- **[Architecture diagram](docs/architecture.svg)** — the five layers (high level).
- **[Data-flow diagram](docs/data_flow.svg)** — the runtime flow: the natural-language query path and the
  effective-ownership computation pipeline.
- **[Data manifest](docs/data_manifest.md)** — the seeded showcase structures and their ground-truth
  effective-ownership numbers.

---

## Why this matters

Enterprises reason in terms of *people, companies, funds, ownership, and control*, but warehouses store
that meaning fragmented across tables, join logic, and application code. An ontology approach separates
three concerns cleanly:

- **Facts are stored once** (a physical node/edge graph).
- **Meaning is defined as metadata** (a FIBO-aligned class hierarchy and relationship definitions).
- **Abstraction is generated dynamically** (polymorphic views + inference), so the physical model stays
  stable while business semantics evolve.

The payoff is a single natural-language question — *"Who ultimately controls this company, and what is
their effective stake?"* — answered correctly, with the reasoning (look-through, summed paths, threshold)
surfaced in plain English.

---

## Architecture — five layers

| Layer | Name | What's built |
|-------|------|--------------|
| **5** | Cortex Agent | Routes NL questions across the three semantic views by intent |
| **4** | Semantic Views | Three Cortex Analyst semantic views: Knowledge Graph (concrete), Ontology (effective ownership + UBO — the star), Governance (the ontology as data) |
| **3** | Generated Views + Inference | Polymorphic ontology views; **ownership closure** (effective %, Σ-over-paths); **UBO inference**; cycle detection |
| **2** | Ontology Metadata | FIBO-aligned classes, relationship definitions, properties, permissions, inference rules |
| **1** | Physical Storage | `KG_NODE` (entity instances) + `KG_EDGE` (relationship instances, temporal) |

The core beneficial-ownership engine is **Layer 3**: a recursive-CTE closure that multiplies ownership
along each path and **sums across paths** (so two 20% paths correctly yield 40%, not 20%), with a
simple-path cycle guard so circular ownership never inflates or loops.

---

## The domain model (FIBO-aligned)

Class hierarchy (abstract → concrete):

```
THING
├── PARTY (abstract)
│   ├── LEGAL_ENTITY (abstract) → CORPORATION, FUND, TRUST, BANK
│   └── NATURAL_PERSON
├── FINANCIAL_INSTRUMENT (abstract) → EQUITY, BOND, DERIVATIVE, LOAN
└── EVENT (abstract) → TRANSACTION, OWNERSHIP_CHANGE, DEFAULT_EVENT
```

Relationship (edge) types: `OWNS` (carries `pct`), `CONTROLS`, `GUARANTOR_OF`, `COUNTERPARTY_TO`,
`ISSUED_BY`, `PARENT_OF`, and the **inferred** `HAS_UBO`.

> Class and relationship names are aligned to **FIBO** (the Financial Industry Business Ontology)
> patterns. This is FIBO-*aligned*, not a certified FIBO implementation — it borrows the vocabulary and
> the recognizable structures, not the full published ontology.

---

## Repository structure

```
.
├── README.md
├── LICENSE
├── .gitignore
├── sql/
│   ├── 00_setup.sql                 # Database, layered schemas, warehouse, role
│   ├── 01_physical_model.sql        # KG_NODE + KG_EDGE (instance layer)
│   ├── 02_ontology_metadata.sql     # ONT_* metadata tables (the T-Box), seeded
│   ├── 04_generated_views.sql       # Polymorphic ontology views + generator proc
│   ├── 05_effective_ownership.sql   # Ownership closure + UBO inference + cycles + as-of
│   ├── 06_semantic_views.sql        # Three CREATE SEMANTIC VIEW objects
│   ├── 07_create_agent.sql          # CREATE AGENT with three Analyst tools
│   └── 08_deploy_streamlit.sql      # Stage + CREATE STREAMLIT
├── data/
│   └── 03_generate_data.py          # Deterministic synthetic-graph generator (Snowpark)
├── semantic_models/
│   ├── semantic_kg.yaml             # Source YAML for the KG model
│   ├── semantic_ontology.yaml       # Source YAML for the ontology model (star)
│   └── semantic_governance.yaml     # Source YAML for the governance model
├── app/
│   └── streamlit_ownership_app.py   # Streamlit-in-Snowflake demo UI
└── docs/
    ├── TECHNICAL_DESIGN.md          # Full technical design document
    ├── DEMO_DECK.md                 # Customer demo deck (Markdown slides + speaker notes)
    ├── architecture.svg             # Five-layer architecture diagram
    ├── data_flow.svg                # Low-level runtime data-flow diagram
    ├── data_manifest.md             # Showcase structures + ground-truth numbers
    ├── validation.sql               # Ground-truth checks
    └── semantic_deploy.md           # Staging the semantic models / views
```

---

## Quick start

### Prerequisites
- A Snowflake account with access to **Cortex Analyst**, **Cortex Agents**, and **semantic views**,
  and a role able to create databases, schemas, warehouses, stages, and agents.
- Python 3.9+ with Snowpark for the data-generation step (`pip install snowflake-snowpark-python`).

### Step 1 — Foundation & physical model
Run `sql/00_setup.sql` then `sql/01_physical_model.sql`. Creates the `ONTOLOGY_POC` database, layered
schemas, a cost-controlled warehouse, a role, and the `KG_NODE` / `KG_EDGE` instance tables.

### Step 2 — Ontology metadata
Run `sql/02_ontology_metadata.sql`. Creates and seeds the FIBO-aligned class hierarchy, relationship
definitions, properties, governance descriptors, and inference rules (including the 25% UBO threshold).

### Step 3 — Generate & load synthetic data
Run `data/03_generate_data.py` against your account (it uses a Snowpark session — configure your
connection; **do not commit credentials**). It deterministically generates ~750 entities and ~520
relationships with realistic ownership structures: multi-tier holding chains, **diamonds**
(sum-over-paths), circular ownership, counterparty webs, guarantees, group trees, and temporal stakes.
See `docs/data_manifest.md` for the exact showcase structures and their expected effective-ownership
figures.

### Step 4 — Views, closure & inference
Run `sql/04_generated_views.sql` then `sql/05_effective_ownership.sql`. Generates the polymorphic
ontology views, builds the `OWNERSHIP_CLOSURE` table, runs UBO inference into `INFERRED_EDGE`, and
provides cycle detection and an as-of-date closure path.

### Step 5 — Semantic views
Run `sql/06_semantic_views.sql`. Creates three `SEMANTIC_VIEW` objects (KG, Ontology, Governance) that
Cortex Analyst and the agent consume.

### Step 6 — Cortex Agent
Run `sql/07_create_agent.sql`. Creates the agent wiring the three semantic views as
`cortex_analyst_text_to_sql` tools with intent-based routing.

### Step 7 — Streamlit demo UI
Upload `app/streamlit_ownership_app.py` to a stage and run `sql/08_deploy_streamlit.sql`. Open the app
from Snowsight (Projects → Streamlit).

### Verify
```sql
-- Entities by type (expect concrete FS types, not owl:Class)
SELECT NODE_TYPE, COUNT(*) FROM ONTOLOGY_POC.L1_PHYSICAL.KG_NODE GROUP BY NODE_TYPE;

-- Effective ownership — the diamond (expect 29.0; two paths of 14% + 15%)
SELECT EFFECTIVE_PCT FROM ONTOLOGY_POC.L3_VIEWS.OWNERSHIP_CLOSURE
WHERE OWNER_ID = 'PERSON_0012' AND TARGET_ID = 'CORP_0029';

-- Inferred UBOs of a company (expect an owner at 32.4%)
SELECT DST_ID, EFFECTIVE_PCT FROM ONTOLOGY_POC.L3_VIEWS.INFERRED_EDGE
WHERE EDGE_TYPE = 'HAS_UBO' AND SRC_ID = 'CORP_0003' ORDER BY EFFECTIVE_PCT DESC;
```

---

## The three semantic views

1. **Knowledge Graph** — concrete, single-hop questions: *"Who are the direct shareholders of CORP_0003?"*,
   *"List all banks."*
2. **Ontology** *(the star)* — effective ownership and UBO: *"Who ultimately controls CORP_0003?"*,
   *"What is X's effective ownership of Y?"* Backed by the ownership closure and inferred UBO edges,
   over a polymorphic party view spanning all party subtypes.
3. **Governance** — the ontology as queryable metadata: *"Which classes are abstract?"*,
   *"Which relationships are transitive?"*, *"What is the UBO threshold?"*

The Cortex Agent routes by intent: *effective / ultimate / beneficial-owner* → Ontology; *direct /
single-hop* → Knowledge Graph; *model introspection* → Governance.

---

## What makes this hard (and why a star schema falls short)

- **Multiplicative along a path:** 60% × 60% × 90% = 32.4% effective ownership three tiers down.
- **Additive across paths (diamonds):** the same owner reaching a target via two routes has their stakes
  **summed** — two 14–15% paths that are each *below* 25% can together *cross* the UBO threshold. A naive
  single-path query misses exactly the case regulators care about.
- **Cycle-safe:** circular ownership (A→B→C→A) is detected and reported, never allowed to inflate a stake
  or loop the traversal.
- **Temporal:** ownership is modeled with validity dates, so "who controlled X as of a past date" is
  answerable.

---

## Roadmap

These are **not** in this repository yet — documented honestly as future work:

- **GraphRAG on Cortex Search** — flattened per-entity ownership profiles indexed for hybrid retrieval,
  to serve fuzzy "tell me about / find entities like / what looks suspicious" questions. The agent
  already includes a commented tool placeholder for this.
- **Graph-native algorithms** — centrality ("systemically important counterparties"), community
  detection ("hidden related-party clusters"), via a Snowpark Container Services graph service, added
  only where recursive SQL is not the right tool.

---

## Notes & disclaimers

- **Synthetic data.** All entities, ownership percentages, and names are randomly generated and
  deterministic (fixed seed). No real companies or people are represented.
- **Not legal or compliance advice.** This is a technical demonstration of graph/ontology modeling on
  Snowflake, not a regulatory-grade beneficial-ownership determination.
- **FIBO-aligned, not FIBO-certified** (see the domain-model note above).
- **Bring your own account.** No account identifiers, credentials, or connection files are included;
  configure your own Snowflake connection and never commit secrets.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
