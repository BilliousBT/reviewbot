# SQL Standards

**This is an example.** ReviewBot checks pull requests against one document, and this is a
stand-in for yours. Replace the rules with your own team's. Keep the shape: ReviewBot cites a
section for every finding, so every rule needs a heading a developer can find.

Last updated 2026-01-01.

## Severity

Each rule carries one of three words. ReviewBot uses these and no others.

- **blocker**: the change will not build or deploy, or will damage data. Fix before merge.
- **fix**: a clear deviation a reviewer will ask to change before merge.
- **minor**: worth tidying, not worth holding the PR for.

## General

### Comments

- **fix**: Use block comments `/* ... */` only. No inline `--` comments.
- **fix**: No commented-out code. Version control remembers it.

```sql
-- bad: inline comment
/* good: block comment */
```

### Header blocks

- **fix**: Every procedure starts with a header block before the `SET` options: author, date,
  work item and description. Later edits append to a Modifications list. The original description
  is never rewritten.

```sql
/*
Author:      A. Developer
Date:        2026-01-01
Work item:   12345
Description: Returns the open orders for one customer.

Modifications:
2026-02-01  A. Developer  12400  Added the status filter.
*/
```

### Naming

- **fix**: New procedures are prefixed `usp_`. Never `sp_`, which SQL Server searches in `master`
  first.
- **minor**: Use square brackets only where a name needs them to parse, such as a reserved word or
  a space. Do not bracket every identifier, and do not bracket the name in `CREATE PROCEDURE`.

### Timestamps are UTC

- **fix**: Store timestamps with `GETUTCDATE()` or `SYSUTCDATETIME()`, never `GETDATE()`. Convert
  to local time when displaying.

### SQL projects (SSDT)

- **blocker**: No hardcoded database name in a three-part reference. Use a database variable, so
  the project builds in every environment.
- **blocker**: No merge markers or unmatched `BEGIN`/`END` left in a file.

## Query design

### SARGability

- **fix**: Do not wrap a filtered or joined column in a function or calculation. It forces a scan.
  Rewrite as a range on the bare column.

```sql
-- bad
WHERE YEAR(OrderDate) = 2026

-- good
WHERE OrderDate >= '2026-01-01' AND OrderDate < '2027-01-01'
```

### Date ranges

- **fix**: Do not use `BETWEEN` for a date or datetime range. The upper bound silently drops
  or double-counts rows at the boundary. Use a closed lower bound and an open upper bound.

```sql
-- bad
WHERE OrderDate BETWEEN '2026-01-01' AND '2026-01-31'

-- good
WHERE OrderDate >= '2026-01-01' AND OrderDate < '2026-02-01'
```

### Only return what you need

- **fix**: No `SELECT *` in a procedure. List the columns.

### UNION ALL by default

- **minor**: Use `UNION ALL` unless you need the duplicates removed, and say so in a comment when
  you do. Plain `UNION` adds a sort and a distinct.

### Explicit transactions

- **fix**: A procedure that opens an explicit transaction starts with `SET XACT_ABORT ON`, so a
  run-time error rolls the transaction back instead of leaving it open.
- **fix**: Every `BEGIN TRANSACTION` has a matching `COMMIT`, and the `CATCH` block rolls back.

### Error handling

Inspired by Erland Sommarskog's articles on error and transaction handling:
<https://www.sommarskog.se/error_handling/Part1.html>. Read them. They go well beyond this page.

- **fix**: A procedure that writes data needs `TRY/CATCH` **if** it opens an explicit transaction
  **or** writes more than one statement.
- Exempt: read-only procedures, and a single-statement write with no explicit transaction.
  Do not ask for error handling on these.
- **fix**: The `CATCH` block rolls back any open transaction, logs or re-raises the error, and
  returns a non-zero value. Use `RAISERROR(N'%s', ...)` with the message passed as an argument. A
  `%` in the message text is otherwise read as a format specifier.

```sql
CREATE PROCEDURE insert_data @a int, @b int AS
   SET XACT_ABORT, NOCOUNT ON
   BEGIN TRY
      BEGIN TRANSACTION
      INSERT sometable(a, b) VALUES (@a, @b)
      INSERT sometable(a, b) VALUES (@b, @a)
      COMMIT TRANSACTION
   END TRY
   BEGIN CATCH
        IF @@trancount>0 ROLLBACK TRANSACTION;
        DECLARE @ErrorMessage NVARCHAR(4000) = ERROR_MESSAGE(),
                @ProcName NVARCHAR(128) = OBJECT_NAME(@@procid);
        EXEC dbo.pr_LogError @ProcName, @ErrorMessage;
        RAISERROR(N'%s', 16, 1, @ErrorMessage);
        RETURN 55555;
   END CATCH
```

`dbo.pr_LogError` stands for your own error logging procedure. Remove that line if you have none.

### Loops and cursors

- **fix**: Do not use a cursor or `WHILE` loop for something a set-based statement can do.

### Sorting

- **fix**: `TOP` needs an `ORDER BY` that gives a deterministic result. If the sort column can
  tie, add a unique column as a tiebreaker.

## Checklists

### New procedure

Work through these in order. Each line points at the section above that holds the rule.

- **Header block**: present, before the `SET` options. (General > Header blocks)
- **Naming**: `usp_` prefix, no `sp_`. (General > Naming)
- **SET options**: `SET NOCOUNT ON` on every procedure. `SET XACT_ABORT ON` as well when there is
  an explicit transaction. Combine them as `SET XACT_ABORT, NOCOUNT ON`. (Query design >
  Explicit transactions)
- **Error handling**: `TRY/CATCH` on a writing procedure with a transaction or more than one
  write. None needed on a read-only procedure. (Query design > Error handling)
- **Parameters**: every parameter is used, and typed to match the column it filters.
- **Query hygiene**: no `SELECT *`, SARGable predicates, date ranges half-open, `UNION ALL` unless
  duplicates must go, deterministic `TOP`. (Query design)
- **Comments**: block comments only, no commented-out code. (General > Comments)
- **Build and deploy**: no hardcoded database name, no merge markers. (General > SQL projects)
