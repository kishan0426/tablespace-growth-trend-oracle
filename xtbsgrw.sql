
CREATE OR REPLACE PROCEDURE monitor_tablespace_growth
(
    p_days IN NUMBER DEFAULT 30
)
AS
    l_html CLOB;

    PROCEDURE add_line(p_text VARCHAR2) IS
    BEGIN
        DBMS_LOB.WRITEAPPEND(
            l_html,
            LENGTH(p_text),
            p_text
        );
    END;

BEGIN
    DBMS_LOB.CREATETEMPORARY(l_html, TRUE);

    add_line('<html><head>');
    add_line('<title>Oracle Tablespace Growth Report</title>');

    add_line('<script src="https://cdn.jsdelivr.net/npm/chart.js"></script>');

    add_line('<style>
    body {font-family:Arial;margin:25px;background:#f4f6f9;}
    h2 {color:#17365d;}
    table {border-collapse:collapse;width:100%;background:white;}
    th {background:#17365d;color:white;padding:10px;}
    td {border:1px solid #ddd;padding:8px;text-align:center;}
    .critical {color:red;font-weight:bold;}
    .fast {color:#e67e22;font-weight:bold;}
    </style>');

    add_line('</head><body>');

    add_line('<h2>Oracle Tablespace Growth Monitoring</h2>');

    add_line('<p>Historical period: ' ||
             TO_CHAR(p_days) || ' days</p>');

    add_line('<h3>Tablespace Growth Summary</h3>');

    add_line('<table><tr>
    <th>Tablespace</th>
    <th>Current Used GB</th>
    <th>Allocated GB</th>
    <th>Growth GB</th>
    <th>Daily Growth GB</th>
    <th>Growth %</th>
    <th>Used %</th>
    <th>Status</th>
    </tr>');

    FOR r IN
    (
        WITH daily_usage AS
        (
            SELECT
                h.tablespace_id,
                t.name tablespace_name,
                TRUNC(s.begin_interval_time) snap_date,

                MAX(h.tablespace_usedsize * t.block_size)
                    / POWER(1024,3) used_gb,

                MAX(h.tablespace_size * t.block_size)
                    / POWER(1024,3) allocated_gb

            FROM dba_hist_tbspc_space_usage h

            JOIN dba_hist_snapshot s
              ON h.snap_id = s.snap_id
             AND h.dbid = s.dbid
             AND h.instance_number = s.instance_number

            JOIN dba_tablespaces t
              ON h.tablespace_id = t.ts#

            WHERE s.begin_interval_time >=
                  SYSDATE - p_days

            GROUP BY
                h.tablespace_id,
                t.name,
                t.block_size,
                TRUNC(s.begin_interval_time)
        ),
        summary AS
        (
            SELECT
                tablespace_id,
                tablespace_name,

                MIN(used_gb) KEEP
                (DENSE_RANK FIRST ORDER BY snap_date)
                    first_used,

                MAX(used_gb) KEEP
                (DENSE_RANK LAST ORDER BY snap_date)
                    last_used,

                MAX(allocated_gb) KEEP
                (DENSE_RANK LAST ORDER BY snap_date)
                    allocated,

                MIN(snap_date) first_date,
                MAX(snap_date) last_date

            FROM daily_usage

            GROUP BY tablespace_id, tablespace_name
        )
        SELECT
            tablespace_name,
            ROUND(last_used,2) current_used,
            ROUND(allocated,2) allocated,
            ROUND(last_used-first_used,2) growth,

            ROUND(
                (last_used-first_used) /
                NULLIF(last_date-first_date,0),2
            ) daily_growth,

            ROUND(
                (last_used-first_used) /
                NULLIF(first_used,0)*100,2
            ) growth_pct,

            ROUND(
                last_used/NULLIF(allocated,0)*100,2
            ) used_pct

        FROM summary
        ORDER BY growth DESC
    )
    LOOP

        add_line(
            '<tr><td>' || r.tablespace_name ||
            '</td><td>' || r.current_used ||
            '</td><td>' || r.allocated ||
            '</td><td>' || r.growth ||
            '</td><td>' || r.daily_growth ||
            '</td><td>' || r.growth_pct ||
            '</td><td>' || r.used_pct ||
            '</td><td>' ||

            CASE
                WHEN r.used_pct >= 90 THEN
                    '<span class="critical">CRITICAL</span>'
                WHEN r.used_pct >= 80 THEN
                    '<span class="fast">WARNING</span>'
                WHEN r.daily_growth > 1 THEN
                    'FAST GROWING'
                ELSE
                    'NORMAL / SLOW'
            END ||

            '</td></tr>'
        );

    END LOOP;

    add_line('</table>');

    add_line('<h3>Daily Tablespace Growth Trend</h3>');
    add_line('<canvas id="growthChart"></canvas>');

    DECLARE
        l_labels CLOB;
        l_datasets CLOB;
        l_first BOOLEAN := TRUE;
    BEGIN
        DBMS_LOB.CREATETEMPORARY(l_labels, TRUE);
        DBMS_LOB.CREATETEMPORARY(l_datasets, TRUE);

        add_line('<script>');

        add_line('const labels = [');

        FOR d IN
        (
            SELECT DISTINCT TRUNC(s.begin_interval_time) snap_date
            FROM dba_hist_tbspc_space_usage h
            JOIN dba_hist_snapshot s
              ON h.snap_id=s.snap_id
             AND h.dbid=s.dbid
             AND h.instance_number=s.instance_number
            WHERE s.begin_interval_time >= SYSDATE-p_days
            ORDER BY snap_date
        )
        LOOP
            IF NOT l_first THEN
                DBMS_LOB.WRITEAPPEND(l_labels,1,',');
            END IF;

            DBMS_LOB.WRITEAPPEND(
                l_labels,
                LENGTH('"' || TO_CHAR(d.snap_date,'YYYY-MM-DD') || '"'),
                '"' || TO_CHAR(d.snap_date,'YYYY-MM-DD') || '"'
            );

            l_first := FALSE;
        END LOOP;

        add_line(DBMS_LOB.SUBSTR(l_labels,32767,1));
        add_line('];');

        add_line('const datasets = [');

        l_first := TRUE;

        FOR t IN
        (
            SELECT DISTINCT ts.name tablespace_name
            FROM dba_hist_tbspc_space_usage h
            JOIN dba_hist_snapshot s
              ON h.snap_id=s.snap_id
             AND h.dbid=s.dbid
             AND h.instance_number=s.instance_number
            JOIN dba_tablespaces ts
              ON h.tablespace_id=ts.ts#
            WHERE s.begin_interval_time >= SYSDATE-p_days
            ORDER BY ts.name
        )
        LOOP
            IF NOT l_first THEN
                add_line(',');
            END IF;

            add_line('{label:"' ||
                REPLACE(t.tablespace_name,'"','\"') ||
                '",data:[');

            DECLARE
                l_data_first BOOLEAN := TRUE;
            BEGIN
                FOR d IN
                (
                    SELECT
                        TRUNC(s.begin_interval_time) snap_date,
                        ROUND(
                            MAX(h.tablespace_usedsize *
                                ts.block_size)/POWER(1024,3),2
                        ) used_gb
                    FROM dba_hist_tbspc_space_usage h
                    JOIN dba_hist_snapshot s
                      ON h.snap_id=s.snap_id
                     AND h.dbid=s.dbid
                     AND h.instance_number=s.instance_number
                    JOIN dba_tablespaces ts
                      ON h.tablespace_id=ts.ts#
                    WHERE s.begin_interval_time >= SYSDATE-p_days
                      AND ts.name=t.tablespace_name
                    GROUP BY TRUNC(s.begin_interval_time)
                    ORDER BY snap_date
                )
                LOOP
                    IF NOT l_data_first THEN
                        add_line(',');
                    END IF;

                    add_line(TO_CHAR(d.used_gb,'FM999999990.00',
                              'NLS_NUMERIC_CHARACTERS=''.,'''));

                    l_data_first := FALSE;
                END LOOP;
            END;

            add_line(']}');
            l_first := FALSE;
        END LOOP;

        add_line('];');

        add_line(q'[
        new Chart(document.getElementById("growthChart"), {
          type: "line",
          data: {
            labels: labels,
            datasets: datasets
          },
          options: {
            responsive: true,
            interaction: { intersect: false, mode: "index" },
            scales: {
              y: { title: { display:true, text:"Used Space (GB)" } },
              x: { title: { display:true, text:"Date" } }
            }
          }
        });
        ]');

        add_line('</script>');

        DBMS_LOB.FREETEMPORARY(l_labels);
        DBMS_LOB.FREETEMPORARY(l_datasets);
    END;

    add_line('</body></html>');

    DBMS_OUTPUT.PUT_LINE(
        'HTML report generated. HTML length: ' ||
        DBMS_LOB.GETLENGTH(l_html)
    );

    -- Print HTML in chunks for SQL Developer output
    DECLARE
        l_pos NUMBER := 1;
        l_len NUMBER := DBMS_LOB.GETLENGTH(l_html);
    BEGIN
        WHILE l_pos <= l_len LOOP
            DBMS_OUTPUT.PUT_LINE(
                DBMS_LOB.SUBSTR(l_html, 30000, l_pos)
            );
            l_pos := l_pos + 30000;
        END LOOP;
    END;

    DBMS_LOB.FREETEMPORARY(l_html);

EXCEPTION
    WHEN OTHERS THEN
        IF DBMS_LOB.ISTEMPORARY(l_html) = 1 THEN
            DBMS_LOB.FREETEMPORARY(l_html);
        END IF;
        RAISE;
END monitor_tablespace_growth;
/

SET SERVEROUTPUT ON SIZE UNLIMITED;

EXEC monitor_tablespace_growth(30);
