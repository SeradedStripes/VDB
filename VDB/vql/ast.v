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

// One element of a condition - a comparison or a parenthesized group.
pub type CondNode = Comparison | GroupCondition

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

// A DATA.QUERY instruction.
// `all` is true when the ALL keyword selected every column.
// Plain columns and aggregates cannot mix without GROUP BY.
// ORDER BY is rejected when aggregates are present.
pub struct Query {
pub:
	table      string
	columns    []string
	all        bool
	aggregates []Aggregate
	group_by   []string
	order_by   ?OrderBy
	limit      ?int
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
	| CreateIndex
	| DropIndex
	| TxBlock

// A complete parsed program.
pub struct Program {
pub:
	statements []Statement
}
