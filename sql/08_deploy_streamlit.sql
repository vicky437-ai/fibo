/* ============================================================================
   08_deploy_streamlit.sql
   ----------------------------------------------------------------------------
   Project      : Ontology on Snowflake POC — Financial Services
   Phase        : 8 (Part C deploy) — deploy the Streamlit-in-Snowflake demo UI.
   Purpose      : Stage streamlit_ownership_app.py and create the STREAMLIT
                  object ONTOLOGY_POC.APP.OWNERSHIP_DEMO that runs it.
   Dependencies : 06_semantic_views.sql, 07_create_agent.sql (the app talks to
                  the agent and reads L3), and the app file uploaded to a stage.
   Execution    : Run via CoCo against `ssis_poc`. Idempotent where possible.
   Guardrails   : GA. Fully-qualified. App uses get_active_session() (no creds).

   -- VERIFY: CREATE STREAMLIT grammar (ROOT_LOCATION / MAIN_FILE /
   --         QUERY_WAREHOUSE / TITLE) against the current docs:
   --   https://docs.snowflake.com/en/sql-reference/sql/create-streamlit
   --   https://docs.snowflake.com/en/developer-guide/streamlit/create-streamlit-ui
   ============================================================================ */

USE ROLE      ONTOLOGY_POC_ROLE;
USE WAREHOUSE ONTOLOGY_POC_WH;
USE SCHEMA    ONTOLOGY_POC.APP;


/* ----------------------------------------------------------------------------
   8.1  Stage to hold the app file.
   ---------------------------------------------------------------------------- */
CREATE STAGE IF NOT EXISTS ONTOLOGY_POC.APP.STREAMLIT_STAGE
  DIRECTORY = (ENABLE = TRUE)
  COMMENT = 'Holds the Streamlit-in-Snowflake app file(s) for the ownership demo.';


/* ----------------------------------------------------------------------------
   8.2  Upload the app file to the stage.
   Option A — SnowSQL / CLI PUT (from the machine holding the file):
     PUT file:///Users/squadron/Projects/FIBO/streamlit_ownership_app.py
       @ONTOLOGY_POC.APP.STREAMLIT_STAGE
       AUTO_COMPRESS=FALSE OVERWRITE=TRUE;
   Option B — Snowsight: Data » Databases » ONTOLOGY_POC » APP » Stages »
     STREAMLIT_STAGE » + Files » upload streamlit_ownership_app.py.
   Confirm:
     LIST @ONTOLOGY_POC.APP.STREAMLIT_STAGE;
   ---------------------------------------------------------------------------- */


/* ----------------------------------------------------------------------------
   8.3  Create the Streamlit object.
   MAIN_FILE must match the uploaded file name; ROOT_LOCATION is the stage path
   containing it. QUERY_WAREHOUSE runs the app's SQL (agent calls + L3 queries).
   ---------------------------------------------------------------------------- */
CREATE OR REPLACE STREAMLIT ONTOLOGY_POC.APP.OWNERSHIP_DEMO
  ROOT_LOCATION = '@ONTOLOGY_POC.APP.STREAMLIT_STAGE'
  MAIN_FILE     = 'streamlit_ownership_app.py'
  QUERY_WAREHOUSE = ONTOLOGY_POC_WH
  -- -- VERIFY: TITLE clause name/support in the current CREATE STREAMLIT grammar.
  TITLE = 'Beneficial Ownership Assistant'
  COMMENT = 'Ontology on Snowflake POC demo UI: agent chat + deterministic ownership explorer.';

-- Grant demo users access to run the app (adjust role as needed).
-- GRANT USAGE ON STREAMLIT ONTOLOGY_POC.APP.OWNERSHIP_DEMO TO ROLE ONTOLOGY_POC_ROLE;


/* ----------------------------------------------------------------------------
   8.4  Verify / open.
   ---------------------------------------------------------------------------- */
-- SHOW STREAMLITS IN SCHEMA ONTOLOGY_POC.APP;
-- Open in Snowsight: Projects » Streamlit » OWNERSHIP_DEMO.
-- NOTE: the app imports streamlit, pandas, snowflake.snowpark, and (inside SiS)
--       `_snowflake`. pandas/streamlit/snowpark are in the SiS default
--       environment; no extra packages required.


/* ============================================================================
   WHAT RAN (summary)
   - Stage:     ONTOLOGY_POC.APP.STREAMLIT_STAGE
   - Streamlit: ONTOLOGY_POC.APP.OWNERSHIP_DEMO (MAIN_FILE streamlit_ownership_app.py)
   ============================================================================ */
