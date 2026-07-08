# =============================================================================
# streamlit_ownership_app.py
# -----------------------------------------------------------------------------
# Project : Ontology on Snowflake POC - Financial Services
# Phase   : 8 (Part C) - Streamlit-in-Snowflake demo UI over the Cortex Agent
#           FIBO_OWNERSHIP_AGENT + the L3 ownership graph.
# Runs    : INSIDE Snowflake (Streamlit-in-Snowflake). Uses get_active_session()
#           - no external credentials, no browser localStorage/sessionStorage.
#           All UI state lives in st.session_state.
#
# Three panels:
#   1. Chat - natural-language questions routed to FIBO_OWNERSHIP_AGENT.
#      Parses responses for `system_execute_sql` (fallback
#      `cortex_analyst_text_to_sql`), shows the answer + generated SQL + result.
#      Degrades gracefully to deterministic L3 SQL if the agent is unreachable.
#   2. Ownership explorer - deterministic direct-SQL view (always works):
#      direct owners (KG_EDGE OWNS), effective owners (OWNERSHIP_CLOSURE),
#      and UBOs (INFERRED_EDGE) for a chosen entity.
#   3. "Why not a star schema?" - canned signature questions as buttons.
#
# -- VERIFY: the in-SiS Cortex Agent call. This app uses the documented
#    `_snowflake.send_snow_api_request(...)` REST bridge to the agents :run
#    endpoint. Confirm the method/path/body and the response event shape against
#    the current docs before the demo:
#    https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents-run
#    Any failure in that path is caught and the app falls back to direct SQL.
# =============================================================================

import json
import re

import pandas as pd
import streamlit as st
from snowflake.snowpark.context import get_active_session

# _snowflake is only available inside Streamlit-in-Snowflake; guard the import so
# the module still loads (and the direct-SQL panels still work) if it is absent.
try:
    import _snowflake  # noqa: F401
    _HAS_SNOWFLAKE_BRIDGE = True
except Exception:
    _HAS_SNOWFLAKE_BRIDGE = False

session = get_active_session()

DB = "ONTOLOGY_POC"
AGENT_DB = DB
AGENT_SCHEMA = "L5_AGENT"
AGENT_NAME = "FIBO_OWNERSHIP_AGENT"
# -- VERIFY: agents :run REST path.
AGENT_RUN_PATH = f"/api/v2/databases/{AGENT_DB}/schemas/{AGENT_SCHEMA}/agents/{AGENT_NAME}:run"

_ID_RE = re.compile(r"\b([A-Z]{3,10}_\d{3,4})\b")   # e.g. CORP_0003, PERSON_0012


# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
def valid_entity_id(entity_id: str) -> bool:
    """Only allow simple UPPER_SNAKE ids (guards the direct-SQL string-building)."""
    return bool(re.fullmatch(r"[A-Z]{3,12}_\d{1,6}", entity_id or ""))


def run_sql(sql: str) -> pd.DataFrame:
    return session.sql(sql).to_pandas()


def _walk_collect(obj, texts, sqls):
    """Tolerantly walk an agent response (shape varies by version) collecting
    answer text and any generated SQL from `system_execute_sql` /
    `cortex_analyst_text_to_sql` blocks."""
    if isinstance(obj, dict):
        # answer text
        if obj.get("type") == "text" and isinstance(obj.get("text"), str):
            texts.append(obj["text"])
        elif isinstance(obj.get("text"), str) and "type" not in obj:
            texts.append(obj["text"])
        # generated SQL: prefer system_execute_sql, fallback analyst tool block
        for key in ("system_execute_sql", "cortex_analyst_text_to_sql"):
            block = obj.get(key)
            if isinstance(block, dict):
                stmt = block.get("sql") or block.get("statement") or block.get("query")
                if isinstance(stmt, str):
                    sqls.append(stmt)
        for k in ("sql", "statement"):
            if isinstance(obj.get(k), str) and obj.get(k).strip().lower().startswith("select"):
                sqls.append(obj[k])
        for v in obj.values():
            _walk_collect(v, texts, sqls)
    elif isinstance(obj, list):
        for v in obj:
            _walk_collect(v, texts, sqls)


def _parse_agent_response(raw):
    """Return (answer_text, generated_sql) from a raw agent response."""
    data = raw
    if isinstance(raw, str):
        # Response may be SSE ("data: {...}\n\n") or a JSON string.
        chunks = []
        for line in raw.splitlines():
            line = line.strip()
            if line.startswith("data:"):
                line = line[len("data:"):].strip()
            if not line or line == "[DONE]":
                continue
            try:
                chunks.append(json.loads(line))
            except Exception:
                pass
        data = chunks if chunks else raw
    texts, sqls = [], []
    _walk_collect(data, texts, sqls)
    answer = "\n".join(t for t in texts if t).strip()
    gen_sql = sqls[-1] if sqls else None
    return answer, gen_sql


def call_agent(prompt: str):
    """Call FIBO_OWNERSHIP_AGENT via the SiS REST bridge. Returns
    (answer_text, generated_sql). Raises on any failure so the caller can fall
    back to direct SQL."""
    if not _HAS_SNOWFLAKE_BRIDGE:
        raise RuntimeError("Cortex Agent REST bridge (_snowflake) not available in this environment.")
    body = {
        "messages": [
            {"role": "user", "content": [{"type": "text", "text": prompt}]}
        ]
    }
    # -- VERIFY: send_snow_api_request signature (method, path, headers, params,
    # -- body, request_guid, timeout_ms) against the current SiS docs.
    resp = _snowflake.send_snow_api_request(
        "POST",
        AGENT_RUN_PATH,
        {},                       # headers
        {},                       # query params
        body,                     # body
        None,                     # request guid
        60000,                    # timeout ms
    )
    status = resp.get("status") if isinstance(resp, dict) else None
    if status is not None and int(status) >= 400:
        raise RuntimeError(f"Agent call failed (HTTP {status}): {resp.get('content')}")
    content = resp.get("content") if isinstance(resp, dict) else resp
    if isinstance(content, (dict, list)):
        return _parse_agent_response(content)
    return _parse_agent_response(content if isinstance(content, str) else json.dumps(resp))


def direct_sql_fallback(prompt: str):
    """Deterministic answer when the agent is unreachable. Routes on keywords +
    any entity id in the prompt to a known-good L3 query. Returns
    (answer_text, sql, dataframe)."""
    ids = _ID_RE.findall(prompt.upper())
    target = next((i for i in ids if valid_entity_id(i)), None)
    p = prompt.lower()
    if target and any(w in p for w in ("beneficial", "ubo", "ultimate", "really control")):
        sql = (
            "SELECT ie.DST_ID AS ubo_person_id, n.NAME AS ubo_name, ie.EFFECTIVE_PCT "
            f"FROM {DB}.L3_VIEWS.INFERRED_EDGE ie "
            f"JOIN {DB}.L1_PHYSICAL.KG_NODE n ON n.NODE_ID = ie.DST_ID "
            f"WHERE ie.EDGE_TYPE = 'HAS_UBO' AND ie.SRC_ID = '{target}' "
            "ORDER BY ie.EFFECTIVE_PCT DESC"
        )
        return (f"Beneficial owners (>= 25% effective) of {target}:", sql, run_sql(sql))
    if target and any(w in p for w in ("effective", "look-through", "indirect", "ultimate ownership")):
        sql = (
            "SELECT oc.OWNER_ID, n.NAME AS owner_name, oc.EFFECTIVE_PCT, oc.PATH_COUNT "
            f"FROM {DB}.L3_VIEWS.OWNERSHIP_CLOSURE oc "
            f"JOIN {DB}.L1_PHYSICAL.KG_NODE n ON n.NODE_ID = oc.OWNER_ID "
            f"WHERE oc.TARGET_ID = '{target}' ORDER BY oc.EFFECTIVE_PCT DESC"
        )
        return (f"Effective (look-through) owners of {target}:", sql, run_sql(sql))
    if target:
        sql = (
            "SELECT e.SRC_ID AS owner_id, n.NAME AS owner_name, e.PROPS:pct::number AS direct_pct "
            f"FROM {DB}.L1_PHYSICAL.KG_EDGE e "
            f"JOIN {DB}.L1_PHYSICAL.KG_NODE n ON n.NODE_ID = e.SRC_ID "
            f"WHERE e.EDGE_TYPE = 'OWNS' AND e.DST_ID = '{target}'"
        )
        return (f"Direct shareholders of {target}:", sql, run_sql(sql))
    return (
        "I could not reach the agent and found no entity id (e.g. CORP_0003) in the question. "
        "Try the Ownership Explorer tab, or include an entity id.",
        None, None,
    )


# -----------------------------------------------------------------------------
# UI
# -----------------------------------------------------------------------------
st.set_page_config(page_title="Beneficial Ownership Assistant", page_icon="🔎", layout="wide")
st.title("🔎 Beneficial Ownership Assistant")
st.caption("Ontology on Snowflake POC — FIBO-aligned beneficial ownership & counterparty risk.")

if "messages" not in st.session_state:
    st.session_state.messages = []      # list of (role, text, sql, df)
if "prefill" not in st.session_state:
    st.session_state.prefill = ""

tab_chat, tab_explorer, tab_why = st.tabs(
    ["💬 Ask the agent", "🧭 Ownership explorer", "⭐ Why not a star schema?"]
)

# ---- TAB 1: CHAT ------------------------------------------------------------
with tab_chat:
    st.subheader("Natural-language questions")
    st.write(
        "Ask about **direct** ownership, **effective** (look-through) ownership, "
        "**ultimate beneficial owners**, or the ontology model itself. "
        "The agent routes to the right semantic view."
    )

    # Display conversation history (compatible with older Streamlit — no chat_message).
    for role, text, sql, df in st.session_state.messages:
        prefix = "**You:**" if role == "user" else "**Assistant:**"
        st.markdown(f"{prefix} {text}")
        if sql:
            with st.expander("Show generated SQL"):
                st.code(sql, language="sql")
        if df is not None:
            st.dataframe(df, use_container_width=True)
        st.markdown("---")

    # Input area (text_input + button instead of chat_input).
    col_input, col_btn = st.columns([5, 1])
    with col_input:
        user_input = st.text_input(
            "Your question",
            value=st.session_state.prefill or "",
            placeholder="e.g. Who are the beneficial owners of CORP_0003?",
            key="chat_input_box",
            label_visibility="collapsed",
        )
    with col_btn:
        send_clicked = st.button("Ask")

    prompt = None
    if send_clicked and user_input.strip():
        prompt = user_input.strip()
        st.session_state.prefill = ""
    elif st.session_state.prefill:
        prompt = st.session_state.prefill
        st.session_state.prefill = ""

    if prompt:
        st.session_state.messages.append(("user", prompt, None, None))
        answer, gen_sql, df = "", None, None
        used_fallback = False
        try:
            answer, gen_sql = call_agent(prompt)
            if gen_sql:
                try:
                    df = run_sql(gen_sql)
                except Exception as exc:
                    df = None
                    answer += f"\n\n_(Could not execute the generated SQL: {exc})_"
            if not answer and df is None:
                raise RuntimeError("Empty agent response.")
        except Exception as exc:
            used_fallback = True
            answer, gen_sql, df = direct_sql_fallback(prompt)
            answer = f"**Direct-SQL fallback** (agent unavailable: {exc})\n\n{answer}"
        st.session_state.messages.append(("assistant", answer, gen_sql, df))
        st.experimental_rerun()

# ---- TAB 2: OWNERSHIP EXPLORER (deterministic direct SQL) -------------------
with tab_explorer:
    st.subheader("Ownership explorer (direct SQL over L3 — always works)")
    entity = st.text_input("Entity id", value="CORP_0003", help="e.g. CORP_0003, CORP_0029, CORP_0023")
    if not valid_entity_id(entity):
        st.warning("Enter a valid id like CORP_0003 (UPPER_SNAKE + digits).")
    else:
        c1, c2, c3 = st.columns(3)
        with c1:
            st.markdown("**Direct owners** (KG_EDGE OWNS)")
            try:
                st.dataframe(run_sql(
                    "SELECT e.SRC_ID AS owner_id, n.NAME AS owner_name, e.PROPS:pct::number AS direct_pct "
                    f"FROM {DB}.L1_PHYSICAL.KG_EDGE e "
                    f"JOIN {DB}.L1_PHYSICAL.KG_NODE n ON n.NODE_ID = e.SRC_ID "
                    f"WHERE e.EDGE_TYPE = 'OWNS' AND e.DST_ID = '{entity}' "
                    "ORDER BY direct_pct DESC"
                ), use_container_width=True)
            except Exception as exc:
                st.error(f"Query failed: {exc}")
        with c2:
            st.markdown("**Effective owners** (OWNERSHIP_CLOSURE, Σ over paths)")
            try:
                st.dataframe(run_sql(
                    "SELECT oc.OWNER_ID, n.NAME AS owner_name, oc.EFFECTIVE_PCT, oc.PATH_COUNT "
                    f"FROM {DB}.L3_VIEWS.OWNERSHIP_CLOSURE oc "
                    f"JOIN {DB}.L1_PHYSICAL.KG_NODE n ON n.NODE_ID = oc.OWNER_ID "
                    f"WHERE oc.TARGET_ID = '{entity}' ORDER BY oc.EFFECTIVE_PCT DESC"
                ), use_container_width=True)
            except Exception as exc:
                st.error(f"Query failed: {exc}")
        with c3:
            st.markdown("**Ultimate beneficial owners** (INFERRED_EDGE, ≥ 25%)")
            try:
                st.dataframe(run_sql(
                    "SELECT ie.DST_ID AS ubo_person_id, n.NAME AS ubo_name, ie.EFFECTIVE_PCT "
                    f"FROM {DB}.L3_VIEWS.INFERRED_EDGE ie "
                    f"JOIN {DB}.L1_PHYSICAL.KG_NODE n ON n.NODE_ID = ie.DST_ID "
                    f"WHERE ie.EDGE_TYPE = 'HAS_UBO' AND ie.SRC_ID = '{entity}' "
                    "ORDER BY ie.EFFECTIVE_PCT DESC"
                ), use_container_width=True)
            except Exception as exc:
                st.error(f"Query failed: {exc}")
        st.caption(
            "Direct vs effective is the whole point: a single edge can be < 25% while the "
            "look-through sum across paths crosses 25% (a diamond)."
        )

# ---- TAB 3: WHY NOT A STAR SCHEMA -------------------------------------------
with tab_why:
    st.subheader("Why not a star schema?")
    st.markdown(
        "A star schema answers *direct* joins well but cannot express **multi-hop, "
        "multiplicative, sum-over-paths** effective ownership without bespoke code. "
        "This ontology computes it natively:\n\n"
        "- **Diamond:** `PERSON_0012` reaches `CORP_0029` via two paths (14% + 15%). "
        "Each single path is **< 25%**, but the effective ownership **sums to 29.0%** — "
        "crossing the UBO threshold. A naive single-path query misses this.\n"
        "- **Look-through:** `PERSON_0010` → `CORP_0023` = **40.0%** (two 20% paths add).\n"
        "- **Inferred UBO:** `CORP_0003`'s beneficial owners include `PERSON_0001` at **32.4%**."
    )
    st.write("Load a signature question into the chat:")
    b1, b2 = st.columns(2)
    with b1:
        if st.button("PERSON_0012's effective ownership of CORP_0029?"):
            st.session_state.prefill = "What is PERSON_0012's effective ownership of CORP_0029?"
            st.experimental_rerun()
    with b2:
        if st.button("Who are the beneficial owners of CORP_0003?"):
            st.session_state.prefill = "Who are the beneficial owners of CORP_0003?"
            st.experimental_rerun()
    if st.session_state.prefill:
        st.info("Question queued — open the **💬 Ask the agent** tab to run it.")
