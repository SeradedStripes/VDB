# VQL Syntax

VQL is an assembly-inspired, instruction-based query language.
Every instruction is explicit about its namespace, its operation, and its operands.
The grammar prioritises strict validation over convenience.
An ambiguous or unsafe operation should fail to parse rather than execute by guesswork.
This document is the Milestone 1 grammar.
The parser in this module implements exactly what is written here.

## Programs

A program is a sequence of one or more instructions.
An empty program is invalid.
Blank lines are ignored.
Comment-only lines are ignored.
Top-level instructions must start at column zero with no indentation.
Every instruction line ends with a mandatory `/` terminator.
The terminator slash is always separate, even when the preceding token already ends with a slash.
Two instructions on one physical line are invalid.
One instruction split across two physical lines is invalid.

## Comments

A semicolon starts a comment, in assembly style.
Everything from the semicolon to the end of the line is ignored.
A comment may occupy its own line or trail an instruction after its terminator.
A semicolon inside a string literal is string content, not a comment starter.

```text
; fetch every user
DATA.QUERY ALL FROM users/ ; trailing comment
```

## Case and identifiers

Namespaces are uppercase.
Opcodes are uppercase.
Clause keywords are uppercase.
The uppercase words are `ALL`, `AND`, `OR`, `FROM`, `WHERE`, `SET`, `INTO`, and `CONFIRM`.
Type names are lowercase.
Bool literals are lowercase `true` and `false`.
Table and column identifiers are lowercase.
An identifier must match `[a-z][a-z0-9_]*`.
Any case violation is a parse error.
Reserved uppercase words cannot be used as identifiers because they fail the identifier pattern.

## Namespaces

The recognised namespaces are `TABLE`, `DATA`, `INDEX`, `TX`, and `STORAGE`.
An instruction has the form `NAMESPACE.OPCODE`.
`STORAGE` instructions are reserved for later milestones.
A parser must reject `STORAGE` instructions with an explicit reserved-namespace error.
`INDEX` instructions are defined in the INDEX.CREATE and INDEX.DROP section below.
An opcode that does not belong to its namespace is a parse error.

## Types and literals

A column type is one of `i64`, `str`, `bool`, or `f64`.
An integer literal is an optional `-` followed by digits.
A float literal is an optional `-`, digits, a decimal point, and digits.
A float literal must contain a decimal point with digits on both sides.
A string literal is double-quoted text on one physical line.
The only string escapes are `\n`, `\t`, `\"`, and `\\`.
Single-quoted strings are invalid.
A bool literal is `true` or `false`.
An integer literal outside the `i64` range is rejected as a parse error.
A float literal outside the `f64` range is rejected as a parse error.
An empty string literal is allowed.
Unicode characters inside a string literal are allowed.
Every typed operand names its type explicitly.
A literal whose kind does not match the named type is a parse error.
An integer literal under a `f64` type is a parse error.
Indentation with spaces is a parse error.
Block indentation uses tab characters only.

## Typed operands

A typed assignment has the form `name /type/ = literal`.
A typed comparison has the form `name /type/ operator literal`.
The slashes around the type name are part of the operand syntax.
The two slashes around a type name are not statement terminators.
A statement terminator slash always follows as its own token when the line ends.

## TABLE.CREATE

`TABLE.CREATE` opens a block.
The header line is `TABLE.CREATE table_name/`.
Each following line defines one column at one tab of indentation.
A column line has the form `name /type/ CONSTRAINT.../`.
The final slash on a column line is the separate mandatory terminator.
A block must define at least one column.
Duplicate column names in one block are a parse error.
Defining more than one primary key column in one block is a parse error.
The block closes with a bare `TABLE/` line at zero indentation.
Columns are NOT NULL by default.
An explicit `NULL` marker makes a column nullable.
An explicit `NOT NULL` marker affirms the default.
`PRIMARY KEY` marks the sole primary key column and implies NOT NULL.
A column cannot be both `NULL` and `NOT NULL`.
A primary key column cannot be `NULL`.
Each constraint may appear at most once on a column.
`UNIQUE` rejects duplicate values in the column across rows.
`PRIMARY KEY` rejects duplicate values in the column across rows.
`DEFAULT literal` supplies the value used when an insert omits the column.
`CHECK condition` adds a row-level check constraint for the column.
A check condition uses the same comparison grammar as a `WHERE` clause.
Check comparisons compare a typed column operand against a literal.
Multiple `CHECK` clauses may appear on one column.
Every check condition must hold for an inserted or updated row.
A violated check is an execution error and is checked before a WAL record is written during durable execution.
The default literal kind must match the column type.
A nullable column without a default fills with the typed zero value when an insert omits it.
A NOT NULL column without a default must be assigned by every insert.
A missing assignment for a NOT NULL column without a default is a validation error.

```text
TABLE.CREATE users/
	id /i64/ PRIMARY KEY NOT NULL/
	name /str/ UNIQUE NOT NULL/
	nick /str/ NULL DEFAULT "n/a"/
	age /i64/ NOT NULL DEFAULT 18 CHECK age /i64/ >= 0/
TABLE/
```

## TABLE.ALTER

`TABLE.ALTER` is a single-line instruction with three actions.
`TABLE.ALTER table_name ADD COLUMN name /type/ CONSTRAINT.../` appends a column.
The added column accepts the same constraints as a `TABLE.CREATE` column.
Adding a column to a table with existing rows requires a `DEFAULT` unless the column is nullable.
Existing rows are filled with the default value, or the typed zero value for a nullable column.
Adding a column that already exists is a validation error.
Adding a `PRIMARY KEY` column when a primary key already exists is a validation error.
Adding a `UNIQUE` or `PRIMARY KEY` column whose filled values collide is an execution error.
`TABLE.ALTER table_name DROP COLUMN name/` removes a column.
Dropping the only column is a validation error.
Dropping a primary key column is a validation error.
Dropping a column referenced by an index or a check condition is a validation error.
`TABLE.ALTER table_name RENAME COLUMN old_name TO new_name/` renames a column.
Renaming onto an existing column name is a validation error.
Renaming rewrites index definitions and check conditions that reference the old name.
ALTER instructions are not allowed inside a transaction block in Milestone 1.
An ALTER statement is atomic: any failure leaves the table unchanged.

```text
TABLE.ALTER users ADD COLUMN email /str/ UNIQUE NOT NULL DEFAULT "n/a"/
TABLE.ALTER users DROP COLUMN nick/
TABLE.ALTER users RENAME COLUMN name TO full_name/
```

## TABLE.DESCRIBE

`TABLE.DESCRIBE` is a single-line instruction.
It has the form `TABLE.DESCRIBE table_name/`.

```text
TABLE.DESCRIBE users/
```

## TABLE.DROP

`TABLE.DROP` is a single-line instruction.
It has the form `TABLE.DROP table_name CONFIRM/`.
The `CONFIRM` operand is mandatory.
A drop without `CONFIRM` is a parse error.

```text
TABLE.DROP users CONFIRM/
```

## DATA.INSERT

`DATA.INSERT` opens a block.
The header line is `DATA.INSERT INTO table_name/`.
Each following line assigns one column at one tab of indentation.
An assignment line has the form `name /type/ = literal/`.
An assignment whose literal kind differs from its named type is a parse error.
Assigning the same column twice in one block is a parse error.
An insert block must contain at least one assignment.
An insert must assign every column of the table exactly once, in any order.
Completeness against a concrete table is checked during validation because the parser does not know schemas.
The block closes with a bare `DATA/` line at zero indentation.

```text
DATA.INSERT INTO users/
	id /i64/ = 1/
	name /str/ = "Ada"/
	score /f64/ = 3.5/
DATA/
```

## DATA.QUERY

`DATA.QUERY` is a single-line instruction.
It reads either `ALL` or a comma-separated column list.
The column list is followed by `FROM table_name`.
An optional `WHERE` clause filters the rows.
Listing the same column twice is a parse error.
`ALL` cannot be combined with a column list.
The select list may contain aggregates: `COUNT`, `SUM`, `MIN`, `MAX`, and `AVG`.
`COUNT ALL` counts rows and takes no column.
`COUNT column` and the other aggregates take one column name.
Listing the same aggregate twice is a parse error.
Mixing plain columns and aggregates requires `GROUP BY`.
`GROUP BY` takes a comma-separated column list and requires at least one aggregate.
Every plain selected column must appear in `GROUP BY`.
Every `GROUP BY` column must be selected.
`ORDER BY column` sorts matching rows and accepts an optional `ASC` or `DESC`.
`ORDER BY` is not allowed with aggregates.
`LIMIT n` keeps at most `n` result rows and requires a non-negative integer literal.
`OFFSET m` skips the first `m` rows and requires `LIMIT` plus a non-negative integer literal.
`DISTINCT` after `DATA.QUERY` removes duplicate projected rows, keeping the first in result order.
`DISTINCT` is not allowed with aggregates.
`HAVING` filters grouped or aggregate rows after aggregation and before `LIMIT`.
A `HAVING` condition compares a select-listed aggregate against a typed literal.
The `HAVING` aggregate must appear in the select list with the same function and column.
The `HAVING` type must match the aggregate output type: `i64` for `COUNT` and `SUM` on integers, `f64` for `AVG`, and the column type for `MIN` and `MAX`.
A `JOIN` clause may follow the table: `JOIN other ON left /type/ == right` or `LEFT JOIN other ON ...`.
An `INNER` keyword before `JOIN` is accepted and is the default.
Multiple `JOIN` clauses may chain in order, and each `ON` may reference any table joined so far.
Self joins are not supported.
Column references in the select list, `ON`, `WHERE`, and `ORDER BY` may be qualified as `table.column`.
An unqualified reference that exists in both tables is a parse-time validation error and must be qualified.
The `ON` condition compares one typed column of the left side with one column of the joined table.
Both `ON` columns must have the same type, and the typed operand must match it.
`LEFT JOIN` emits the left row with typed zero values for unmatched right columns.
Join result column names are the unqualified column names in select order.
Aggregates are not supported with `JOIN`.
Clauses must appear in the order `WHERE`, `GROUP BY`, `ORDER BY`, `LIMIT`.
Aggregate results without `GROUP BY` always return exactly one row.
An empty input yields `COUNT` 0, `SUM` 0, `AVG` 0, and the typed zero for `MIN` and `MAX`.
`SUM` on an `i64` column is checked for overflow.
Grouped results are returned in group column order.
`AVG` always returns `f64`.

```text
DATA.QUERY ALL FROM users/
DATA.QUERY name, age FROM users WHERE age /i64/ >= 18/
DATA.QUERY COUNT ALL FROM users WHERE active /bool/ == true/
DATA.QUERY active, COUNT ALL, SUM age FROM users GROUP BY active/
DATA.QUERY name FROM users ORDER BY age DESC LIMIT 10/
DATA.QUERY DISTINCT name FROM users/
DATA.QUERY age, COUNT ALL FROM users GROUP BY age HAVING COUNT ALL /i64/ > 1 LIMIT 5 OFFSET 5/
DATA.QUERY users.name, pets.name FROM users JOIN pets ON users.id /i64/ == pets.owner_id/
```

## DATA.UPDATE

`DATA.UPDATE` is a single-line instruction.
It has the form `DATA.UPDATE table_name SET assignments WHERE condition/`.
Assignments are comma-separated typed assignments without per-assignment terminators.
The `WHERE` clause is mandatory.
An update without `WHERE` is a parse error.
Assigning the same column twice is a parse error.

```text
DATA.UPDATE users SET age /i64/ = 37, active /bool/ = false WHERE id /i64/ == 1/
```

## DATA.DELETE

`DATA.DELETE` is a single-line instruction.
It has the form `DATA.DELETE FROM table_name WHERE condition/`.
The `WHERE` clause is mandatory.
A delete without `WHERE` is a parse error.

```text
DATA.DELETE FROM users WHERE id /i64/ == 1/
```

## WHERE conditions

A comparison has the form `column /type/ operator literal`.
The operators are `==`, `!=`, `<`, `>`, `<=`, and `>=`.
The `LIKE` operator is available on `str` columns and takes a string pattern.
In a `LIKE` pattern, `%` matches any run of bytes and `_` matches exactly one byte.
Membership is written `column /type/ IN (literal, literal, ...)`.
An `IN` list requires at least one literal and every literal must match the operand type.
The `=` token is assignment only and is never an equality operator.
Comparisons and condition groups join with the uppercase keywords `AND` and `OR`.
Parentheses group comparisons into a single condition element.
A pure `AND` chain needs no brackets.
A pure `OR` chain needs no brackets.
A condition level that mixes `AND` and `OR` without brackets is a parse error.
Bracketed groups make the intended grouping explicit, as in `(A AND B) OR C` and `A AND (B OR C)` with typed comparisons written in full.
No precedence rule silently rescues an unbracketed mixed condition.
An empty bracketed group is a parse error.
An unclosed bracketed group is a parse error.
Negation is not part of the Milestone 1 grammar.
At least one comparison is required after `WHERE`.

## INDEX.CREATE

`INDEX.CREATE` is a single-line instruction.
It has the form `INDEX.CREATE index_name ON table_name (column_name)/` by default.
Appending `BTREE` before the terminator creates a sorted B-tree index instead of a hash index.
```text
INDEX.CREATE users_age_btree ON users (age) BTREE/
```
An index name is unique across the whole database.
Only one index may exist for a given table and column.
The parser accepts the syntax without knowing any table schema.
Validation rejects a duplicate index name and an index on an unknown table or column.
INDEX instructions are not allowed inside a transaction block in Milestone 1.

```text
INDEX.CREATE users_id ON users (id)/
```

## INDEX.DROP

`INDEX.DROP` is a single-line instruction.
It has the form `INDEX.DROP index_name/`.
Validation rejects dropping an index name that does not exist.

```text
INDEX.DROP users_id/
```

## TX blocks

`TX.BEGIN/` opens a transaction block at zero indentation.
Body instructions are indented by exactly one tab.
A body may contain only `DATA` instructions in Milestone 1.
`TABLE` instructions inside a transaction are a parse error in Milestone 1.
A nested `TX.BEGIN` inside a transaction is a parse error.
Exactly one outcome line must appear as the last body line.
The outcome line is `TX.COMMIT/` or `TX.ROLLBACK/` at one tab of indentation.
No instruction may follow the outcome line inside the block.
A transaction block must contain at least one `DATA` instruction.
The block closes with a bare `TX/` line at zero indentation.
A block closed by `TX/` without an outcome line is a parse error.
`TX.COMMIT` or `TX.ROLLBACK` outside a transaction block is a parse error.
A nested `DATA.INSERT` block inside a transaction indents its assignments by two tabs and closes with `DATA/` at one tab.

```text
TX.BEGIN/
	DATA.INSERT INTO users/
		id /i64/ = 2/
		name /str/ = "Bo"/
	DATA/
	TX.COMMIT/
TX/
```

## Blocks and indentation

A block opener line ends with `/` at the block indentation level.
Operand lines sit exactly one tab deeper than their opener.
A bare namespace closer sits at the opener indentation level.
An operand line at the wrong indentation is a parse error.
A block that reaches end of input without its closer is a parse error.
Blank and comment-only lines do not affect block structure.

## Validation stage

Parsing alone does not know any table schemas.
After parsing, a program is validated against a catalog of known tables.
The `validation` module performs this stage and fails on the first problem found.
Referencing a table that is not in the catalog is a validation error.
Referencing a column that is not in the table schema is a validation error.
A typed operand whose type differs from the schema column type is a validation error.
An ordering operator (`<`, `>`, `<=`, `>=`) on a `str` or `bool` column is a validation error.
Ordering operators are valid only on `i64` and `f64` columns.
Equality operators (`==`, `!=`) are valid on every column type.
An insert that omits a schema column is a validation error.
Duplicate assignments and duplicate columns remain parse errors from the parser stage.
Multiple primary key markers in one table are a parse error.
A default literal whose kind differs from its column type is a validation error.
A check condition referencing an unknown column is a validation error.
A check comparison whose typed operand differs from the referenced column type is a validation error.
Unique and primary key violations are execution errors and are checked before a WAL record is written during durable execution.
Trailing tokens after an instruction terminator remain parse errors from the parser stage.
`TABLE.CREATE` adds its table to the working catalog for the rest of the program.
`TABLE.DROP` removes its table from the working catalog for the rest of the program.
Creating a table that already exists in the working catalog is a validation error.
Validation does not execute any instruction.

## Grammar summary

```text
program        := instruction+
instruction    := table_create | table_describe | table_drop | table_alter
                  | data_insert | data_query | data_update | data_delete
                  | index_create | index_drop | tx_block
table_create   := 'TABLE.CREATE' ident '/' column_def+ 'TABLE' '/'
column_def     := ident '/' type '/' constraint* '/'
constraint     := 'PRIMARY' 'KEY' | 'UNIQUE' | 'NOT' 'NULL' | 'NULL' | 'DEFAULT' literal | 'CHECK' condition
table_describe := 'TABLE.DESCRIBE' ident '/'
table_drop     := 'TABLE.DROP' ident 'CONFIRM' '/'
table_alter    := 'TABLE.ALTER' ident ('ADD' 'COLUMN' column_def | 'DROP' 'COLUMN' ident | 'RENAME' 'COLUMN' ident 'TO' ident) '/'
data_insert    := 'DATA.INSERT' 'INTO' ident '/' typed_assign_line+ 'DATA' '/'
typed_assign_line := ident '/' type '/' '=' literal '/'
data_query     := 'DATA.QUERY' select 'FROM' ident join_opt where_opt group_opt order_opt limit_opt '/'
join_opt       := ('JOIN' | 'INNER' 'JOIN' | 'LEFT' 'JOIN') ident 'ON' ident '/' type '/' '==' ident | empty
select         := 'DISTINCT'? ('ALL' | select_item (',' select_item)*)
select_item    := ident | agg
agg            := ('COUNT' 'ALL' | ('COUNT' | 'SUM' | 'MIN' | 'MAX' | 'AVG') ident)
group_opt      := 'GROUP' 'BY' ident (',' ident)* having_opt | empty
having_opt     := 'HAVING' agg '/' type '/' ('==' | '!=' | '<' | '>' | '<=' | '>=') literal | empty
order_opt      := 'ORDER' 'BY' ident ('ASC' | 'DESC')? | empty
limit_opt      := 'LIMIT' int_literal ('OFFSET' int_literal)? | empty
data_update    := 'DATA.UPDATE' ident 'SET' typed_assign (',' typed_assign)* where '/'
typed_assign   := ident '/' type '/' '=' literal
data_delete    := 'DATA.DELETE' 'FROM' ident where '/'
where_opt      := 'WHERE' condition | empty
where          := 'WHERE' condition
condition      := factor (('AND' | 'OR') factor)*
factor         := comparison | in_condition | '(' condition ')'
in_condition   := ident '/' type '/' 'IN' '(' literal (',' literal)* ')'
comparison     := ident '/' type '/' ('==' | '!=' | '<' | '>' | '<=' | '>=' | 'LIKE') literal
index_create   := 'INDEX.CREATE' ident 'ON' ident '(' ident ')' 'BTREE'? '/'
index_drop     := 'INDEX.DROP' ident '/'
tx_block       := 'TX.BEGIN' '/' data_instruction+ tx_outcome 'TX' '/'
tx_outcome     := 'TX.COMMIT' '/' | 'TX.ROLLBACK' '/'
type           := 'i64' | 'str' | 'bool' | 'f64'
literal        := int_literal | float_literal | string_literal | bool_literal
```

## Complete example

```text
TABLE.CREATE users/
	id /i64//
	name /str//
	age /i64//
	active /bool//
	score /f64//
TABLE/

DATA.INSERT INTO users/
	id /i64/ = 1/
	name /str/ = "Ada"/
	age /i64/ = 36/
	active /bool/ = true/
	score /f64/ = 3.5/
DATA/

DATA.QUERY name, age FROM users WHERE age /i64/ >= 18 AND active /bool/ == true/
DATA.QUERY ALL FROM users WHERE id /i64/ == 1/

DATA.UPDATE users SET age /i64/ = 37 WHERE id /i64/ == 1/
DATA.DELETE FROM users WHERE id /i64/ == 1/

TABLE.DESCRIBE users/

TX.BEGIN/
	DATA.INSERT INTO users/
		id /i64/ = 2/
		name /str/ = "Bo"/
		age /i64/ = 28/
		active /bool/ = false/
		score /f64/ = 1.5/
	DATA/
	TX.COMMIT/
TX/

TABLE.DROP users CONFIRM/
```
