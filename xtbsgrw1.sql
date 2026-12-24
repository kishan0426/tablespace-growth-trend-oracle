
CREATE OR REPLACE PROCEDURE monitor_tablespace_growth
(
    p_days IN NUMBER DEFAULT 30
)
AUTHID DEFINER
AS
    l_count NUMBER := 0;

BEGIN

    IF p_days <= 0 THEN
        RAISE_APPLICATION_ERROR(-20001, 'Days must be greater than zero');
    END IF;

    DBMS_OUTPUT.PUT_LINE(' ');
    DBMS_OUTPUT.PUT_LINE('==========================================================================');
    DBMS_OUTPUT.PUT_LINE('             ORACLE TABLESPACE GROWTH MONITORING REPORT');
    DBMS_OUTPUT.PUT_LINE('             HISTORICAL PERIOD : ' || p_days || ' DAYS');
    DBMS_OUTPUT.PUT_LINE('==========================================================================');

    DBMS_OUTPUT.PUT_LINE(
        RPAD('TABLESPACE',22) ||
        LPAD('USED GB',11) ||
        LPAD('ALLOC GB',11) ||
        LPAD('GROWTH GB',11) ||
        LPAD('DAILY GB',11) ||
        LPAD('GROWTH %',10) ||
        LPAD('USED %',9) ||
        LPAD('STATUS',18)
    );

    DBMS_OUTPUT.PUT_LINE(RPAD('-',103,'-'));

    FOR r IN
    (
        WITH snapshot_data AS
        (
            SELECT
                snap_id,
                dbid,
                MAX(begin_interval_time) begin_interval_time
            FROM SYS.DBA_HIST_SNAPSHOT
            WHERE begin_interval_time >= SYSDATE - p_days
            GROUP BY snap_id, dbid
        ),

        raw_data AS
        (
            SELECT
                h.dbid,
                h.tablespace_id,
                vt.name tablespace_name,
                TRUNC(s.begin_interval_time) snap_date,
                s.begin_interval_time,
                h.snap_id,

                h.tablespace_usedsize * dt.block_size
                    / 1073741824 used_gb,

                h.tablespace_size * dt.block_size
                    / 1073741824 allocated_gb,

                ROW_NUMBER() OVER
                (
                    PARTITION BY
                        h.dbid,
                        h.tablespace_id,
                        TRUNC(s.begin_interval_time)
                    ORDER BY
                        s.begin_interval_time DESC,
                        h.snap_id DESC
                ) rn

            FROM SYS.DBA_HIST_TBSPC_SPACE_USAGE h

            JOIN snapshot_data s
                ON h.snap_id = s.snap_id
                AND h.dbid = s.dbid

            JOIN SYS.V_$TABLESPACE vt
                ON h.tablespace_id = vt.ts#

            JOIN SYS.DBA_TABLESPACES dt
                ON vt.name = dt.tablespace_name

            WHERE s.begin_interval_time >= SYSDATE - p_days
              AND h.dbid = (SELECT dbid FROM SYS.V_$DATABASE)
        ),

        daily_usage AS
        (
            SELECT
                dbid,
                tablespace_id,
                tablespace_name,
                snap_date,
                used_gb,
                allocated_gb
            FROM raw_data
            WHERE rn = 1
        ),

        summary AS
        (
            SELECT
                dbid,
                tablespace_id,
                tablespace_name,

                MIN(used_gb) KEEP
                (
                    DENSE_RANK FIRST
                    ORDER BY snap_date
                ) first_used,

                MAX(used_gb) KEEP
                (
                    DENSE_RANK LAST
                    ORDER BY snap_date
                ) last_used,

                MAX(allocated_gb) KEEP
                (
                    DENSE_RANK LAST
                    ORDER BY snap_date
                ) allocated,

                MIN(snap_date) first_date,
                MAX(snap_date) last_date

            FROM daily_usage

            GROUP BY
                dbid,
                tablespace_id,
                tablespace_name
        )

        SELECT
            tablespace_name,
            ROUND(last_used,2) used_gb,
            ROUND(allocated,2) allocated_gb,

            ROUND(last_used - first_used,2) growth_gb,

            ROUND(
                (last_used - first_used) /
                NULLIF(last_date - first_date,0),
                2
            ) daily_growth,

            ROUND(
                (last_used - first_used) /
                NULLIF(first_used,0) * 100,
                2
            ) growth_pct,

            ROUND(
                last_used /
                NULLIF(allocated,0) * 100,
                2
            ) used_pct

        FROM summary

        ORDER BY growth_gb DESC
    )

    LOOP

        l_count := l_count + 1;

        DBMS_OUTPUT.PUT_LINE(
            RPAD(SUBSTR(r.tablespace_name,1,21),22) ||

            LPAD(TO_CHAR(r.used_gb,'FM999999990.99'),11) ||

            LPAD(TO_CHAR(r.allocated_gb,'FM999999990.99'),11) ||

            LPAD(TO_CHAR(r.growth_gb,'FM999999990.99'),11) ||

            LPAD(TO_CHAR(r.daily_growth,'FM999999990.99'),11) ||

            LPAD(TO_CHAR(r.growth_pct,'FM999990.99'),10) ||

            LPAD(TO_CHAR(r.used_pct,'FM990.99'),9) ||

            LPAD(
                CASE
                    WHEN r.used_pct >= 90 THEN 'CRITICAL'
                    WHEN r.used_pct >= 80 THEN 'WARNING'
                    WHEN r.daily_growth > 1 THEN 'FAST GROWING'
                    WHEN r.daily_growth > 0 THEN 'NORMAL'
                    ELSE 'SLOW / NO GROWTH'
                END,
                18
            )
        );

    END LOOP;

    DBMS_OUTPUT.PUT_LINE(RPAD('-',103,'-'));

    DBMS_OUTPUT.PUT_LINE('TOTAL TABLESPACES REPORTED : ' || l_count);

    DBMS_OUTPUT.PUT_LINE('REPORT COMPLETED SUCCESSFULLY');

    DBMS_OUTPUT.PUT_LINE('==========================================================================');

EXCEPTION
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('ERROR: ' || SQLERRM);
        RAISE;

END monitor_tablespace_growth;
/
