/*
    Reindex / Coalesce all regular (non-IOT) indexes for every user schema
    in the current Oracle database — without using an explicit cursor.

    Oracle equivalents:
      - "Non-clustered index" in SQL Server  →  Regular index in Oracle
        (Index-Organized Tables are Oracle's equivalent of clustered indexes)
      - "REORGANIZE"  →  ALTER INDEX ... COALESCE  (online, lightweight)
      - "REBUILD"     →  ALTER INDEX ... REBUILD   (full rebuild)

    Fragmentation heuristic:
      Oracle does not expose a single "fragmentation %" metric like SQL Server.
      This script uses the ratio of (DEL_LF_ROWS / LF_ROWS) from INDEX_STATS
      as a proxy for fragmentation. Gathering this data requires
      ANALYZE INDEX ... VALIDATE STRUCTURE, which takes a brief lock.

      Alternatively, set p_use_analyze := FALSE to skip per-index analysis
      and simply rebuild/coalesce ALL qualifying indexes unconditionally.

    Logic (when analysis is enabled):
      - Deleted-leaf ratio >= c_rebuild_pct  → ALTER INDEX REBUILD
      - Deleted-leaf ratio >= c_reorg_pct    → ALTER INDEX COALESCE
      - Below c_reorg_pct                    → skipped

    Run under a DBA account or one with ALTER ANY INDEX and ANALYZE ANY privileges.

    NOTE: This script processes all schemas in the CURRENT database (PDB or CDB).
          Oracle does not have the SQL Server concept of multiple databases per
          instance; instead, schemas serve a similar organizational role.
*/

SET SERVEROUTPUT ON SIZE UNLIMITED
SET FEEDBACK OFF

DECLARE
    -- Thresholds (deleted-leaf-row ratio as a percentage)
    c_rebuild_pct   CONSTANT NUMBER := 30;   -- rebuild when >= 30% deleted leaves
    c_reorg_pct     CONSTANT NUMBER := 10;   -- coalesce when >= 10% deleted leaves

    -- Set to FALSE to skip ANALYZE and unconditionally rebuild all indexes
    p_use_analyze   CONSTANT BOOLEAN := TRUE;

    -- Minimum leaf blocks to consider an index worth maintaining
    c_min_leaf_blocks CONSTANT NUMBER := 1000;

    v_sql           VARCHAR2(4000);
    v_del_ratio     NUMBER;
    v_lf_rows       NUMBER;
    v_del_lf_rows   NUMBER;
    v_action        VARCHAR2(20);
    v_count         NUMBER := 0;

    /*
        Build the full list of candidate indexes using a single SQL query
        inside an implicit FOR loop (no explicit CURSOR declaration).
        Filters:
          - Exclude Oracle-maintained schemas (SYS, SYSTEM, etc.)
          - Only NORMAL indexes (skip IOT top, LOB, domain, cluster, etc.)
          - Only VALID, non-UNUSABLE indexes
          - Skip function-based indexes (optional — remove the predicate
            to include them)
    */
BEGIN
    DBMS_OUTPUT.PUT_LINE('-- Beginning non-clustered index maintenance');
    DBMS_OUTPUT.PUT_LINE('-- Rebuild threshold : ' || c_rebuild_pct || '%');
    DBMS_OUTPUT.PUT_LINE('-- Coalesce threshold: ' || c_reorg_pct  || '%');
    DBMS_OUTPUT.PUT_LINE('-- Analyze enabled   : ' || CASE WHEN p_use_analyze THEN 'YES' ELSE 'NO' END);
    DBMS_OUTPUT.PUT_LINE('--');

    FOR idx IN (
        SELECT owner,
               index_name,
               tablespace_name,
               leaf_blocks
          FROM dba_indexes
         WHERE owner NOT IN (
                   'SYS','SYSTEM','OUTLN','DBSNMP','APPQOSSYS',
                   'DBSFWUSER','GGSYS','GSMADMIN_INTERNAL',
                   'LBACSYS','MDSYS','OJVMSYS','OLAPSYS',
                   'ORDDATA','ORDSYS','WMSYS','XDB','CTXSYS',
                   'DVSYS','AUDSYS','REMOTE_SCHEDULER_AGENT'
               )
           AND index_type   = 'NORMAL'
           AND status        = 'VALID'
           AND funcidx_status IS NULL
           AND temporary     = 'N'
           AND partitioned   = 'NO'
         ORDER BY owner, index_name
    )
    LOOP
        v_action := NULL;

        IF p_use_analyze THEN
            ----------------------------------------------------------------
            -- Gather leaf-row statistics for the index.
            -- INDEX_STATS is a single-row session-local view populated
            -- by ANALYZE INDEX ... VALIDATE STRUCTURE.
            ----------------------------------------------------------------
            BEGIN
                EXECUTE IMMEDIATE
                    'ANALYZE INDEX "' || idx.owner || '"."' || idx.index_name
                    || '" VALIDATE STRUCTURE';

                SELECT lf_rows, del_lf_rows
                  INTO v_lf_rows, v_del_lf_rows
                  FROM index_stats;

                -- Skip tiny indexes
                IF v_lf_rows <= c_min_leaf_blocks THEN
                    CONTINUE;
                END IF;

                -- Calculate deleted-leaf ratio
                IF v_lf_rows = 0 THEN
                    v_del_ratio := 0;
                ELSE
                    v_del_ratio := (v_del_lf_rows / v_lf_rows) * 100;
                END IF;

                IF v_del_ratio >= c_rebuild_pct THEN
                    v_action := 'REBUILD';
                ELSIF v_del_ratio >= c_reorg_pct THEN
                    v_action := 'COALESCE';
                END IF;

            EXCEPTION
                WHEN OTHERS THEN
                    DBMS_OUTPUT.PUT_LINE(
                        '-- SKIP (analyze error): ' || idx.owner || '.'
                        || idx.index_name || ' — ' || SQLERRM
                    );
                    CONTINUE;
            END;
        ELSE
            ----------------------------------------------------------------
            -- No analysis — use DBA_INDEXES.LEAF_BLOCKS as a size gate,
            -- then unconditionally rebuild.
            ----------------------------------------------------------------
            IF NVL(idx.leaf_blocks, 0) < c_min_leaf_blocks THEN
                CONTINUE;
            END IF;
            v_action := 'REBUILD';
        END IF;

        ---------------------------------------------------------------
        -- Execute the maintenance action
        ---------------------------------------------------------------
        IF v_action IS NOT NULL THEN
            v_sql := 'ALTER INDEX "' || idx.owner || '"."' || idx.index_name
                     || '" ' || v_action;

            -- Add ONLINE and parallel hints for REBUILD
            IF v_action = 'REBUILD' THEN
                v_sql := v_sql || ' ONLINE PARALLEL';
            END IF;

            BEGIN
                DBMS_OUTPUT.PUT_LINE(v_sql || ';');
                EXECUTE IMMEDIATE v_sql;
                v_count := v_count + 1;
            EXCEPTION
                WHEN OTHERS THEN
                    DBMS_OUTPUT.PUT_LINE(
                        '-- ERROR: ' || idx.owner || '.' || idx.index_name
                        || ' — ' || SQLERRM
                    );
            END;

            -- Reset parallelism back to default after a parallel rebuild
            IF v_action = 'REBUILD' THEN
                BEGIN
                    EXECUTE IMMEDIATE
                        'ALTER INDEX "' || idx.owner || '"."' || idx.index_name
                        || '" NOPARALLEL';
                EXCEPTION
                    WHEN OTHERS THEN NULL;
                END;
            END IF;
        END IF;
    END LOOP;

    DBMS_OUTPUT.PUT_LINE('--');
    DBMS_OUTPUT.PUT_LINE('-- Non-clustered index maintenance complete.');
    DBMS_OUTPUT.PUT_LINE('-- Indexes processed: ' || v_count);
END;
/
