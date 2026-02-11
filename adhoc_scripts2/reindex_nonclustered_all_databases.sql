/*
    Reindex / Reorganize all non-clustered indexes for every user-defined
    database on the server — without using a cursor.

    Logic:
      - Fragmentation >= @RebuildThreshold  → ALTER INDEX REBUILD
      - Fragmentation >= @ReorgThreshold    → ALTER INDEX REORGANIZE
      - Below @ReorgThreshold               → skipped

    Adjust the two threshold variables to suit your environment.
    Run under an account that has ALTER permissions on every target database.
*/

SET NOCOUNT ON;

DECLARE @RebuildThreshold FLOAT = 30.0;   -- percent fragmentation to REBUILD
DECLARE @ReorgThreshold   FLOAT = 10.0;   -- percent fragmentation to REORGANIZE
DECLARE @SQL              NVARCHAR(MAX) = N'';

/* ------------------------------------------------------------------
   Build a single dynamic-SQL batch that processes every user database.
   sp_MSforeachdb is intentionally avoided; instead we concatenate one
   statement per database so the entire operation is cursor-free.
   ------------------------------------------------------------------ */

SELECT @SQL = @SQL + N'
USE ' + QUOTENAME(d.name) + N';

DECLARE @cmds_' + CAST(d.database_id AS NVARCHAR(10)) + N' NVARCHAR(MAX) = N'''';

SELECT @cmds_' + CAST(d.database_id AS NVARCHAR(10)) + N' = @cmds_' + CAST(d.database_id AS NVARCHAR(10)) + N' +
    CASE
        WHEN ips.avg_fragmentation_in_percent >= ' + CAST(@RebuildThreshold AS NVARCHAR(10)) + N'
            THEN N''ALTER INDEX '' + QUOTENAME(i.name) + N'' ON '' +
                 QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name) +
                 N'' REBUILD WITH (ONLINE = OFF, SORT_IN_TEMPDB = ON);'' + CHAR(13) + CHAR(10)
        WHEN ips.avg_fragmentation_in_percent >= ' + CAST(@ReorgThreshold AS NVARCHAR(10)) + N'
            THEN N''ALTER INDEX '' + QUOTENAME(i.name) + N'' ON '' +
                 QUOTENAME(s.name) + N''.'' + QUOTENAME(t.name) +
                 N'' REORGANIZE;'' + CHAR(13) + CHAR(10)
        ELSE N''''
    END
FROM sys.dm_db_index_physical_stats(DB_ID(), NULL, NULL, NULL, N''LIMITED'') AS ips
INNER JOIN sys.indexes   AS i ON ips.object_id = i.object_id AND ips.index_id = i.index_id
INNER JOIN sys.tables    AS t ON i.object_id   = t.object_id
INNER JOIN sys.schemas   AS s ON t.schema_id   = s.schema_id
WHERE i.type_desc     = N''NONCLUSTERED''
  AND i.is_disabled   = 0
  AND ips.index_id    > 0
  AND ips.page_count  > 1000          -- skip tiny indexes
  AND ips.avg_fragmentation_in_percent >= ' + CAST(@ReorgThreshold AS NVARCHAR(10)) + N';

EXEC sp_executesql @cmds_' + CAST(d.database_id AS NVARCHAR(10)) + N';
'
FROM sys.databases AS d
WHERE d.database_id > 4               -- exclude master, tempdb, model, msdb
  AND d.state_desc  = N'ONLINE'
  AND d.is_read_only = 0;

/* ------------------------------------------------------------------
   Execute the assembled batch.
   ------------------------------------------------------------------ */
IF @SQL <> N''
BEGIN
    PRINT '-- Beginning non-clustered index maintenance across all user databases';
    EXEC sp_executesql @SQL;
    PRINT '-- Non-clustered index maintenance complete';
END
ELSE
BEGIN
    PRINT '-- No user databases found to process.';
END
