# Ego Language Specification

**Version:** 0.1 (draft)  
**Target:** Ego ISA 0.1, Ego ABI 0.1

Ego is a small, statically typed, imperative systems language. It is designed to be expressive enough to write an operating system and a self-hosted compiler, and small enough that both can be implemented by one person.

## 1. Goals and non-goals

### Goals

- C-like syntax and semantics that systems programmers already understand.
- Explicit memory management with no garbage collector and no hidden allocations.
- A type system strong enough to catch common mistakes without becoming a research project.
- Predictable code generation on a simple 32-bit RISC target.
- A language subset that can be self-hosted by its own compiler.
- Deterministic compilation suitable for bootstrap fixed-point testing.

### Non-goals for v0.1

- Generics, traits, or type classes.
- Closures, lambdas, or nested functions.
- Exceptions, stack unwinding, or destructors.
- Garbage collection or automatic reference counting.
- Operator overloading, function overloading, or implicit conversions.
- Variadic functions.
- Floating-point arithmetic.
- Threads, atomics, or a memory model beyond single-hart sequential consistency.
- Macros or a preprocessor.
- A module system with circular imports.

These may be added later, but not before the self-hosting milestone.

## 2. Source files and modules

- A source file has the extension `.ego`.
- One file is one module.
- The module name is the file's base name without the `.ego` extension.
- Module paths use `/` as the separator.
- `import "path/to/module.ego";` binds the module's base name as a namespace.
- `import "path/to/module.ego" as alias;` binds an explicit alias.
- Exported declarations are marked `pub` and are accessed as `namespace.name`.
- Imports are resolved relative to the importing file. The standard library is resolved from the configured standard-library root when the path begins with `std/`.
- Circular imports are a compile-time error in v0.1.
- There are no top-level executable statements. Execution begins at `_start`, provided by `libego`, which calls `main`.

Example:

```ego
import "std/io.ego";
import "std/string.ego" as str;

pub fn main(argc: i32, argv: **u8, envp: **u8) -> i32 {
    io.println("hello, ego");
    io.print_i32(argc);
    return 0;
}
```

## 3. Lexical structure

### 3.1 Comments

- `//` starts a line comment.
- `/* ... */` is a block comment. Block comments do not nest.

### 3.2 Identifiers

Identifiers match `[A-Za-z_][A-Za-z0-9_]*`. Identifiers are case-sensitive.

### 3.3 Keywords

```
as        break     const     continue  else      enum
extern    false     fn        for       if        import
isize     let       match     null      pub       return
sizeof    alignof   struct    true      type      usize
var       void      while
```

Primitive type names (`i8`, `i16`, `i32`, `i64`, `u8`, `u16`, `u32`, `u64`, `bool`, `char`) are reserved type keywords.

### 3.4 Integer literals

- Decimal: `123`
- Hexadecimal: `0x7F`, `0xdead_beef`
- Binary: `0b1010_0011`

Underscores may appear between digits and are ignored. There are no suffixes. The type of an integer literal is determined by context; see section 6.6.

### 3.5 Character literals

A character literal is a single byte written in single quotes: `'A'`, `'\n'`, `'\x41'`, `'\\'`. The type is `char`.

### 3.6 String literals

A string literal is a sequence of bytes in double quotes: `"hello"`, `"line\n"`, `"\x1b[0m"`. Escape sequences are:

| Escape | Meaning |
|--------|---------|
| `\n` | Newline (0x0A) |
| `\r` | Carriage return (0x0D) |
| `\t` | Tab (0x09) |
| `\0` | NUL (0x00) |
| `\\` | Backslash |
| `\"` | Double quote |
| `\'` | Single quote |
| `\xNN` | Byte with hexadecimal value `NN` |

A string literal has type `*u8` and points to a NUL-terminated byte sequence in read-only static memory. The NUL terminator is included in the object but not in the visible characters. String literals are immutable; writing through the pointer is undefined behavior.

### 3.7 Boolean literals

`true` and `false` have type `bool`.

### 3.8 Null

`null` has type `*void` and is the null pointer. It is implicitly convertible to any pointer type.

## 4. Types

### 4.1 Primitive types

| Type | Size | Alignment | Description |
|------|------|-----------|-------------|
| `i8` | 1 | 1 | Signed 8-bit integer |
| `i16` | 2 | 2 | Signed 16-bit integer |
| `i32` | 4 | 4 | Signed 32-bit integer |
| `i64` | 8 | 8 | Signed 64-bit integer |
| `u8` | 1 | 1 | Unsigned 8-bit integer |
| `u16` | 2 | 2 | Unsigned 16-bit integer |
| `u32` | 4 | 4 | Unsigned 32-bit integer |
| `u64` | 8 | 8 | Unsigned 64-bit integer |
| `usize` | 4 | 4 | Unsigned pointer-sized integer (32-bit target) |
| `isize` | 4 | 4 | Signed pointer-sized integer (32-bit target) |
| `bool` | 1 | 1 | Boolean; `false` is 0, `true` is 1 |
| `char` | 1 | 1 | Byte-sized character |
| `void` | — | — | No value; only valid as a return type or behind a pointer |

`usize` and `isize` are 32-bit on the Ego target. Code that assumes 64-bit `usize` is not portable.

### 4.2 Pointers

- `*T` is a pointer to `T`.
- `*void` is a raw pointer to an unknown type.
- `*T` implicitly converts to `*void`; `*void` requires an explicit cast to convert to `*T`.
- Pointer arithmetic is allowed on `*T` when `T` has a known size. It scales by `sizeof(T)`.
- Pointer subtraction of two `*T` values yields the number of elements between them, as `isize`.
- `*void` arithmetic is not allowed; cast to `*u8` first.
- Dereferencing `null` is undefined behavior; on Ego it typically raises an access-fault exception.

### 4.3 Arrays

- `[N]T` is an array of `N` elements of type `T`.
- `N` must be a compile-time constant greater than zero.
- Arrays are value types: assignment copies the entire array.
- Arrays do not implicitly decay to pointers. Use `&a[0]` to obtain a pointer to the first element.
- Indexing is unchecked in release builds. Out-of-bounds access is undefined behavior.
- `sizeof([N]T)` is `N * sizeof(T)` plus any trailing padding required by alignment.

### 4.4 Structures

- `struct` declares a named record type with fields in declaration order.
- Fields may have any non-`void` type.
- Structures are value types: assignment copies the entire structure.
- Structure layout follows the ABI: natural alignment, declaration order, trailing padding to the strictest alignment.
- There are no unions, bitfields, or packed structures in v0.1.
- Structures cannot be passed or returned by value across function boundaries. Use pointers explicitly.

### 4.5 Enumerations

- `enum` declares a distinct integer type with named constants.
- The underlying representation is `i32`.
- Variants may have explicit constant values; otherwise they increment from the previous value, starting at 0.
- Variants are accessed as `EnumName.Variant`.
- Enums can be cast to and from `i32` with `as`.
- `match` works on enums and integers.

Example:

```ego
pub enum Color {
    Red = 0,
    Green = 1,
    Blue = 2,
}

fn is_warm(c: Color) -> bool {
    return c == Color.Red;
}
```

### 4.6 Function types

- `fn(T1, T2) -> R` is the type of a function pointer.
- `fn(T1, T2)` is a function returning `void`.
- Function types are pointer-sized values.
- Functions are first-class values only through function pointers; there are no closures.
- A function name used in an expression context has the corresponding function-pointer type.

### 4.7 Type aliases

`type Name = ExistingType;` creates an alias. Aliases are interchangeable with the original type.

### 4.8 `void`

`void` is only valid as:

- A function return type.
- The pointee of `*void`.

`void` cannot be used for variables, fields, parameters, array elements, or `sizeof`.

## 5. Declarations

### 5.1 Imports

```
import "path/to/module.ego";
import "path/to/module.ego" as alias;
```

### 5.2 Constants

```
const NAME: Type = constant_expression;
```

Constants are compile-time values. Their initializers may use integer, character, boolean, and string literals, other constants, `sizeof`, `alignof`, arithmetic, and casts. They may not contain addresses or function calls.

### 5.3 Global variables

```
let NAME: Type = constant_expression;
var NAME: Type;
var NAME: Type = constant_expression;
```

- `let` globals are immutable after initialization.
- `var` globals are mutable.
- Globals have static storage.
- Initializers must be compile-time constants that do not contain addresses. A global pointer must be initialized at runtime.
- Globals are zero-initialized if no initializer is provided.

### 5.4 Functions

```
fn name(param: Type, ...) -> ReturnType {
    ...
}

pub fn name(param: Type, ...) {
    ...
}

extern fn name(param: Type, ...) -> ReturnType;
```

- Functions are declared at module scope only.
- Parameters and return types must be explicit.
- Function parameters may be scalar types, pointers, or function pointers. Aggregate types must be passed as pointers.
- Functions may return scalar types, pointers, function pointers, or `void`. Aggregate types must be returned through an out-pointer.
- A function without a `->` clause returns `void`.
- A non-`void` function must return a value on every reachable path.
- Recursion is allowed.
- Functions may call functions declared later in the same module.
- `extern` declares a function defined elsewhere. It has no body.
- Overloading is not supported. Each name has one type per module.

### 5.5 Structures and enums

```
pub struct Point {
    x: i32,
    y: i32,
}

pub enum Direction {
    North,
    East,
    South,
    West,
}
```

### 5.6 Visibility

- Declarations are module-private by default.
- `pub` makes a declaration visible to importing modules.
- `pub` may be applied to functions, constants, globals, types, structures, and enums.
- Struct fields are always visible where the struct is visible; field-level visibility is not supported in v0.1.

## 6. Expressions

### 6.1 Literals

- Integer literals.
- Character literals.
- String literals (`*u8`).
- `true`, `false`.
- `null`.

### 6.2 Identifiers and paths

- A bare identifier refers to a local, parameter, global, function, or type in the current module.
- `module.name` refers to an exported declaration from an imported module.
- `EnumName.Variant` refers to an enum variant.

### 6.3 Unary operators

| Operator | Meaning |
|----------|---------|
| `-x` | Arithmetic negation |
| `!x` | Logical negation; operand must be `bool` |
| `~x` | Bitwise complement; operand must be an integer |
| `&x` | Address-of; operand must be an lvalue |
| `*x` | Dereference; operand must be a pointer |
| `sizeof(T)` or `sizeof x` | Size in bytes, type `usize` |
| `alignof(T)` | Alignment in bytes, type `usize` |

`sizeof` and `alignof` are compile-time expressions when their operand is a type or a type-only expression.

### 6.4 Binary operators

| Precedence | Operators | Associativity |
|------------|-----------|---------------|
| 1 (highest) | `*`, `/`, `%` | Left |
| 2 | `+`, `-` | Left |
| 3 | `<<`, `>>` | Left |
| 4 | `<`, `<=`, `>`, `>=` | Left |
| 5 | `==`, `!=` | Left |
| 6 | `&` | Left |
| 7 | `^` | Left |
| 8 | `\|` | Left |
| 9 | `&&` | Left |
| 10 (lowest) | `\|\|` | Left |

- Arithmetic operands must have the same integer type.
- Comparison operands must have the same type; the result is `bool`.
- Logical operands must be `bool`; the result is `bool`.
- `&&` and `||` short-circuit left to right.
- Bitwise operands must be integer types of the same type.
- Shift operands must be integer types; the shift count is interpreted as an unsigned value. A shift count greater than or equal to the bit width is undefined behavior.
- Pointer equality and relational comparison compare addresses as unsigned integers.
- Pointer addition and subtraction require a pointer to a sized type and an integer operand.

### 6.5 Assignment

Assignment is a statement, not an expression:

```
lvalue = expr;
lvalue += expr;
lvalue -= expr;
lvalue *= expr;
lvalue /= expr;
lvalue %= expr;
lvalue &= expr;
lvalue |= expr;
lvalue ^= expr;
lvalue <<= expr;
lvalue >>= expr;
```

The left-hand side must be an lvalue: a variable, dereference, field access, or array index. The right-hand side must be assignable to the left-hand side's type without implicit narrowing. Compound assignments have the same type rules as the corresponding binary operator.

### 6.6 Integer literal typing

An integer literal has an untyped integer value. It is converted to the expected integer type if the value fits. If no expected type is available:

1. If the value fits in `i32`, the literal has type `i32`.
2. Otherwise, if the value fits in `u32`, the literal has type `u32`.
3. Otherwise, it is a compile-time error; use an explicit `as i64` or `as u64` context.

### 6.7 Casts

`expr as Type` converts between:

- Integer types, truncating or sign/zero-extending as appropriate.
- Integer and `bool`? No. `bool` cannot be cast to or from integers implicitly; use an explicit comparison or `if`.
- Pointers and integers (`*T as u32`, `u32 as *T`).
- Pointer types (`*T as *U`, `*T as *void`).
- Enums and `i32` (`Color as i32`, `i32 as Color`).
- Function pointers and integers, if needed for low-level code.

Casts never insert runtime checks. Casting an out-of-range integer to an enum is allowed but the resulting value may not match any variant.

### 6.8 Struct literals

```
Point { x: 1, y: 2 }
```

All fields must be initialized exactly once, in any order. Missing or duplicate fields are compile-time errors. Struct literals may be used as expressions. In contexts where a block could begin (for example an `if` condition), parenthesize the literal:

```ego
if ((Point { x: 0, y: 0 }).x == 0) { ... }
```

### 6.9 Function calls

```
callee(arg0, arg1, ...)
```

- The callee may be a function name, a function pointer, or a path to an imported function.
- The number and types of arguments must match the function type.
- Arguments are evaluated left to right.
- There are no default arguments and no variadic calls in v0.1.

### 6.10 Field and index access

- `value.field` accesses a struct field.
- `pointer->field` is shorthand for `(*pointer).field`.
- `array[index]` accesses an array element.
- `pointer[index]` is shorthand for `*(pointer + index)`.

### 6.11 Evaluation order

Operands are evaluated left to right, except that `&&` and `||` short-circuit. The order of evaluation of function arguments is left to right. There is no unspecified evaluation order.

## 7. Statements

### 7.1 Blocks

A block is `{ ... }` and introduces a new lexical scope. Declarations inside a block are visible until the end of the block. Shadowing is allowed.

### 7.2 Local bindings

```
let name: Type = expr;
let name = expr;
var name: Type;
var name: Type = expr;
var name = expr;
```

- `let` bindings are immutable: they cannot be assigned after initialization.
- `var` bindings are mutable.
- The type may be omitted when an initializer is present; it is inferred from the initializer.
- `var name: Type;` zero-initializes the variable.
- `let` requires an initializer.
- Locals are allocated on the stack unless the compiler can keep them in registers.

### 7.3 Expression statements

```
expr;
```

The expression is evaluated for its side effects. Its value is discarded. A bare expression statement must be a call, assignment, or other expression with a possible side effect; otherwise the compiler warns.

### 7.4 `if`

```
if (condition) statement
if (condition) statement else statement
```

The condition must have type `bool`. `else` binds to the nearest unmatched `if`.

### 7.5 `while`

```
while (condition) statement
```

The condition must have type `bool`. `break` exits the loop; `continue` jumps to the next condition check.

### 7.6 `for`

```
for (init; condition; step) statement
```

- `init` may be a `let`/`var` declaration, an assignment, or an expression, or it may be empty.
- `condition` must have type `bool` and may be empty (treated as `true`).
- `step` may be an assignment or an expression, or it may be empty.
- `init`, `condition`, and `step` are separated by semicolons.
- The loop body introduces a new scope. Variables declared in `init` are visible in the condition, step, and body.

### 7.7 `match`

```
match (value) {
    0 => { ... }
    1, 2 => { ... }
    else => { ... }
}
```

- `value` must be an integer or enum type.
- Each arm lists one or more compile-time constant integer expressions.
- Arms are tested in order.
- `else` is required in v0.1.
- A matched arm executes its statement and then control continues after the `match`.
- There is no fallthrough.

### 7.8 `return`

```
return;
return expression;
```

A `void` function returns with `return;`. A non-`void` function must return a value. Falling off the end of a non-`void` function is a compile-time error.

### 7.9 `break` and `continue`

`break;` exits the innermost `while` or `for` loop. `continue;` starts the next iteration of the innermost loop. Using either outside a loop is a compile-time error.

## 8. Semantics

### 8.1 Integer arithmetic

- All integer arithmetic is defined modulo `2^N` for the type's bit width `N`.
- Signed overflow wraps two's complement; it is not undefined behavior.
- Division truncates toward zero.
- Remainder has the sign of the dividend.
- Division by zero raises an arithmetic exception at runtime.
- Shifts by an amount greater than or equal to the bit width are undefined behavior.
- Bitwise operators operate on the two's-complement representation.

### 8.2 Boolean and comparison

- `bool` is a distinct type. Integers do not implicitly convert to `bool`.
- `true` is represented as 1 and `false` as 0.
- Comparisons produce `bool`.
- Logical operators require `bool` operands.

### 8.3 Pointers

- Pointers are 32-bit addresses.
- Pointer arithmetic scales by the pointee size.
- Comparing pointers of different types requires a cast.
- A pointer to one past the end of an array may be formed and compared, but dereferencing it is undefined behavior.
- Dereferencing an invalid pointer is undefined behavior.

### 8.4 Structures and arrays

- Assignment copies the entire value.
- Passing a struct or array to a function requires an explicit pointer.
- Returning a struct or array requires an out-pointer.
- Struct and array layout follows the ABI.

### 8.5 Memory management

- The language has no implicit allocation.
- Local variables live on the stack.
- Dynamic memory is obtained from the standard library allocator.
- Freeing memory and continuing to use it is undefined behavior.
- Reading uninitialized heap memory is undefined behavior.
- `var` locals are zero-initialized; heap allocations are not.

### 8.6 Runtime traps

The following conditions cause a runtime trap:

- Division by zero.
- Dereferencing an invalid address (hardware access fault).
- Executing an illegal instruction.
- A failed assertion from the standard library.

There is no exception handling. A trap in user mode terminates the process; a trap in the kernel is a fatal error.

## 9. Compile-time constants

A constant expression may contain:

- Integer, character, boolean, and string literals.
- References to `const` declarations.
- Enum variant references.
- `sizeof` and `alignof`.
- Unary and binary operators on constant expressions.
- Casts between integer types.
- Parentheses.

Constant expressions may not contain:

- Addresses of variables or functions.
- Function calls.
- Assignments.
- Dereferences.
- Array indexing, unless the compiler can fold it safely.

`const` declarations, enum values, array lengths, and global initializers require constant expressions.

## 10. Grammar

The following EBNF is normative for the parser. Terminals in quotes are literal tokens. `IDENT`, `INT`, `CHAR`, `STRING`, and `TYPE` are lexical tokens. `TYPE` includes primitive type names and user-defined type names.

```ebnf
program        = { import | declaration } ;

import         = "import" STRING [ "as" IDENT ] ";" ;

declaration    = [ "pub" ] (
                     const_decl
                   | type_decl
                   | struct_decl
                   | enum_decl
                   | extern_fn
                   | fn_decl
                   | global_var
                 ) ;

const_decl     = "const" IDENT ":" type "=" const_expr ";" ;

type_decl      = "type" IDENT "=" type ";" ;

struct_decl    = "struct" IDENT "{" [ field { "," field } [ "," ] ] "}" ;
field          = IDENT ":" type ;

enum_decl      = "enum" IDENT "{" enum_variant { "," enum_variant } [ "," ] "}" ;
enum_variant   = IDENT [ "=" const_expr ] ;

extern_fn      = "extern" "fn" IDENT "(" [ param_list ] ")" [ "->" type ] ";" ;

fn_decl        = "fn" IDENT "(" [ param_list ] ")" [ "->" type ] block ;
param_list     = param { "," param } ;
param          = IDENT ":" type ;

global_var     = global_let | global_var_decl ;
global_let     = "let" IDENT ":" type "=" const_expr ";" ;
global_var_decl = "var" IDENT ":" type [ "=" const_expr ] ";" ;

type           = primitive_type
               | "*" type
               | "[" const_expr "]" type
               | "fn" "(" [ type_list ] ")" [ "->" type ]
               | IDENT
               | "(" type ")" ;
primitive_type = "i8" | "i16" | "i32" | "i64"
               | "u8" | "u16" | "u32" | "u64"
               | "usize" | "isize" | "bool" | "char" | "void" ;
type_list      = type { "," type } ;

block          = "{" { statement } "}" ;

statement      = block
               | let_stmt
               | var_stmt
               | if_stmt
               | while_stmt
               | for_stmt
               | match_stmt
               | return_stmt
               | break_stmt
               | continue_stmt
               | assign_stmt
               | expr_stmt ;

let_stmt       = let_decl ";" ;
var_stmt       = var_decl ";" ;
let_decl       = "let" IDENT [ ":" type ] "=" expr ;
var_decl       = "var" IDENT [ ":" type ] [ "=" expr ] ;

if_stmt        = "if" "(" expr ")" statement [ "else" statement ] ;
while_stmt     = "while" "(" expr ")" statement ;

for_stmt       = "for" "(" [ for_init ] ";" [ expr ] ";" [ for_step ] ")" statement ;
for_init       = let_decl | var_decl | assignment | expr ;
for_step       = assignment | expr ;

match_stmt     = "match" "(" expr ")" "{" { match_arm } "}" ;
match_arm      = ( const_expr { "," const_expr } | "else" ) "=>" statement ;

return_stmt    = "return" [ expr ] ";" ;
break_stmt     = "break" ";" ;
continue_stmt  = "continue" ";" ;
assign_stmt    = assignment ";" ;
expr_stmt      = expr ";" ;

assignment     = lvalue assign_op expr ;
assign_op      = "=" | "+=" | "-=" | "*=" | "/=" | "%="
               | "&=" | "|=" | "^=" | "<<=" | ">>=" ;
lvalue         = IDENT
               | "*" unary
               | lvalue "." IDENT
               | lvalue "->" IDENT
               | lvalue "[" expr "]" ;

expr           = logical_or ;
logical_or     = logical_and { "||" logical_and } ;
logical_and    = bit_or { "&&" bit_or } ;
bit_or         = bit_xor { "|" bit_xor } ;
bit_xor        = bit_and { "^" bit_and } ;
bit_and        = equality { "&" equality } ;
equality       = relational { ( "==" | "!=" ) relational } ;
relational     = shift { ( "<" | "<=" | ">" | ">=" ) shift } ;
shift          = additive { ( "<<" | ">>" ) additive } ;
additive       = multiplicative { ( "+" | "-" ) multiplicative } ;
multiplicative = cast { ( "*" | "/" | "%" ) cast } ;
cast           = unary { "as" type } ;
unary          = ( "-" | "!" | "~" | "&" | "*" ) unary
               | ( "sizeof" | "alignof" ) ( "(" type ")" | unary )
               | postfix ;
postfix        = primary { "[" expr "]" | "." IDENT | "->" IDENT | "(" [ arg_list ] ")" } ;
primary        = INT | CHAR | STRING | "true" | "false" | "null"
               | path
               | "(" expr ")"
               | struct_literal ;
path           = IDENT [ "." IDENT ] ;
arg_list       = expr { "," expr } ;
struct_literal = path "{" [ field_init { "," field_init } [ "," ] ] "}" ;
field_init     = IDENT ":" expr ;

const_expr     = expr ;
```

The grammar is ambiguous in a few places that the parser resolves with context:

- `IDENT "{"` is a struct literal in expression position, but a declaration or block in statement position. The parser uses the current context.
- `sizeof`/`alignof` may take a type or an expression. If the token after the keyword is `(`, the parser attempts to parse a type; if that fails, it parses an expression.
- `lvalue` and `unary` overlap; assignment targets are validated during semantic analysis.

## 11. Standard library

The standard library is written in Ego and split into freestanding and hosted parts.

| Module | Purpose |
|--------|---------|
| `std/core.ego` | `panic`, `assert`, basic constants, `min`/`max` helpers |
| `std/mem.ego` | `memcpy`, `memmove`, `memset`, `memcmp` |
| `std/alloc.ego` | Bump and free-list allocators; `alloc`, `free`, `realloc` |
| `std/string.ego` | `strlen`, `strcmp`, `strncmp`, `strcpy`, `strncpy`, `strchr`, `strrchr` |
| `std/io.ego` | `putchar`, `getchar`, `print`, `println`, integer and hex printing |
| `std/fmt.ego` | Small formatting helpers without varargs |
| `std/sys.ego` | Syscall wrappers; available only when targeting the OS |

`std/io.ego` exposes explicit functions rather than a variadic `printf`:

```ego
pub fn print(s: *u8);
pub fn println(s: *u8);
pub fn print_i32(v: i32);
pub fn print_u32(v: u32);
pub fn print_i64(v: i64);
pub fn print_hex(v: u32);
pub fn putchar(c: char);
pub fn getchar() -> i32;
```

The freestanding subset used by the kernel includes `core`, `mem`, `alloc`, and `string`. The kernel provides its own console output through `std/sys.ego` or directly through MMIO.

## 12. Compiler pipeline

The reference compiler is organized as a sequence of well-defined passes:

1. **Lexing** — produce tokens with source locations.
2. **Parsing** — produce an abstract syntax tree (AST).
3. **Import resolution** — load and parse imported modules; detect cycles.
4. **Name resolution** — bind identifiers to locals, globals, functions, types, and modules.
5. **Type checking** — validate all expressions, statements, calls, assignments, and returns.
6. **Constant evaluation** — evaluate `const` declarations, enum values, array lengths, and global initializers.
7. **Lowering** — translate the typed AST to a three-address intermediate representation (IR) with basic blocks.
8. **Optimization** — optional constant folding, copy propagation, and dead-code elimination.
9. **Register allocation** — linear scan over the IR.
10. **Code generation** — emit Ego assembly.
11. **Assembly and linking** — produce an EGOEXE image.

The compiler must be deterministic: the same input and options must produce byte-identical output.

The code generator lowers conditional branches whose target is outside the B-type range to an inverted short branch over a `jal`. Calls outside the J-type range use a register-indirect trampoline. This keeps the generated code correct for functions and modules larger than the raw branch encodings allow.

### 12.1 Intermediate representation

The IR is a simple, typed, three-address form:

- Each instruction has at most one result and at most two operands.
- Control flow is expressed with basic blocks and explicit branches.
- Memory operations are explicit loads and stores.
- Function calls are explicit.
- The IR is SSA-like for scalars but does not require a full SSA construction in v0.1; a simple virtual-register form is sufficient.

The exact IR is an implementation detail, but it must be documented in the compiler source and must be stable enough for testing.

### 12.2 Diagnostics

Errors are reported as:

```
file.ego:line:column: error: message
```

Warnings use `warning:` instead of `error:`. The compiler exits with a nonzero status if any errors are emitted. The first error does not stop compilation; the compiler reports as many independent errors as it can.

## 13. Bootstrap plan

The compiler is bootstrapped in stages:

1. **Stage 0** — a compiler written in Zig implements Ego 0.1 and emits Ego assembly. It is the only trusted binary.
2. **Stage 1** — the Ego compiler source is compiled by stage 0.
3. **Stage 2** — stage 1 compiles the Ego compiler source again.
4. **Fixed point** — stage 1 and stage 2 must produce byte-identical compiler images and byte-identical output for the entire test suite.

The bootstrap is considered successful only when the fixed-point test passes. Until then, the Zig compiler is the reference implementation.

### 13.1 Self-hosting constraints

The Ego compiler must use only language features that it implements. In particular:

- No host-language FFI beyond the Zig standard library, no external libraries, and no host-specific behavior.
- File I/O goes through `std/sys.ego` or a small host abstraction.
- The compiler must not depend on undefined behavior.
- The compiler must produce deterministic output.
- The compiler must be able to compile itself with the same flags used for normal programs.

The reference host compiler is built in Zig's `ReleaseSafe` mode, so bounds checks, integer-overflow checks, and other safety checks remain enabled. Debug builds may add further runtime checks; neither mode may change the compiler's observable output.

### 13.2 Bootstrap test suite

The test suite includes:

- **Lexer and parser tests** — token streams and AST shapes.
- **Type-checking tests** — valid and invalid programs with expected diagnostics.
- **Code-generation tests** — small programs with expected assembly or expected runtime output.
- **Conformance tests** — programs that exercise every language feature.
- **Regression tests** — every fixed bug gets a test.
- **Bootstrap tests** — stage 0 → stage 1 → stage 2 fixed point.

## 14. Examples

### 14.1 Hello world

```ego
import "std/io.ego";

pub fn main(argc: i32, argv: **u8, envp: **u8) -> i32 {
    io.println("hello, ego");
    return 0;
}
```

### 14.2 Factorial

```ego
import "std/io.ego";

fn factorial(n: u32) -> u32 {
    if (n <= 1) {
        return 1;
    }
    return n * factorial(n - 1);
}

pub fn main(argc: i32, argv: **u8, envp: **u8) -> i32 {
    var i: u32 = 0;
    while (i <= 10) {
        io.print_u32(i);
        io.print("! = ");
        io.print_u32(factorial(i));
        io.println("");
        i += 1;
    }
    return 0;
}
```

### 14.3 Structures and pointers

```ego
pub struct Node {
    value: i32,
    next: *Node,
}

fn sum(list: *Node) -> i32 {
    var total: i32 = 0;
    var p: *Node = list;
    while (p != null) {
        total += p->value;
        p = p->next;
    }
    return total;
}

pub fn main(argc: i32, argv: **u8, envp: **u8) -> i32 {
    var a: Node = Node { value: 1, next: null };
    var b: Node = Node { value: 2, next: &a };
    var c: Node = Node { value: 3, next: &b };
    return sum(&c);
}
```

### 14.4 Enums and match

```ego
pub enum TokenKind {
    Eof,
    Identifier,
    Number,
    Punctuation,
}

fn describe(kind: TokenKind) -> *u8 {
    match (kind) {
        TokenKind.Eof => { return "end of file"; }
        TokenKind.Identifier => { return "identifier"; }
        TokenKind.Number => { return "number"; }
        TokenKind.Punctuation => { return "punctuation"; }
        else => { return "unknown"; }
    }
}
```

### 14.5 Arrays

```ego
fn fill(a: *u32, n: usize, value: u32) {
    var i: usize = 0;
    while (i < n) {
        a[i] = value;
        i += 1;
    }
}

pub fn main(argc: i32, argv: **u8, envp: **u8) -> i32 {
    var buffer: [16]u32;
    fill(&buffer[0], 16, 7);
    return buffer[3] as i32;
}
```

## 15. Undefined behavior

The following are undefined behavior in Ego v0.1:

- Dereferencing a null or invalid pointer.
- Accessing an array out of bounds.
- Using memory after it is freed.
- Reading uninitialized heap memory.
- Shifting by a count greater than or equal to the bit width.
- Signed integer overflow is **not** undefined; it wraps.
- Data races, if threading is ever added.
- Violating the ABI or calling a function through an incompatible function pointer.
- Writing to a string literal.

Undefined behavior may be diagnosed by the compiler or runtime, but is not required to be.

## 16. Future work

- Slices (`[]T`) and string slices.
- Algebraic enums with payloads and exhaustive `match`.
- Generic functions and data structures.
- A `defer` statement.
- Variadic functions with a defined `va_list` ABI.
- A standard formatting library with a safe builder.
- Floating-point types if the ISA gains an FPU.
- Threads and atomics with a memory model.
- A package manager and build manifest.
- Source-level debug information beyond the EGOEXE symbol table.

None of these are required for the self-hosting milestone.
