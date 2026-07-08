#!/usr/bin/env python3
# =============================================================================
# 03_generate_data.py
# -----------------------------------------------------------------------------
# Project      : Ontology on Snowflake POC - Financial Services
#                (beneficial ownership + counterparty risk)
# Phase        : 3 - Synthetic data generation (loads Layer 1 only)
# Purpose      : Deterministically generate a synthetic Financial Services
#                ownership + counterparty graph (~750 nodes) with DELIBERATE
#                showcase structures (multi-tier UBO chains, circular ownership,
#                sum-over-paths diamonds, counterparty webs, issuance/guarantees,
#                corporate group trees, temporal/expired stakes) and bulk-load it
#                into ONTOLOGY_POC.L1_PHYSICAL.KG_NODE / KG_EDGE.
# Dependencies : 00_setup.sql, 01_physical_model.sql (KG_NODE/KG_EDGE exist),
#                02_ontology_metadata.sql (the type/relation contract this data
#                must conform to). All generated rows satisfy that contract by
#                construction and are validated in Python BEFORE any write.
# Execution    : Runs in a Snowflake Python environment (CoCo / Snowsight Python
#                worksheet / a Snowpark session) - NOT from Claude Code CLI.
#                Claude Code CLI only GENERATED this file.
# Guardrails   : GA-only Snowpark + Python stdlib + pandas/numpy. No preview APIs.
#                No hardcoded credentials. Idempotent (truncate-then-load).
#                Deterministic (RANDOM_SEED) so re-runs reproduce the identical
#                graph and manifest. Bulk load (save_as_table), never row-by-row.
#
# WHAT THIS PHASE IS (and is NOT):
#   Phase 3 produces DATA ONLY, loaded into the existing Layer-1 instance tables.
#   It generates NO HAS_UBO edges - beneficial ownership is INFERRED in Phase 4.
#   No views, no closure table, no inference, no semantic models here.
# =============================================================================

from __future__ import annotations

import random
import sys
from collections import defaultdict
from datetime import date, timedelta

# -----------------------------------------------------------------------------
# EDIT - CONNECTION (operator action)
# -----------------------------------------------------------------------------
# This script needs a Snowpark Session pointed at the `ss_poc` trial with:
#     role       = ONTOLOGY_POC_ROLE
#     warehouse  = ONTOLOGY_POC_WH
#     database   = ONTOLOGY_POC
#     schema     = L1_PHYSICAL
#
# Do NOT hardcode credentials. Pick ONE of these, per your environment:
#   (a) Running INSIDE Snowflake (CoCo / Snowsight Python worksheet / SPCS):
#       an active session already exists - `get_active_session()` returns it.
#   (b) Running from a local Snowpark install: configure a named connection in
#       ~/.snowflake/connections.toml, e.g.:
#           [ss_poc]
#           account   = "<your_account>"
#           user      = "<your_user>"
#           authenticator = "externalbrowser"   # or key-pair; avoid passwords
#           role      = "ONTOLOGY_POC_ROLE"
#           warehouse = "ONTOLOGY_POC_WH"
#           database  = "ONTOLOGY_POC"
#           schema    = "L1_PHYSICAL"
#       then this script uses connection name CONNECTION_NAME below.
CONNECTION_NAME = "ssis_poc"   # EDIT: must match the [section] in connections.toml (path (b) only)

# =============================================================================
# CONFIG CONSTANTS (tunable; counts are approximate targets within 500-1,000)
# =============================================================================
RANDOM_SEED = 42   # deterministic: re-running yields identical IDs + manifest.

# Node counts by concrete type (must equal Layer-1 NODE_TYPE enumeration).
N_CORPORATION     = 250
N_FUND            = 60
N_TRUST           = 40
N_BANK            = 20
N_NATURAL_PERSON  = 200
N_DERIVATIVE      = 60
N_BOND            = 40
N_EQUITY          = 20
N_LOAN            = 10
N_TRANSACTION     = 30
N_OWNERSHIP_CHANGE = 10
N_DEFAULT_EVENT   = 10
# Total = 750 nodes.

FQ_NODE = "ONTOLOGY_POC.L1_PHYSICAL.KG_NODE"
FQ_EDGE = "ONTOLOGY_POC.L1_PHYSICAL.KG_EDGE"

# -----------------------------------------------------------------------------
# The type/relation CONTRACT, mirrored from Layer 2 (ONT_CLASS / ONT_RELATION_DEF)
# so this generator validates itself against the same domain/range Phase 4 joins.
# -----------------------------------------------------------------------------
LEGAL_ENTITY_TYPES        = {"CORPORATION", "FUND", "TRUST", "BANK"}
PARTY_TYPES               = LEGAL_ENTITY_TYPES | {"NATURAL_PERSON"}
FINANCIAL_INSTRUMENT_TYPES = {"EQUITY", "BOND", "DERIVATIVE", "LOAN"}
EVENT_TYPES               = {"TRANSACTION", "OWNERSHIP_CHANGE", "DEFAULT_EVENT"}

ALLOWED_NODE_TYPES = PARTY_TYPES | FINANCIAL_INSTRUMENT_TYPES | EVENT_TYPES

# EDGE_TYPE -> (allowed src types, allowed dst types). HAS_UBO is intentionally
# ABSENT: it is INFERRED in Phase 4 and must never be raw-loaded here.
RELATION_DOMAIN_RANGE = {
    "OWNS":            (PARTY_TYPES,                LEGAL_ENTITY_TYPES),
    "CONTROLS":        (PARTY_TYPES,                LEGAL_ENTITY_TYPES),
    "GUARANTOR_OF":    (PARTY_TYPES,                FINANCIAL_INSTRUMENT_TYPES),
    "COUNTERPARTY_TO": (PARTY_TYPES,                PARTY_TYPES),
    "ISSUED_BY":       (FINANCIAL_INSTRUMENT_TYPES, LEGAL_ENTITY_TYPES),
    "PARENT_OF":       (LEGAL_ENTITY_TYPES,         LEGAL_ENTITY_TYPES),
}
ALLOWED_EDGE_TYPES = set(RELATION_DOMAIN_RANGE.keys())

UBO_THRESHOLD_PCT = 25.0   # regulatory line (matches ONT_RULE UBO_THRESHOLD).

JURISDICTIONS  = ["US", "GB", "DE", "FR", "NL", "LU", "KY", "CH", "SG", "HK", "IE", "JE"]
NATIONALITIES  = ["US", "GB", "DE", "FR", "NL", "CH", "SG", "HK", "IE", "IN", "CN", "BR"]
CURRENCIES     = ["USD", "EUR", "GBP", "CHF", "SGD"]
_LEI_ALPHABET  = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"


# =============================================================================
# DETERMINISTIC HELPERS
# =============================================================================
def _rand_date(rng: random.Random, start_year: int, end_year: int) -> date:
    start = date(start_year, 1, 1)
    end = date(end_year, 12, 31)
    return start + timedelta(days=rng.randint(0, (end - start).days))


def _synthetic_lei(rng: random.Random) -> str:
    # Synthetic 20-char LEI-shaped string (NOT a real/registered LEI).
    return "".join(rng.choice(_LEI_ALPHABET) for _ in range(20))


def _props_for(node_type: str, rng: random.Random) -> dict:
    # JSON PAYLOAD keys are lower/snake (matches ONT_PROPERTY), a DIFFERENT
    # namespace from the UPPER_SNAKE NODE_TYPE/EDGE_TYPE contract keys.
    if node_type in ("CORPORATION", "BANK"):
        return {
            "jurisdiction": rng.choice(JURISDICTIONS),
            "lei": _synthetic_lei(rng),
            "incorporation_date": _rand_date(rng, 1990, 2020).isoformat(),
        }
    if node_type == "FUND":
        return {
            "jurisdiction": rng.choice(JURISDICTIONS),
            "aum": rng.randint(50, 50_000) * 1_000_000,
        }
    if node_type == "TRUST":
        return {
            "jurisdiction": rng.choice(JURISDICTIONS),
            "establishment_date": _rand_date(rng, 1985, 2020).isoformat(),
        }
    if node_type == "NATURAL_PERSON":
        return {
            "nationality": rng.choice(NATIONALITIES),
            "dob": _rand_date(rng, 1945, 1998).isoformat(),
        }
    if node_type == "EQUITY":
        return {"ticker": "".join(rng.choice(_LEI_ALPHABET[:26]) for _ in range(4))}
    if node_type == "BOND":
        return {
            "coupon_rate": round(rng.uniform(0.5, 9.5), 2),
            "maturity_date": _rand_date(rng, 2026, 2045).isoformat(),
        }
    if node_type == "DERIVATIVE":
        return {"notional": rng.randint(1, 500) * 1_000_000}
    if node_type == "LOAN":
        return {"principal": rng.randint(1, 900) * 1_000_000, "currency": rng.choice(CURRENCIES)}
    if node_type == "TRANSACTION":
        return {
            "amount": rng.randint(1, 900) * 100_000,
            "currency": rng.choice(CURRENCIES),
            "txn_date": _rand_date(rng, 2019, 2024).isoformat(),
        }
    if node_type == "OWNERSHIP_CHANGE":
        return {"change_date": _rand_date(rng, 2015, 2024).isoformat(),
                "delta_pct": round(rng.uniform(-40, 40), 2)}
    if node_type == "DEFAULT_EVENT":
        return {"event_date": _rand_date(rng, 2016, 2024).isoformat(),
                "severity": rng.choice(["TECHNICAL", "PARTIAL", "FULL"])}
    return {}


# =============================================================================
# NODE GENERATION
# =============================================================================
def build_nodes(rng: random.Random):
    """Return (nodes list, id_type map). IDs are stable & zero-padded per type."""
    spec = [
        ("CORPORATION",     "CORP",    N_CORPORATION),
        ("FUND",            "FUND",    N_FUND),
        ("TRUST",           "TRUST",   N_TRUST),
        ("BANK",            "BANK",    N_BANK),
        ("NATURAL_PERSON",  "PERSON",  N_NATURAL_PERSON),
        ("DERIVATIVE",      "DERIV",   N_DERIVATIVE),
        ("BOND",            "BOND",    N_BOND),
        ("EQUITY",          "EQUITY",  N_EQUITY),
        ("LOAN",            "LOAN",    N_LOAN),
        ("TRANSACTION",     "TXN",     N_TRANSACTION),
        ("OWNERSHIP_CHANGE", "OWNCHG", N_OWNERSHIP_CHANGE),
        ("DEFAULT_EVENT",   "DFLT",    N_DEFAULT_EVENT),
    ]
    nodes = []
    id_type = {}
    ids_by_type = defaultdict(list)
    for node_type, prefix, count in spec:
        for i in range(1, count + 1):
            node_id = f"{prefix}_{i:04d}"
            name = _make_name(node_type, prefix, i, rng)
            props = _props_for(node_type, rng)
            nodes.append({"NODE_ID": node_id, "NODE_TYPE": node_type,
                          "NAME": name, "PROPS": props})
            id_type[node_id] = node_type
            ids_by_type[node_type].append(node_id)
    return nodes, id_type, ids_by_type


_FIRST = ["James", "Mary", "John", "Patricia", "Robert", "Jennifer", "Wei", "Yan",
          "Ravi", "Priya", "Hans", "Sofia", "Luca", "Amara", "Chen", "Ingrid"]
_LAST = ["Smith", "Chen", "Muller", "Dubois", "Rossi", "Kumar", "Nakamura", "Silva",
         "Novak", "Haddad", "Larsson", "Okafor", "Tan", "Weber", "Fischer", "Costa"]
_CORP_A = ["Acme", "Meridian", "Sterling", "Northgate", "Vertex", "Halcyon", "Cascade",
           "Blackwood", "Ironclad", "Summit", "Pinnacle", "Aurora", "Cobalt", "Everest"]
_CORP_B = ["Holdings", "Capital", "Industries", "Partners", "Group", "Ventures",
           "Global", "Enterprises", "Trading", "Resources"]


def _make_name(node_type: str, prefix: str, i: int, rng: random.Random) -> str:
    if node_type == "NATURAL_PERSON":
        return f"{rng.choice(_FIRST)} {rng.choice(_LAST)}"
    if node_type in ("CORPORATION", "FUND", "TRUST", "BANK"):
        suffix = {"CORPORATION": "Ltd", "FUND": "Fund", "TRUST": "Trust", "BANK": "Bank"}[node_type]
        return f"{rng.choice(_CORP_A)} {rng.choice(_CORP_B)} {suffix} {i}"
    return f"{prefix.title()} {i}"


# =============================================================================
# EDGE GENERATION  (7 deliberate showcase groups + realistic background)
# =============================================================================
class EdgeBuilder:
    def __init__(self):
        self._seq = 0
        self.edges = []

    def add(self, src, dst, etype, pct=None, eff_start=None, eff_end=None):
        self._seq += 1
        props = {"pct": float(pct)} if pct is not None else None
        self.edges.append({
            "EDGE_ID": f"E_{self._seq:06d}",
            "SRC_ID": src, "DST_ID": dst, "EDGE_TYPE": etype,
            "PROPS": props,
            "EFFECTIVE_START": eff_start, "EFFECTIVE_END": eff_end,
        })
        return self.edges[-1]["EDGE_ID"]


def build_edges(rng, id_type, ids_by_type):
    eb = EdgeBuilder()
    manifest = {"ubo_chains": [], "cycles": [], "diamonds": [],
                "counterparty_clusters": [], "guarantees": [],
                "group_trees": [], "expired_edges": []}

    # Reserve the low-numbered corporations/persons for showcases so background
    # ownership never perturbs their (asserted) effective-ownership numbers.
    reserved_dst = set(f"CORP_{i:04d}" for i in range(1, 38))   # CORP_0001..CORP_0037
    START = date(2015, 6, 1)   # a common "currently valid" effective start.

    # ---- (1) MULTI-TIER UBO CHAINS -----------------------------------------
    # Person -> HoldCo -> SubHoldCo -> OperatingCo. Percentages chosen so some
    # chains multiply ABOVE 25% (clear UBO positives) and some fall BELOW.
    chains = [
        # (person, [(src,dst,pct), ...])  -- crossing 25%
        ("PERSON_0001", [("PERSON_0001", "CORP_0001", 60), ("CORP_0001", "CORP_0002", 60), ("CORP_0002", "CORP_0003", 90)]),
        ("PERSON_0002", [("PERSON_0002", "CORP_0004", 80), ("CORP_0004", "CORP_0005", 70), ("CORP_0005", "CORP_0006", 55), ("CORP_0006", "CORP_0007", 90)]),
        ("PERSON_0003", [("PERSON_0003", "CORP_0008", 100), ("CORP_0008", "CORP_0009", 50), ("CORP_0009", "CORP_0010", 60)]),
        # below 25%
        ("PERSON_0004", [("PERSON_0004", "CORP_0011", 40), ("CORP_0011", "CORP_0012", 50), ("CORP_0012", "CORP_0013", 90)]),
        ("PERSON_0005", [("PERSON_0005", "CORP_0014", 30), ("CORP_0014", "CORP_0015", 60), ("CORP_0015", "CORP_0016", 90)]),
    ]
    for person, links in chains:
        for (s, d, p) in links:
            eb.add(s, d, "OWNS", pct=p, eff_start=START)
        target = links[-1][1]
        eff = compute_effective_ownership(person, target, eb.edges)
        manifest["ubo_chains"].append({
            "person": person, "target": target, "levels": len(links),
            "effective_pct": round(eff, 2), "crosses_threshold": eff >= UBO_THRESHOLD_PCT,
        })

    # ---- (3) SUM-OVER-PATHS DIAMONDS ---------------------------------------
    # Same person reaches one OperatingCo via TWO intermediates. Each single
    # path is < 25% but the SUM is >= 25% -> separates a correct effective-
    # ownership engine (sum over paths) from a naive single-path one.
    diamonds = [
        ("PERSON_0010", "CORP_0023", [("PERSON_0010", "CORP_0021", 50), ("CORP_0021", "CORP_0023", 40),
                                       ("PERSON_0010", "CORP_0022", 50), ("CORP_0022", "CORP_0023", 40)]),
        ("PERSON_0011", "CORP_0026", [("PERSON_0011", "CORP_0024", 60), ("CORP_0024", "CORP_0026", 30),
                                       ("PERSON_0011", "CORP_0025", 60), ("CORP_0025", "CORP_0026", 30)]),
        ("PERSON_0012", "CORP_0029", [("PERSON_0012", "CORP_0027", 70), ("CORP_0027", "CORP_0029", 20),
                                       ("PERSON_0012", "CORP_0028", 50), ("CORP_0028", "CORP_0029", 30)]),
    ]
    for person, target, links in diamonds:
        for (s, d, p) in links:
            eb.add(s, d, "OWNS", pct=p, eff_start=START)
        eff = compute_effective_ownership(person, target, eb.edges)
        paths = enumerate_paths(person, target, eb.edges)
        manifest["diamonds"].append({
            "person": person, "target": target,
            "path_count": len(paths), "effective_pct": round(eff, 2),
            "per_path_pct": [round(p, 2) for p in paths],
            "crosses_threshold": eff >= UBO_THRESHOLD_PCT,
        })

    # ---- (2) CIRCULAR OWNERSHIP (financial-crime red flag) ------------------
    # Deliberate cycles so Phase-4 cycle detection + max_depth guard have targets.
    cycles = [
        ["CORP_0030", "CORP_0031", "CORP_0032"],   # 3-cycle
        ["CORP_0033", "CORP_0034"],                 # 2-cycle
        ["CORP_0035", "CORP_0036", "CORP_0037"],   # 3-cycle
    ]
    for ring in cycles:
        for k in range(len(ring)):
            eb.add(ring[k], ring[(k + 1) % len(ring)], "OWNS", pct=30 + 5 * k, eff_start=START)
        manifest["cycles"].append({"ring": ring, "length": len(ring)})

    # ---- (6) CORPORATE GROUP TREES (PARENT_OF, distinct from fractional OWNS)-
    # Ultimate-parent -> subsidiaries -> sub-subsidiaries, structural (no pct).
    group_roots = [f"CORP_{i:04d}" for i in (40, 60, 80)]
    corp_pool = [c for c in ids_by_type["CORPORATION"] if c not in reserved_dst]
    used_children = set(group_roots)
    for root in group_roots:
        tree_edges = []
        children = _take(corp_pool, used_children, 3, rng)
        for ch in children:
            eb.add(root, ch, "PARENT_OF")
            tree_edges.append((root, ch))
            for gch in _take(corp_pool, used_children, 2, rng):
                eb.add(ch, gch, "PARENT_OF")
                tree_edges.append((ch, gch))
        manifest["group_trees"].append({"root": root, "edges": tree_edges})

    # ---- (5) INSTRUMENTS: ISSUANCE + GUARANTEES ----------------------------
    # ISSUED_BY: every bond/derivative/equity issued by a legal entity.
    issuers = ids_by_type["CORPORATION"] + ids_by_type["BANK"]
    for inst in ids_by_type["BOND"] + ids_by_type["DERIVATIVE"] + ids_by_type["EQUITY"]:
        eb.add(inst, rng.choice(issuers), "ISSUED_BY")
    # GUARANTOR_OF: parent corps guarantee subsidiary loans/bonds (exposure story).
    guarantors = [f"CORP_{i:04d}" for i in (40, 41, 60, 61, 80)]
    guaranteed = ids_by_type["LOAN"] + ids_by_type["BOND"][:8]
    for j, inst in enumerate(guaranteed):
        g = guarantors[j % len(guarantors)]
        eb.add(g, inst, "GUARANTOR_OF")
        manifest["guarantees"].append({"guarantor": g, "instrument": inst})

    # ---- (4) COUNTERPARTY WEBS (symmetric -> ONE directed row per pair) -----
    # Cluster A: a dense bank clique. Cluster B: mixed corp/fund/bank ring.
    cluster_a = ids_by_type["BANK"][:6]
    for a in range(len(cluster_a)):
        for b in range(a + 1, len(cluster_a)):     # i<j: single direction only
            eb.add(cluster_a[a], cluster_a[b], "COUNTERPARTY_TO")
    manifest["counterparty_clusters"].append({"name": "bank_clique", "members": cluster_a})

    cluster_b = ids_by_type["BANK"][6:9] + ids_by_type["CORPORATION"][200:205] + ids_by_type["FUND"][:3]
    for a in range(len(cluster_b)):
        for b in range(a + 1, len(cluster_b)):
            if rng.random() < 0.5:                  # sparser web, still one-directional
                eb.add(cluster_b[a], cluster_b[b], "COUNTERPARTY_TO")
    manifest["counterparty_clusters"].append({"name": "mixed_web", "members": cluster_b})

    # ---- (7) TEMPORAL / EXPIRED STAKES -------------------------------------
    # Historical OWNS/CONTROLS stakes later divested (EFFECTIVE_END not NULL) so
    # "who controlled X as of date D" works. Uses non-reserved owners/targets.
    expired_specs = [
        ("PERSON_0050", "CORP_0100", "OWNS", 45, date(2010, 1, 1), date(2018, 6, 30)),
        ("PERSON_0051", "CORP_0101", "OWNS", 55, date(2011, 3, 1), date(2019, 12, 31)),
        ("CORP_0102", "CORP_0103", "OWNS", 70, date(2012, 1, 1), date(2020, 1, 1)),
        ("FUND_0010", "CORP_0104", "OWNS", 33, date(2013, 7, 1), date(2021, 7, 1)),
        ("PERSON_0052", "CORP_0105", "CONTROLS", None, date(2009, 1, 1), date(2017, 1, 1)),
        ("BANK_0010", "CORP_0106", "CONTROLS", None, date(2014, 1, 1), date(2022, 1, 1)),
    ]
    for (s, d, et, p, es, ee) in expired_specs:
        eb.add(s, d, et, pct=p, eff_start=es, eff_end=ee)
        manifest["expired_edges"].append({"src": s, "dst": d, "type": et,
                                          "start": es.isoformat(), "end": ee.isoformat()})

    # ---- BACKGROUND OWNERSHIP + CONTROL (realistic volume/clustering) -------
    # Random OWNS from parties to NON-reserved legal entities, plus some CONTROLS.
    owners = (ids_by_type["NATURAL_PERSON"][12:] + ids_by_type["FUND"] +
              ids_by_type["CORPORATION"][40:] + ids_by_type["BANK"])
    ownable = [c for c in (ids_by_type["CORPORATION"] + ids_by_type["FUND"] +
                           ids_by_type["TRUST"] + ids_by_type["BANK"])
               if c not in reserved_dst]
    for _ in range(220):
        s = rng.choice(owners)
        d = rng.choice(ownable)
        if s == d:
            continue
        pct = rng.choice([5, 10, 15, 20, 25, 33, 40, 51, 75, 100])
        # Most currently valid; a minority carry only a start date.
        es = START if rng.random() < 0.4 else None
        eb.add(s, d, "OWNS", pct=pct, eff_start=es)
    for _ in range(50):
        s = rng.choice(owners)
        d = rng.choice(ownable)
        if s != d:
            eb.add(s, d, "CONTROLS")

    return eb.edges, manifest


def _take(pool, used, n, rng):
    """Deterministically pick n unused ids from pool (marks them used)."""
    out = []
    for c in pool:
        if c not in used:
            out.append(c)
            used.add(c)
            if len(out) == n:
                break
    return out


# =============================================================================
# EFFECTIVE-OWNERSHIP (multiplicative, SUM OVER SIMPLE PATHS) - for validation
# =============================================================================
def _owns_adj(edges):
    adj = defaultdict(list)
    for e in edges:
        if e["EDGE_TYPE"] == "OWNS":
            adj[e["SRC_ID"]].append((e["DST_ID"], e["PROPS"]["pct"]))
    return adj


def enumerate_paths(source, target, edges):
    """Return list of per-path effective % (product of pct/100 along each simple
    path from source to target), summed by the caller for effective ownership."""
    adj = _owns_adj(edges)
    results = []

    def dfs(node, acc, visited):
        for (nxt, pct) in adj.get(node, []):
            if nxt in visited:      # simple paths only -> cycle-safe
                continue
            f = acc * (pct / 100.0)
            if nxt == target:
                results.append(f * 100.0)
            else:
                dfs(nxt, f, visited | {nxt})

    dfs(source, 1.0, {source})
    return results


def compute_effective_ownership(source, target, edges):
    return sum(enumerate_paths(source, target, edges))


# =============================================================================
# IN-PYTHON VALIDATION (fail loudly BEFORE any write)
# =============================================================================
def validate(nodes, edges, id_type, manifest):
    errors = []
    node_ids = set()

    # ID uniqueness + allowed node types.
    for n in nodes:
        if n["NODE_ID"] in node_ids:
            errors.append(f"duplicate NODE_ID {n['NODE_ID']}")
        node_ids.add(n["NODE_ID"])
        if n["NODE_TYPE"] not in ALLOWED_NODE_TYPES:
            errors.append(f"bad NODE_TYPE {n['NODE_TYPE']} on {n['NODE_ID']}")

    edge_ids = set()
    for e in edges:
        if e["EDGE_ID"] in edge_ids:
            errors.append(f"duplicate EDGE_ID {e['EDGE_ID']}")
        edge_ids.add(e["EDGE_ID"])
        et = e["EDGE_TYPE"]
        if et == "HAS_UBO":
            errors.append("HAS_UBO must NOT be generated (inferred in Phase 4)")
            continue
        if et not in ALLOWED_EDGE_TYPES:
            errors.append(f"bad EDGE_TYPE {et} on {e['EDGE_ID']}")
            continue
        # Orphan check.
        if e["SRC_ID"] not in node_ids:
            errors.append(f"orphan SRC_ID {e['SRC_ID']} on {e['EDGE_ID']}")
        if e["DST_ID"] not in node_ids:
            errors.append(f"orphan DST_ID {e['DST_ID']} on {e['EDGE_ID']}")
        # Domain/range.
        src_ok, dst_ok = RELATION_DOMAIN_RANGE[et]
        st, dt = id_type.get(e["SRC_ID"]), id_type.get(e["DST_ID"])
        if st not in src_ok:
            errors.append(f"{et} src type {st} ({e['SRC_ID']}) violates domain")
        if dt not in dst_ok:
            errors.append(f"{et} dst type {dt} ({e['DST_ID']}) violates range")
        # OWNS.pct numeric in (0, 100].
        if et == "OWNS":
            pct = (e["PROPS"] or {}).get("pct")
            if not isinstance(pct, (int, float)) or not (0.0 < pct <= 100.0):
                errors.append(f"OWNS {e['EDGE_ID']} has bad pct {pct!r}")

    # Documented minimum showcase structures.
    crossing = [c for c in manifest["ubo_chains"] if c["crosses_threshold"]]
    below = [c for c in manifest["ubo_chains"] if not c["crosses_threshold"]]
    if len(crossing) < 3:
        errors.append(f"need >=3 UBO chains crossing 25%, have {len(crossing)}")
    if len(below) < 2:
        errors.append(f"need >=2 sub-25% chains, have {len(below)}")
    if len(manifest["cycles"]) < 3:
        errors.append(f"need >=3 cycles, have {len(manifest['cycles'])}")
    if len([d for d in manifest["diamonds"] if d["path_count"] >= 2]) < 2:
        errors.append("need >=2 multi-path diamonds")
    if len(manifest["expired_edges"]) < 1:
        errors.append("need a non-empty expired-edge (temporal) set")

    return errors


# =============================================================================
# BULK LOAD (Snowpark; idempotent truncate-then-load; edges cleared first)
# =============================================================================
def load(session, nodes, edges):
    # Imported here so the pure-generation/validation logic above has no hard
    # Snowpark dependency (lets the generator run/validate outside Snowflake).
    from snowflake.snowpark.types import (StructType, StructField, StringType,
                                          VariantType, DateType)

    node_schema = StructType([
        StructField("NODE_ID", StringType()),
        StructField("NODE_TYPE", StringType()),
        StructField("NAME", StringType()),
        StructField("PROPS", VariantType()),   # Snowpark serializes dict -> VARIANT
    ])
    edge_schema = StructType([
        StructField("EDGE_ID", StringType()),
        StructField("SRC_ID", StringType()),
        StructField("DST_ID", StringType()),
        StructField("EDGE_TYPE", StringType()),
        StructField("PROPS", VariantType()),
        StructField("EFFECTIVE_START", DateType()),
        StructField("EFFECTIVE_END", DateType()),
    ])

    node_rows = [(n["NODE_ID"], n["NODE_TYPE"], n["NAME"], n["PROPS"]) for n in nodes]
    edge_rows = [(e["EDGE_ID"], e["SRC_ID"], e["DST_ID"], e["EDGE_TYPE"],
                  e["PROPS"], e["EFFECTIVE_START"], e["EFFECTIVE_END"]) for e in edges]

    # Idempotent: clear edges first, then nodes (referential sanity), then load.
    session.sql(f"TRUNCATE TABLE IF EXISTS {FQ_EDGE}").collect()
    session.sql(f"TRUNCATE TABLE IF EXISTS {FQ_NODE}").collect()

    # column_order="name" matches by column name so KG_*.TS_INGESTED keeps its
    # DEFAULT CURRENT_TIMESTAMP() (we do not supply it). Bulk write, not row-by-row.
    session.create_dataframe(node_rows, schema=node_schema) \
        .write.mode("append").save_as_table(FQ_NODE, column_order="name")
    session.create_dataframe(edge_rows, schema=edge_schema) \
        .write.mode("append").save_as_table(FQ_EDGE, column_order="name")


def get_session():
    """Prefer the active in-Snowflake session; fall back to a named connection.
    Never hardcodes credentials."""
    try:
        from snowflake.snowpark.context import get_active_session
        return get_active_session()
    except Exception:
        from snowflake.snowpark import Session
        return Session.builder.config("connection_name", CONNECTION_NAME).create()


# =============================================================================
# MANIFEST RENDERING
# =============================================================================
def render_manifest(nodes, edges, manifest) -> str:
    type_counts = defaultdict(int)
    for n in nodes:
        type_counts[n["NODE_TYPE"]] += 1
    edge_counts = defaultdict(int)
    for e in edges:
        edge_counts[e["EDGE_TYPE"]] += 1

    lines = []
    lines.append("# Phase 3 - Generation Manifest (deterministic, RANDOM_SEED=%d)" % RANDOM_SEED)
    lines.append("")
    lines.append("Auto-generated by `03_generate_data.py`. IDs and numbers are stable across runs.")
    lines.append("Use these known-correct effective-ownership figures to write demo Q&A.")
    lines.append("")
    lines.append("## Counts")
    lines.append(f"- Nodes: {len(nodes)}  |  Edges: {len(edges)}")
    lines.append("- Nodes by type: " + ", ".join(f"{k}={type_counts[k]}" for k in sorted(type_counts)))
    lines.append("- Edges by type: " + ", ".join(f"{k}={edge_counts[k]}" for k in sorted(edge_counts)))
    lines.append("  (NOTE: HAS_UBO is intentionally absent - inferred in Phase 4.)")
    lines.append("")
    lines.append("## UBO chains (multiplicative effective ownership)")
    for i, c in enumerate(manifest["ubo_chains"], 1):
        flag = ">=25% (UBO)" if c["crosses_threshold"] else "<25% (below)"
        lines.append(f"- Chain #{i}: {c['person']} -> ... -> {c['target']} "
                     f"({c['levels']} levels) = {c['effective_pct']}% {flag}")
    lines.append("")
    lines.append("## Diamonds (effective ownership = SUM over paths)")
    for i, d in enumerate(manifest["diamonds"], 1):
        flag = ">=25%" if d["crosses_threshold"] else "<25%"
        lines.append(f"- Diamond #{i}: {d['person']} -> {d['target']} via {d['path_count']} paths; "
                     f"per-path {d['per_path_pct']}% -> sum {d['effective_pct']}% {flag}")
    lines.append("")
    lines.append("## Circular ownership (cycle-detection targets)")
    for i, c in enumerate(manifest["cycles"], 1):
        lines.append(f"- Cycle #{i} (len {c['length']}): " + " -> ".join(c["ring"] + [c["ring"][0]]))
    lines.append("")
    lines.append("## Counterparty clusters (symmetric; one directed row per pair)")
    for c in manifest["counterparty_clusters"]:
        lines.append(f"- {c['name']}: {', '.join(c['members'])}")
    lines.append("")
    lines.append("## Guarantees (GUARANTOR_OF)")
    for g in manifest["guarantees"]:
        lines.append(f"- {g['guarantor']} guarantees {g['instrument']}")
    lines.append("")
    lines.append("## Corporate group trees (PARENT_OF)")
    for t in manifest["group_trees"]:
        lines.append(f"- Root {t['root']}: " + ", ".join(f"{s}->{d}" for s, d in t["edges"]))
    lines.append("")
    lines.append("## Temporal / expired stakes (EFFECTIVE_END not NULL)")
    for e in manifest["expired_edges"]:
        lines.append(f"- {e['src']} {e['type']} {e['dst']}  [{e['start']} .. {e['end']}]")
    lines.append("")
    return "\n".join(lines)


# =============================================================================
# MAIN
# =============================================================================
def main(write=True):
    rng = random.Random(RANDOM_SEED)   # single deterministic stream.

    nodes, id_type, ids_by_type = build_nodes(rng)
    edges, manifest = build_edges(rng, id_type, ids_by_type)

    errors = validate(nodes, edges, id_type, manifest)
    print("=" * 70)
    print(f"VALIDATION: {len(nodes)} nodes, {len(edges)} edges")
    if errors:
        print(f"FAILED with {len(errors)} error(s):")
        for e in errors[:50]:
            print("  - " + e)
        print("ABORTING - no data written to Snowflake.")
        sys.exit(1)
    print("PASSED - all contract & showcase-minimum checks satisfied.")
    print("=" * 70)

    manifest_md = render_manifest(nodes, edges, manifest)
    print(manifest_md)
    try:
        with open("03_data_manifest.md", "w") as fh:
            fh.write(manifest_md + "\n")
        print("Manifest written to 03_data_manifest.md")
    except OSError as exc:
        print(f"(manifest file not written: {exc})")

    if not write:
        print("write=False -> skipping Snowflake load (dry run).")
        return

    session = get_session()
    load(session, nodes, edges)
    print(f"LOADED {len(nodes)} nodes into {FQ_NODE} and {len(edges)} edges into {FQ_EDGE}.")


if __name__ == "__main__":
    # `python 03_generate_data.py --dry-run` validates + writes the manifest
    # WITHOUT connecting to Snowflake (useful for offline review).
    main(write="--dry-run" not in sys.argv)
