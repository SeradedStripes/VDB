module vql

// The semantic type carried by an AST typed operand.
pub enum ValType {
	int
	string
	bool
	float
}

// A literal value in a typed operand.
// Only the field matching `typ` carries meaningful data.
pub struct Literal {
pub:
	typ          ValType
	int_value    i64
	float_value  f64
	string_value string
	bool_value   bool
}

// One column definition inside a TABLE.CREATE block.
// Columns are NOT NULL unless nullable is set by an explicit NULL marker.
// A primary key column is always treated as not nullable.
pub struct ColumnDef {
pub:
	name string
	typ  ValType
pub mut:
	primary_key   bool
	unique        bool
	nullable      bool
	has_default   bool
	default_value ?Literal
	checks        []Condition
}

// A named assignment with an explicit type and a matching literal.
pub struct TypedAssign {
pub:
	column string
	typ    ValType
	value  Literal
}

// A comparison operator in a WHERE condition.
pub enum CmpOp {
	eq
	ne
	lt
	gt
	le
	ge
	like
}

// A connector between two comparisons in a WHERE condition.
pub enum LogicOp {
	and_op
	or_op
}

// One typed comparison inside a WHERE condition.
pub struct Comparison {
pub:
	column string
	typ    ValType
	op     CmpOp
	value  Literal
}

// A parenthesized group of comparisons inside a condition.
pub struct GroupCondition {
pub:
	cond Condition
}

// A membership test of one typed column against a literal list, as in `id /i64/ IN (1, 2)`.
pub struct InCondition {
pub:
	column string
	typ    ValType
	values []Literal
}

// One element of a condition - a comparison, a parenthesized group, or a membership test.
pub type CondNode = Comparison | GroupCondition | InCondition

// A chain of condition elements joined by AND or OR.
// The parser guarantees joins holds exactly one fewer entry than nodes.
// A single condition level never mixes AND and OR without parentheses.
pub struct Condition {
pub:
	nodes []CondNode
	joins []LogicOp
}

// A TABLE.CREATE instruction.
pub struct CreateTable {
pub:
	table   string
	columns []ColumnDef
}

// A DATA.INSERT instruction.
pub struct Insert {
pub:
	table       string
	assignments []TypedAssign
}

// An aggregate function in a DATA.QUERY.
pub enum AggFunc {
	count
	sum
	min
	max
	avg
}

// One aggregate select item such as SUM age or COUNT ALL.
// `all` is valid only for COUNT and carries no column.
pub struct Aggregate {
pub:
	func AggFunc
pub mut:
	column string
	all    bool
}

// Sort direction for ORDER BY.
pub enum SortOrder {
	asc
	desc
}

// One ORDER BY clause.
pub struct OrderBy {
pub:
	column string
	order  SortOrder
}

// The kind of a JOIN clause.
pub enum JoinKind {
	inner
	left
}

// One JOIN clause with an equality ON condition.
// Column references are either `name` or `table.name`.
pub struct JoinClause {
pub:
	table        string
	kind         JoinKind
	left_column  string
	typ          ValType
	right_column string
}

// A HAVING filter over one aggregate that also appears in the select list.
pub struct Having {
pub:
	func   AggFunc
	column string
	all    bool
	typ    ValType
	op     CmpOp
	value  Literal
}

// A DATA.QUERY instruction.
// `all` is true when the ALL keyword selected every column.
// Plain columns and aggregates cannot mix without GROUP BY.
// ORDER BY is rejected when aggregates are present.
// DISTINCT is rejected when aggregates are present.
// OFFSET requires LIMIT.
pub struct Query {
pub:
	table      string
	columns    []string
	all        bool
	distinct   bool
	joins      []JoinClause
	aggregates []Aggregate
	group_by   []string
	having     ?Having
	order_by   ?OrderBy
	limit      ?int
	offset     ?int
	cond       ?Condition
}

// A DATA.UPDATE instruction.
// A condition is always present because the grammar requires WHERE.
pub struct Update {
pub:
	table       string
	assignments []TypedAssign
	cond        Condition
}

// A DATA.DELETE instruction.
// A condition is always present because the grammar requires WHERE.
pub struct Delete {
pub:
	table string
	cond  Condition
}

// A TABLE.DESCRIBE instruction.
pub struct Describe {
pub:
	table string
}

// A TABLE.DROP instruction.
// Instances exist only after the parser has consumed the mandatory CONFIRM operand.
pub struct DropTable {
pub:
	table string
}

// The indexing structure requested by CREATE INDEX.
// HASH is the default when no structure is named.
pub enum IndexKind {
	hash
	btree
}

// A TABLE.ALTER ... ADD COLUMN instruction.
// The added column uses the same constraints as a TABLE.CREATE column.
pub struct AddColumn {
pub:
	table  string
	column ColumnDef
}

// A TABLE.ALTER ... DROP COLUMN instruction.
// The dropped column must not be indexed and must not be the only column.
pub struct DropColumn {
pub:
	table  string
	column string
}

// A TABLE.ALTER ... RENAME COLUMN instruction.
// Index definitions and check conditions referencing the old name are rewritten.
pub struct RenameColumn {
pub:
	table    string
	old_name string
	new_name string
}

// An INDEX.CREATE instruction.
// The index name is unique across the whole database.
pub struct CreateIndex {
pub:
	name   string
	table  string
	column string
	kind   IndexKind = .hash
}

// An INDEX.DROP instruction.
pub struct DropIndex {
pub:
	name string
}

// The explicit outcome closing a transaction block body.
pub enum TxOutcome {
	commit
	rollback
}

// A TX.BEGIN block with exactly one outcome.
// Body statements are DATA instructions in Milestone 1.
pub struct TxBlock {
pub:
	outcome    TxOutcome
	statements []Statement
}

// Any statement the Milestone 1 grammar can produce.
pub type Statement = CreateTable
	| Insert
	| Query
	| Update
	| Delete
	| Describe
	| DropTable
	| AddColumn
	| DropColumn
	| RenameColumn
	| CreateIndex
	| DropIndex
	| TxBlock

// A complete parsed program.
pub struct Program {
pub:
	statements []Statement
}

// Returns a copy of the condition with every reference to old_name renamed to new_name.
// Group conditions are renamed recursively.
pub fn rename_condition_column(cond Condition, old_name string, new_name string) Condition {
	mut nodes := []CondNode{}
	for node in cond.nodes {
		if node is Comparison {
			col_name := if node.column == old_name { new_name } else { node.column }
			nodes << CondNode(Comparison{
				column: col_name
				typ:    node.typ
				op:     node.op
				value:  node.value
			})
		} else if node is GroupCondition {
			nodes << CondNode(GroupCondition{
				cond: rename_condition_column(node.cond, old_name, new_name)
			})
		} else if node is InCondition {
			col_name := if node.column == old_name { new_name } else { node.column }
			mut values := []Literal{}
			for value in node.values {
				values << value
			}
			nodes << CondNode(InCondition{
				column: col_name
				typ:    node.typ
				values: values
			})
		}
	}
	return Condition{
		nodes: nodes
		joins: cond.joins.clone()
	}
}

// Returns a copy of the column with a new name.
pub fn (c ColumnDef) with_name(name string) ColumnDef {
	return ColumnDef{
		name:          name
		typ:           c.typ
		primary_key:   c.primary_key
		unique:        c.unique
		nullable:      c.nullable
		has_default:   c.has_default
		default_value: c.default_value
		checks:        c.checks.clone()
	}
}

// Returns a copy of the column with new check conditions.
pub fn (c ColumnDef) with_checks(checks []Condition) ColumnDef {
	return ColumnDef{
		name:          c.name
		typ:           c.typ
		primary_key:   c.primary_key
		unique:        c.unique
		nullable:      c.nullable
		has_default:   c.has_default
		default_value: c.default_value
		checks:        checks
	}
}

// Returns the VQL spelling of a value type.
pub fn (t ValType) str() string {
	mut name := ''
	match t {
		.int { name = 'i64' }
		.string { name = 'str' }
		.bool { name = 'bool' }
		.float { name = 'f64' }
	}
	return name
}
