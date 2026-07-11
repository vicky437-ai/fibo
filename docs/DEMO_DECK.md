<!--
Deck: Ontology & Knowledge Graph, Native on Snowflake.
One slide per "---" section; presenter notes are under each slide.

Palette (coordinated with docs/architecture.svg and docs/data_flow.svg):
  Ink / headings ...... #14243A
  Primary accent ...... #185FA5  (Snowflake blue)
  Secondary accent .... #0F6E56  (teal-green — verified / UBO)
  Compute accent ...... #534AB7  (indigo — recursion / closure)
  Highlight ........... #B4791A  (amber — the worked numbers)
  Body ................ #2C2C2A ; muted #5F5E5A
  Background .......... #FFFFFF ; panel #F4F7FB
Type: one sans-serif family (Inter / Arial / Helvetica).
-->

# Slide 1 — Title

## Ontology & Knowledge Graph, Native on Snowflake

**Beneficial ownership as the worked example.**

---

# Slide 2 — The problem

**Who ultimately owns / controls a company?**

- Ownership hides through layers: *person → holding co → sub-holding co → operating co.*
- The register shows only the **direct** shareholder — often another company.
- Two computations a star schema can't do without custom procedural code:
  - **Multiply down** each ownership chain.
  - **Sum across** all chains that reach the same target.

> **Speaker notes:** "Beneficial ownership asks for the natural persons behind an entity. The hard part
> isn't storage — it's that the answer is a graph computation. You have to multiply stakes down each
> chain (a 60% of a 60% of a 90% is 32.4%, three tiers down) and, when someone reaches a company by more
> than one route, sum across those routes. A dimensional model can store the edges but can't express
> multiply-down-and-sum-across without recursion and path bookkeeping. That's the gap an ontology + graph
> closes."

---

# Slide 3 — The insight: the diamond

**Two paths, each below the line, that together cross it.**

- `Jennifer Silva` reaches `Everest Capital Ltd` (CORP_0029) by **two** paths: **14%** and **15%**.
- Each path is **below** the 25% threshold. The **sum is 29%** — reportable.
- Single-path analysis reports "no beneficial owner." It misses exactly the owner the rules exist to find.

> **Speaker notes:** "This is the slide that answers 'why an ontology or graph, why not just SQL joins.'
> Path one: Jennifer owns 70% of one holding company that owns 20% of the target — 14%. Path two: she
> owns 50% of another that owns 30% of the target — 15%. Each is under 25%; a naive per-path query clears
> her. But effective ownership sums across paths to 29%, and she's a beneficial owner. The '25%
> threshold' is common across AML/KYC regimes — I'm not citing a specific statute here. We'll see this
> exact case computed live in a moment." (Numbers verified: diamond, PATH_COUNT = 2, 14% + 15% = 29%.)

---

# Slide 4 — Architecture: five native layers

Reference: **`docs/architecture.svg`**

| Layer | Schema | Real objects |
|------|--------|--------------|
| L5 · Agent | `L5_AGENT` | `FIBO_OWNERSHIP_AGENT` |
| L4 · Semantic views | `L4_SEMANTIC` | `SEMANTIC_VIEW_KG` · `_ONTOLOGY` · `_GOVERNANCE` |
| L3 · Views + inference | `L3_VIEWS` | `VW_ONT_PARTY` · `OWNERSHIP_CLOSURE` · `INFERRED_EDGE` |
| L2 · Ontology metadata | `L2_METADATA` | `ONT_CLASS` · `ONT_RELATION_DEF` · `ONT_RULE` … |
| L1 · Physical | `L1_PHYSICAL` | `KG_NODE` · `KG_EDGE` |

Facts stored once (L1) → meaning as metadata (L2) → abstraction generated (L3–L4) → natural language (L5).
**All GA Snowflake features. One governance model. No external graph engine.**

> **Speaker notes:** "One database, six schemas, five layers. Layer 1 is a universal node/edge store —
> facts only. Layer 2 is the FIBO-aligned meaning: the class hierarchy and relationship rules as data,
> not code. Layer 3 is where abstraction is generated — polymorphic views plus the ownership closure and
> UBO inference. Layer 4 exposes business-friendly semantic views; Layer 5 is the agent that routes
> natural language across them. The point: adding a new entity type is a metadata row, not a schema
> change. And because it's all one Snowflake account, there's one security and governance model — no
> second system to reconcile." Keep the diagram on screen; don't read the table aloud.

---

# Slide 5 — Live demo · natural language (agent playground)

**Switch to live — Snowsight / CoWork agent playground.**

Three questions, three routes.

> **Speaker notes — click path:** Snowsight → **AI & ML → Agents → `FIBO_OWNERSHIP_AGENT` → Open in
> playground**. (I demo the agent here, in the playground — not the Streamlit chat tab.)
>
> Run these verbatim; expected answers below:
>
> 1. **"Who are the beneficial owners of CORP_0003?"**
>    → **Robert Costa, 32.4%.** Routes to the **ontology** view (`AnalystOntology` / `SEMANTIC_VIEW_ONTOLOGY`).
>    A 3-hop chain: 60% × 60% × 90% = 32.4%.
> 2. **"Who are the direct shareholders of CORP_0029?"**
>    → **Northgate Enterprises Ltd 27 (CORP_0027)** and **Pinnacle Ventures Ltd 28 (CORP_0028)** — two
>    holding companies. Routes to the **KG** view (`AnalystKG` / `SEMANTIC_VIEW_KG`). Note: no person yet.
> 3. **"What is PERSON_0012's effective ownership of CORP_0029?"**
>    → **29%, via 2 paths** (the diamond, computed live). Routes to the **ontology** view.
>
> Talking point: the agent chose the right view by intent — direct → KG, effective/ultimate → ontology.
> Ask it to "show the SQL" to prove there's no black box; the generated SQL runs on the semantic view.

---

# Slide 6 — Live demo · ownership explorer (Streamlit)

**The deterministic view — direct vs. effective vs. UBO, side by side.**

Enter **CORP_0029**. Then **CORP_0003**.

> **Speaker notes — click path:** Snowsight → **Projects → Streamlit → `OWNERSHIP_DEMO`** →
> **Ownership explorer** tab (deterministic direct-SQL over L3 — always works; independent of the agent).
>
> **CORP_0029 (Everest Capital Ltd 29):**
> - **Direct owners:** CORP_0027, CORP_0028 (the two holding companies) — **no natural person**.
> - **Effective owners:** includes **Jennifer Silva (PERSON_0012) at 29%**, PATH_COUNT 2.
> - **UBOs (≥25%):** **Jennifer Silva, 29%.**
> - The point to say out loud: "She's in the effective and UBO columns but **not** in direct owners.
>   That gap is look-through — the whole reason we built this."
>
> **CORP_0003 (Vertex Resources Ltd 3):** UBO = **Robert Costa (PERSON_0001), 32.4%** (3-hop chain).
>
> This tab is deterministic and does not depend on the agent — use it if connectivity to the playground
> is unreliable in the room.

---

# Slide 7 — Under the hood (for the architects)

**Effective ownership = Σ over paths ( Π of pct/100 along each path ) × 100.**

- Recursive CTE over currently-valid `OWNS` edges: anchor `frac = pct/100` → recurse `frac ×= pct/100`.
- Cycle-safe: `NOT ARRAY_CONTAINS(path)` (simple paths) + `DEPTH < 20`.
- `EFFECTIVE_PCT = ROUND(SUM(PATH_FRACTION)*100, 4)`, with `PATH_COUNT`, `MAX_DEPTH_REACHED` → materialized `OWNERSHIP_CLOSURE`.
- UBO inference: threshold **25** read from `ONT_RULE` → `INFERRED_EDGE` (HAS_UBO), person owner / legal-entity target.
- Temporal: `FN_OWNERSHIP_CLOSURE_AS_OF('2024-06-30'::DATE)` — same pipeline, date-filtered.

Reference: **`docs/data_flow.svg`**

> **Speaker notes:** "For the engineers: it's a `WITH RECURSIVE` closure. Anchor on direct OWNS edges
> with fraction pct/100; each recursive hop multiplies the fraction and appends to a path array. Cycles
> — which are real in corporate structures — are handled by an `ARRAY_CONTAINS` simple-path guard plus a
> depth cap of 20, so nothing loops or inflates. Then group by owner and target and sum the path
> fractions: that's the sum-across-paths that produced Jennifer's 29%. The 25% threshold isn't
> hard-coded — it's a row in `ONT_RULE`, so changing it is a metadata update. UBO edges land in a
> dedicated `INFERRED_EDGE` table in L3, never written back to the raw L1 facts. And there's a temporal
> variant that recomputes as-of any date — note it needs an explicit `::DATE` cast. This matches the SQL
> in the repo exactly."

---

# Slide 8 — Honest scope

**Verified**
- Ownership engine: closure (multiply/sum), cycle detection, **~65 UBOs** at ≥25%.
- Ground truth confirmed: **32.4%** (chain), **29%** (diamond), a **depth-6** traversal at **0.0082%**, exact-25% edge cases.
- Temporal as-of function. Three semantic views. Agent — **in the playground.**

**Roadmap (not built)**
- GraphRAG on Cortex Search. Graph analytics (centrality, community detection) on Snowpark Container Services.

**Scale**
- Synthetic, demo-scale: **750 nodes / 521 edges**, deterministic. No performance benchmarks.
- The recursive closure is **O(paths)** — production performance is a **design consideration, not yet tested.**

> **Speaker notes:** "I want to be precise about the edges, because that's what earns trust with a
> technical audience. What's verified: the ownership engine end to end, UBO inference — about 65 UBOs in
> this dataset — the temporal function, the semantic views, and the agent working in the Snowsight
> playground. One thing I'm explicitly not showing: the in-app Streamlit agent chat — that path currently
> falls back to direct SQL, so I demo the agent in the playground and use Streamlit for the deterministic
> explorer. Roadmap items are GraphRAG on Cortex Search and graph algorithms on container services — not
> built. And scale: this is synthetic demo data, 750 entities. The closure is path-enumerating, so at
> production volume performance is a real design question we'd test — I'm not going to claim a number I
> don't have."

---

# Slide 9 — The general pattern + next steps

**The five-layer pattern generalises to any relationship-heavy domain.**

- Entity resolution · dependency networks · org / account hierarchies · fraud rings · supply-chain exposure.
- Beneficial ownership was the vehicle; the pattern is domain-neutral.

**A next engagement would explore**
- Your own data, at your scale (and the performance testing that implies).
- The roadmap surfaces (GraphRAG retrieval; graph analytics) where recursive SQL isn't the right tool.

> **Speaker notes:** "Beneficial ownership is one instance of a general shape: facts stored once, meaning
> as metadata, abstraction generated, natural language on top. The same five layers apply anywhere the
> relationships are the hard part — entity resolution, dependency and impact analysis, account and org
> structures, fraud rings, supply-chain exposure. A sensible next step is to point it at your own data at
> real scale, measure the closure's performance there, and decide which roadmap pieces earn their place.
> Happy to go deeper on any layer."
