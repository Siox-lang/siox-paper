# siox Phase 1 — Digital Language Specification

This document defines Phase 1 of siox: the digital HDL layer — a usable digital
language with a parser, type checker, elaborator, event-driven simulator,
native test output, and waveform output. Analogue domains and schematic/design syntax are
left for later phases ([roadmap.md](roadmap.md)). It is the authority for exact
syntax and semantics; for how the pipeline is built see
[architecture.md](architecture.md), and for the library [std.md](std.md).

---

## At a glance

A quick tour of what siox can express today; the rest of this document is the
precise reference.

### Structure

- **Entities and impls.** An `entity` declares ports; an `impl` gives its
  behaviour. Entities take parameters (`Counter<W: integer>`), instantiate
  sub-entities, and connect ports — including **struct/bus bundles** and
  **`inout` tristate nets** that resolve parallel drivers.
- **Instance hierarchy.** A design is a tree of instances; each lowers into its
  own signals with connections wired as drivers.
- **Type-strict declarations.** Every `let` declares its type —
  `let name: T [= value]`; a bare `let x = e` is rejected (`E-P012`). One form
  for signals, locals, and instances (`let dut: Sub = { .a = a };`).
- **Connection forms.** Ports connect two ways, like a struct literal: explicit
  (`.a = x`, by name) or positional (`{ x, y }`, by declaration order). Ports
  may also be wired post-declaration through the instance
  (`let dut: Sub; dut.a = x; y = dut.y;`). A struct literal also supports
  **spread-update** — `{ ..base, .x = v }` takes every field from `base` and
  overrides the listed ones.
- **An unconnected input acts as unset.** An input port that nothing connects
  reads the value a signal of its type starts with (0 for an `integer`, `'U'`
  for a `Logic` and for each element of a vector of it), and the build says so with the warning `unconnected_input`
  (W-P012). VHDL allows an open input only for a port with a default
  expression; Siox has no port defaults. An output may stay unconnected.
- **Instance arrays.** `let stage: [Sub; N];` declares and builds `N`
  instances, `stage[0]` to `stage[N - 1]`. `stage[i] = Sub { .a = x }`, or
  name-less `stage[i] = { .a = x }` (the element type being known), is sugar
  that connects that slot's ports — an `in` port to its value, an `out` port to
  the signal it drives, an `inout` to its net — as do port writes
  (`stage[i].a = x; y = stage[i].y;`); `stage[i] = {}` connects nothing. A
  slot nothing wires still exists and simulates on its default inputs, which
  is a constant in the waveform: in an array wired element by element that is
  the warning `unwired_instance` (W-P021), otherwise each unconnected input's
  `unconnected_input` (W-P012). In a testbench, a `for`
  over constant bounds that touches an instance array is a generate loop like
  a design's.
- **Generate constructs.** A `for i in a..b { .. }` loop unrolls over a static
  range (instances *and* per-iteration drivers), and a generate-`if`/`else`
  with a compile-time-constant condition selects which branch is built. The two
  nest, so hardware structure can be parameterized: `for i { if i < N { stage[i]
  = Sub { .. } } }`. A non-constant condition stays a behavioral `if`.
  The range is **directional and inclusive**, like a declared index range:
  `0..2` is 0, 1, 2 and `2..0` is 2, 1, 0, so a range never counts zero
  iterations. `for i in 0..(N - 1)` with `N = 0` is therefore `0..-1` — two
  iterations counting down, not none. An index that lands outside the array it
  subscripts is `E-P003`, whether it was written as a literal or arrived by
  unrolling or parameter substitution. A slot may be inside a declared entity
  array yet omitted by a generate condition; referencing one of its ports is
  `E-P022` (“instance was not elaborated”), while leaving that slot unused is
  legal.
- **Generate-scope signals.** A `let` in a generate body that a process of
  the body uses or that a port of an instance of the body is connected to is a
  signal of that scope, as a signal declared in a VHDL
  `generate` block, named the way the generate's instances are. A labelled
  generate is a scope, and a labelled loop one scope per iteration: in
  `stages: for k in 0..2 { let r: unsigned<8>; .. }` each iteration has its
  own `r`, named `stages[0].r` to `stages[2].r` beside the iteration's
  instances (`stages[0].s`), and labelled generates nest
  (`rows[0].cols[1].cell`). An unlabelled loop opens no scope, so its index
  goes on the signal (`r[0]`), as its instances are numbered (`s_0`). A
  signal that is itself an array keeps its own index after the scope's
  (`stages[0].w[1]`). Every iteration's signal has one type, which may not
  name a loop variable, and only a signal of an unlabelled generate `if` may
  have an initializer. The branches of a generate `if` may each declare the
  same signal with one type; a branch that is not built leaves its signals
  undriven without a warning. The signals are private to the generate, as a
  scoped block's members are (`E-P024` from outside); an unlabelled
  generate names them in the implementation's namespace, so two declaring
  the same name collide (`E-P002`).
- **Generate labels.** A structural `for` or `if` may carry a VHDL-style label,
  which makes it a scope in the elaborated hierarchy. `stages: for k in 0..2
  { let s: Stage = { .. }; }` has one child per iteration, keyed by the loop
  value in square brackets: `stages[0].s`, `stages[1].s`, `stages[2].s`.
  `tap: if DEBUG { let t: Probe = { .. }; } else { let t: Stub = { .. }; }`
  has one child, filled by whichever branch is taken, so the path `tap.t` is
  the same either way. One label covers the whole `if`/`else if`/`else`
  chain. The path spelling is the same in `--emit tree`, IR signal names, VCD/FST
  scopes and the debugger. A label is never required. An unlabelled loop
  names its instances in the parent's namespace with its indices appended,
  outermost first (`s_0`, `s_0_1`), and a collision with another name there
  is `E-P002`; a label avoids it. A label inside an unlabelled loop carries that
  loop's index (`pair_0.z`). Labels share the implementation's member
  namespace with `let`s, processes and functions (`E-P002` on a duplicate).
  Inside a process or function, `for` and `if` are control flow and take no
  label.
- **Where an entity may be instantiated.** Only at the root layer of another
  entity's body, or inside a generate `for`/`if` — not in a process (an `if` on
  a signal), not in a `match` arm, not in a function. Those are `E-P020`.
  Instantiation is structural and happens once, at elaboration, so a construct
  that selects at run time cannot bring hardware into being; and a function
  that could instantiate could bring a *process* into being, which only an
  entity may do. Drive an instance's ports from a process instead of
  instantiating inside one.

### Logic

- **Concurrent vs. sequential are explicit.** A continuous assignment outside
  a `process` (`count = value;`) is its own concurrent driver. A `process { … }`
  runs concurrently with every other process, while the statements inside it
  execute in source order. Event control is still inferred from expressions
  such as `clk.rising()`, `x::event`, and `x::old`.
- **Nine-value logic.** `Logic` is the full **IEEE 1076-2019** `std_ulogic`
  value set — `'U','X','0','1','Z','W','L','H','-'` — with the `std_logic_1164`
  `and`/`or`/`not`/`xor`/… truth tables and `resolved` parallel-driver
  resolution (verified cell-for-cell against a reference simulator). `Bit` is
  the two-value scalar. Vector metavalues propagate through storage, copies,
  arithmetic, comparisons, and logical operators, including vectors whose
  value/discriminant storage crosses machine-word boundaries. There is no
  dedicated clock type — any `Logic`/`Bit` signal is a clock when edge detection
  (`clk.rising()`/`clk.falling()`) is applied to it.
- **Logic encoding is a std contract.** `std::logic::LogicEncoding` defines the
  packed value bit, the two ordinary binary values, high impedance, and
  VHDL-style X01 normalization as methods over the enum. Elaboration evaluates
  that impl and the scalar operator bodies into `Design` metadata/tables.
  Source order, discriminant values, unknown classification, and truth tables
  are therefore not duplicated in compiler or backend code.
- **`'c'` is a value, `"c"` is a string.** A character literal (`'0'`, `'Z'`,
  an enum variant like `'a'`) is a single `Bit`/`Logic`/`Char`/enum value; a
  double-quoted `"…"` is fixed text, a `[Char; N]`, and never stands in for one
  scalar — so an enum array is written `{'a', 'b'}`, not `"ab"`. Bit vectors use
  a plain string `"0101"` (logic values by context) or a radix prefix `o"17"` /
  `x"AB"`.
- **Numeric vectors.** `unsigned<N>` / `signed<N>` are library types built on `Logic`
  vectors; signedness lives in the operator impls (signed's arithmetic shift,
  signed division and comparison), not in a type flag.
- **Bit operations.** Slices (`a[7..4]`, direction-aware: `a[4..7]` is the
  same bits in reversed order, where VHDL rejects a slice against the
  direction of its prefix), concatenation
  (`{hi, lo}`, also as an assignment target), and bit-pattern `match`
  (`"01--"` with `-` don't-cares, or `x"A?"` at nibble granularity).
- **Array literals.** `[a, b, c]` builds an array value one element at a time
  (`table = [10, 20, 30, 40]`), distinct from `{..}` concatenation.

### Types and generics

- Generics with trait bounds, `where` clauses, and recursive type arguments
  such as `Outer<Box<unsigned<8>>>`.
- **One operator trait** — `impl Add<In, Out> for T`; comparisons
  are the `Eq`/`Ord` traits, whose methods return `Bool`.
- **Methods** — `recv.method(args)` on a value's inherent or trait impl
  (`impl T { fn m(..) }`); value-returning methods inline into an
  expression, statement methods (`s.send(v)`) inline as drivers on the
  receiver's fields.
- **Container-relative visibility** — module items, struct fields, and
  inherent methods are private by default; `pub` exports them. Entity ports
  and trait methods are interface members and need no separate `pub`.
- **Tuples** — `(A, B)` values, `t.0` positions, `let (q: A, r: B) = e;`,
  and `match (a, b) { .. }` over several values at once; a tuple is the struct
  whose fields are its positions (§3.7a).
- **Newtypes** — `enum B(A);` / `struct B(A);` reuse a representation under a
  new identity, with the derivation conversion synthesised automatically.
  Derivation never adds members or generally inherits behaviour; bigger types
  are built by composition. A struct over an array (`struct Pair([unsigned<8>;
  2]);`, generic or not) is an ordinary struct of one position, `.0`, holding
  the array, as a tuple struct holds its positions. It is a **vector family**
  — packed, sized `Word<8>` — only when declared `#[vector] struct
  Word([Logic]);`, as std's `unsigned` and `signed` are (Rust's opt-in,
  `#[repr(simd)]`). A vector family forwards constrained blanket
  implementations declared for its array base.
- Declarative attributes: declared `attr keep: Bool for let = false;`, bound
  `attr keep for probe = true;`, read `probe::keep`, including type-targeted
  ones. `#[…]` is only for compiler directives (`#[test]`).
- System attributes for metadata: `x::length`, range bounds `x::high`/`x::low`/`x::left`/`x::right`/`x::ascending`.

### Diagnostics

Every diagnostic has a stable code. Beyond errors, the compiler lints for
possible latches, unused imports, combinational loops (a signal that feeds
itself with no register in the path), and non-exhaustive / unreachable match
arms; `#[allow(…)]`/`#[deny(…)]` and `-A`/`-D` set each lint's level, as in
rustc (§3.5a). Independent drivers on a type without `Resolve` are the E-P014 conflict
error; drivers on a type with `Resolve` are intentional and do not warn. Type
errors carry targeted fix-it help — e.g. a string literal used where a single
value is wanted (`Logic = "0"`) points at the character literal `'0'`.

Simulating and testing designs is covered in [simulation.md](simulation.md) and
[testing.md](testing.md); `extern "C"`, editor, and compiler embedding in
[interoperability.md](interoperability.md).

---

## 1. Phase 1 goal

Phase 1 creates the digital core of siox.

It should support:

- Modules and imports.
- Public/private items.
- Type aliases.
- Structs.
- Enums.
- Entities.
- Implementations.
- Traits.
- Digital directions: `in`, `out`, `inout`.
- Parameterized entities and structs.
- Digital system attributes: `'event`, `'old`.
- Derived clock helpers such as `clk.rising()`, `clk.falling()`, `clk.edge()`.
- Digital simulation with delta cycles.
- Combinational assignments.
- Sequential/event-controlled assignments.
- Test entities.
- Assertions.
- Waveform output.

It should not support yet:

- Analogue `domain`.
- `across` / `through` quantities.
- `'ddt`.
- Analogue solvers.
- Mixed-signal bridges such as `sample`, `hold`, `cross`, `quantize`.
- Schematic/design language.
- Layout attributes such as `#[pos = ...]`.
- Synthesis backend.

Phase 1 is simulation-first.

---

## 2. Core principle

The digital language describes hardware behavior using a small number of core constructs.

```text
entity
    external hardware interface

impl
    behavior / implementation of an entity or type

struct
    ordinary grouped digital data shape

enum
    finite value domain

trait
    compile-time behavior/interface contract

use
    import

type
    transparent type alias

attr
    metadata attribute declaration or binding

#[...]
    compiler directive (`#[test]`)

::
    module/type paths, enum variants, static members, and attributes

.
    instance fields and methods

=
    declaration initialization, assignment, connection, or update depending on context
```

The language should avoid extra syntax where context is enough.

**Bindings are type-strict.** Every `let` declares its type — `let name: T`,
optionally with a value `let name: T = value`. The type is never inferred from
the value: a bare `let x = e` is an error (`E-P012`). This is the single
declaration form for signals, locals, and instances alike; an instance's
connections are a name-less block that takes its type from the annotation:

A `let` is in scope after it: in `let x: T = x + 1;` the initializer reads an
outer `x`.

```siox
let count: unsigned<8>;                    // signal, starts at all 'U'
let value: unsigned<8> = 0;                // signal that starts at 0
let dut: Counter<W = 8> = { clk, rst, count };      // instance
let dut: Counter<W = 8>;               // instance, ports wired after
```

`let` covers both data and instances — an entity type simply constructs an
instance rather than a value. `const`, by contrast, is a compile-time value, so
an entity may **never** be declared `const` (`const dut: Counter = ..` is an
error, `E-P013`): a hardware instance is not a constant.

---

## 3. Phase 1 hard rules

These rules should be considered frozen for Phase 1.

### 3.1 Entity bodies are interface-only

An `entity` declares the external boundary of a component.

Allowed inside an entity body:

- Digital input ports.
- Digital output ports.
- Digital bidirectional ports.
- Bus/interface fields.
- Plain interface fields where direction is encoded in the type or mode.

Not allowed inside an entity body in Phase 1:

- `const` declarations.
- Internal signals/state.
- Behavior.
- Equations.
- Local helper variables.
- Instantiations.

Valid:

```siox
entity Counter<W: integer> {
    clk: Bit in,
    rst: Logic in,
    en: Bit in,

    count: unsigned<W> out
}
```

Invalid:

```siox
entity Counter {
    const W: integer,      // invalid in entity body
    let value: unsigned<8>,  // invalid in entity body

    clk: Bit in,
    count: unsigned<W> out
}
```

Reason: an entity is the interface. Parameters that define the shape or behavior of an entity go in `<...>`, not inside the entity body.

---

### 3.1.1 Visibility follows the owning container

Module declarations are private to their declared module by default. The
boundary is the `module a::b;` path, not a source file: two files declaring the
same module share its private declarations. Add `pub` to export an item:

```siox
module devices::spi;

entity InternalHelper { done: Bit out }  // private to devices::spi
pub entity SpiMaster { mosi: Bit out }   // exported

fn helper() -> integer { return 0; }     // module-private
pub fn utility() -> integer { return 1; }
```

The module path is part of declaration identity. Separate modules may therefore
export the same entity leaf (`a::Root`, `b::Root`); a qualified path or import
selects one. If both are roots of the same compilation, tree/IR/waveform output
qualifies their root scopes. Likewise, `sioxc --top Root` is rejected when the
leaf is ambiguous and `sioxc --top a::Root` selects exactly that declaration.
Struct identity follows the same module rule. `a::Pair` and `b::Pair` retain
independent fields, representation widths, constructors, inherent methods,
constants, and privacy domains; a `pub` field or method on one never changes
the visibility of the other.

A struct's fields describe representation and are private to the owning type
by default. Any implementation of that exact type in its defining module may
inspect and construct the representation, including an `impl` in another file
belonging to the same module. Unrelated functions and implementations cannot
use those fields merely because they share the module. They may use only fields
marked `pub`, and cannot use a struct literal when any field is private:

```siox
pub struct Counter {
    value: unsigned<32>,
    pub maximum: unsigned<32>
}

impl Counter {
    fn reset() { self.value = 0; }          // private to Counter impls
    pub fn limit() -> unsigned<32> {        // exported type API
        return self.maximum;
    }
}
```

Inherent impl ownership follows Rust's coherence shape: writing an `impl
Counter` in a foreign module is rejected. Member privacy is deliberately
narrower than Rust's module-level field privacy: only implementations of
`Counter` receive access to its private representation. A trait impl receives
that access only when declared in the type's own module, as one written by
`#[derive]` always is; targeting a foreign type never grants representation
access. Extensions from elsewhere must use
traits and the type's public API. A trait impl follows Rust's orphan rule
(`E-P026`): the trait, or the implementing type, or a type argument of the trait
before any bare type parameter, must belong to the same package, so
`impl Add<integer, integer> for integer` in a program is an error and nothing a
library defines changes its meaning; `core` and `std` are one package, each
library its own. An operator word is part of its trait: a word no other package
implements for those types (`"nxor"` on `unsigned`) is the program's own and
legal, and two libraries that add the same one cannot be used together. `Assign`
is exempt, so `impl<T> Assign<Box<T>> for T` stays legal. A type alias and a compiler kernel type are
not new nominal owners, so neither may receive an inherent impl. Public
function and method signatures, public struct fields, public entity ports, and
other exported interfaces may not name private types; such an interface would
be impossible for its users to name and is rejected.

Entity ports are structural interface endpoints, not ordinary fields. They
are inherently visible when the entity is visible, so `pub` on an individual
port is rejected as redundant. Its `in`, `out`, or `inout` suffix controls
direction, not visibility. State, constants, mode fields, and helper functions
declared in the entity's `impl` remain private. Access such as
`instance.hidden_state` is rejected even from the entity's module; only ports
form the structural instance interface, together with **entity methods**.
A `pub fn` (with its implicit receiver) on an entity is called on a direct
child instance, `fifo.push(x)` or `y = fifo.pop()`, and elaborates into ports:
`push#called: Bit in`, one `push#v: T in` per parameter and `pop#ret: R out`
on the child, with the wiring in the parent. A method's writes are
combinational strobes, active only while it is called; when it is not called,
every signal it writes falls back to its default. The result comes back in the
same cycle. An element of an instance array is called the same way:
`cells[1].get()` calls that element, and `cells[sel].get()` strobes the element
`sel` selects and reads its result. In hardware a method has one call site per
instance (a call in a loop counts as several, and a runtime-index call is the
call site of every element) and is called on a direct child only; a function
cannot return an entity. A testbench process calls in sequence, any number of
times: a call strobes the child until the process next waits, and drops when
that wait ends (`fifo.push(v); await clk.rising();` pushes once), and a
result is read once the call has settled. An entity may also expose a
public **associated function**, `pub static fn`, called as
`Entity::function(...)`. It has no instance scope,
cannot access ports or implementation state, and lowers like any other
namespaced function in hardware and testbench expressions.

**Receivers are implicit.** A member of an implementation or trait has a
receiver, as C++'s `this`, named `self` in its body; `static fn` marks one
without (`pub static fn at(v: integer) -> Counter`). Inside a member with a
receiver, a struct's field is also reachable by its bare name (`value` for
`self.value`, read or written), its newtype base's fields included; a
parameter or local of the same name shadows it, and a `static fn` sees no
fields. A `self` parameter under
`static fn`, and `static` on a module-level function, are errors, and so is
the old written `self` parameter (`fn get(self)`): the receiver is implicit. A
member that used to be receiver-free and is not marked `static` now has a
receiver, so a path call to it, or an impl of a trait's `static` member,
fails with a message naming `static fn`.

Trait methods similarly inherit the trait's visibility. An implementation
therefore writes `fn`, never `pub fn`; a private trait and its methods remain
usable throughout the trait's module. Inherent struct and view methods are
private to the owning implementation domain by default and may be exported
with `pub fn`. A member's effective visibility cannot exceed its owner: a
`pub fn` on a module-private type is callable throughout that module but does
not create an external API.
Trait identity includes its declaring module. Two modules may therefore export
traits with the same leaf name; an import or qualified path selects the exact
contract, and defaults or implementations from one trait never satisfy the
other. The exact builtin and standard-library declarations of compiler hook
traits such as `core::ops::Add` and `core::ops::LogicEncoding` remain
canonical language contracts, while nominal types appearing in their template
arguments retain their resolved module identity.
A user module may declare a same-named trait such as `protocol::From`; it stays
`protocol::From` and does not become the conversion hook merely because its
leaf spelling matches.
All split inherent impl blocks for one type share a member namespace. Repeating
a method, constant, state declaration, or mode field is an error instead of a
source-order override.

An applied view is an explicit structural interface over its backing struct.
The view may expose private backing fields through a port without making raw
`Struct.field` access public. This lets protocol storage remain encapsulated
while `Stream Source` and `Stream Sink` expose exactly the directional role
chosen by the entity interface. Because each projected field becomes part of
that interface, its type must still be public when the view is public. A public
view over `pub struct Bus { payload: PrivatePayload }` is rejected if it
projects `payload`, even though keeping the raw field private is otherwise
valid.

Privacy applies to construction wherever the literal occurs, not only at a
binding site. `Packet { .hidden = 1 }.public_field` cannot use a nested
expression to bypass a private representation; construction must happen in an
inherent `impl Packet` and be exposed through a public constructor method.

Newtype construction (`pub struct Id(integer);`) currently follows the
visibility of the newtype itself because the parenthesized representation has
no field modifier. If private tuple-style constructors are needed later, they
will require an explicit syntax rather than silently changing existing
conversion behavior.

---

### 3.2 Entity parameters are elaboration parameters

Entity parameters are written in `<...>`.

They must be known when the entity is specialized/instantiated.

Valid:

```siox
entity Counter<W: integer> {
    count: unsigned<W> out
}
```

Instantiation:

```siox
let c: Counter<W = 8> = {
    .count = count8,
};
```

or positional:

```siox
let c: Counter<8> = {
    .count = count8,
};
```

An argument that is more than a single term must be parenthesized. A bare `>`
would otherwise be ambiguous between "close the argument list" and "greater
than" — the problem Rust solves by requiring braces — so an argument is parsed
as one term and parentheses restore the rest:

```siox
Counter<(W * 2)>        // valid
Counter<W = (W + 1)>    // valid, named
Counter<W * 2>          // invalid: `*` needs parentheses
```

Type arguments may nest directly; no alias is required to disambiguate their
closing brackets:

```siox
struct Box<T> { value: T }
struct Pair<T, U> { left: T, right: U }

type Nested = Box<Box<unsigned<8>>>;
type Named = Pair<U = Box<unsigned<16>>, T = Box<Box<unsigned<8>>>>;
```

The parenthesis rule above applies to value expressions. A nested `<...>`
application is type-shaped and is retained as a type argument through parsing,
resolution, specialization, and layout.

Recommended Phase 1 restriction: do not allow mixing named and positional parameters in the same specialization.

Valid:

```siox
Counter<8>
Counter<W = 8>
```

Invalid:

```siox
Counter<8, MODE = Fast>
```

---

### 3.3 `const` is not an entity-field feature

In Phase 1, `const` may exist at module scope or inside implementation/function contexts, but not as entity interface fields.

Valid:

```siox
const DEFAULT_WIDTH: integer = 8;

entity Counter<W: integer> {
    count: unsigned<W> out
}
```

An implementation **binds** the parameters it uses and applies them to the
target, as Rust's `impl<T> Vec<T>` does: `impl<W: integer> Counter<W>`. The
binder introduces the names, so they are the implementation's own — writing
`impl<N: integer> Counter<N>` is the same implementation under a different
name, matched to the declaration by position. Neither
`impl Counter<W: integer>` (which uses `W` without binding it) nor a bare
`impl Counter` (which leaves the parameters implicit) is accepted.

Writing the parameter twice is deliberate: in Rust the binder is what makes an
argument a *variable* rather than a fixed value, and siox reads it the same
way. Every bound name must be applied to the target, or it would mean nothing
the target says.

An argument may instead be an integer constant, which **specializes** the
implementation to the instances with that value, as rustc's `impl Foo<3>`
does (owner ruling 2026-12-10):

```siox
impl<T, N: integer> Vector<T, N> { pub fn dot(b: Vector<T, N>) -> T { .. } }
impl<T> Vector<T, 3> { pub fn cross(b: Vector<T, 3>) -> Vector<T, 3> { .. } }
impl<T> Vector<T, 7> { pub fn cross(b: Vector<T, 7>) -> Vector<T, 7> { .. } }
```

A method is chosen from the receiver's type arguments, and a specialized
instance keeps the general implementation's methods: a `Vector<real, 3>` has
`dot` and `cross`, a `Vector<real, 5>` only `dot`. Specializations with
different constants may declare the same member; a general and a specialized
implementation may not (they overlap, rustc E0592). Only integer constants
specialize; a concrete type argument (`impl Counter<Bit>`) is still rejected.

Valid inside implementation if used as a local compile-time value:

```siox
impl<W: integer> Counter<W> {
    const MAX: unsigned<W> = (1 << W) - 1;
}
```

Invalid:

```siox
entity Counter {
    const W: integer,
    count: unsigned<W> out
}
```

Reason: entity fields are externally connected ports/interface terminals, not hidden configuration.

---

### 3.4 `use` imports, `type` aliases

Imports and aliases follow Rust, with one change: an import is renamed with
`=`, not `as`. Neither creates a runtime or local object.

```siox
use std::logic::Logic;                 // import one item
use std::logic::{Bit, Logic};          // import several from one module
use AxiMaster = bus::axi::Master;      // renamed import (Rust: `as AxiMaster`)
use std::{
    math::{self, PI},                  // `math` itself, and `math::PI`
    numeric::{Word8 = Byte},           // renaming inside a nested group
};
use bus::axi::*;                       // every public name of `bus::axi`
use self::State::{Idle, Busy};         // enum variants, from this module
use super::common::Bus;                // from the parent module
pub use std::logic::{Bit, Logic};      // re-export

type Word = unsigned<32>;              // transparent alias: `Word` is `unsigned<32>`
pub type Byte = integer<0..255>;
type Pair<T> = Packet<T>;              // a generic alias
```

- `use` makes an existing declaration visible under a local name. It works the
  same for every kind of declaration: entity, struct, enum, trait, function,
  constant, attribute or alias. A renamed import binds the declaration itself,
  so a renamed enum keeps its variants and a renamed generic keeps its
  parameters.
- **Paths.** A bare path starts at the project root (Rust's `crate::`):
  `use a::b::C;` loads `a/b.siox`. `std::` starts at the standard library,
  `self::` at the current module, and `super::` at its parent, repeatable
  (`super::super::x`). A fully qualified path works anywhere without an import.
- **Groups** nest, rename members, and name their own prefix with `self`
  (`{self, …}`, or `{m = self}` to rename it). A group is pure shorthand for
  the separate imports it lists.
- **Modules.** Importing a module, by path or with `self` in a group, binds its
  name as a prefix: `use std::math;` then `math::max(a, b)`. A `pub use` of a
  module re-exports it as a member of the importing module.
- **Enum variants** import like items: `use pkg::State::{Idle, Busy};`, or
  `use pkg::State::*;`. As in Rust, importing a variant does not import the
  enum; `{self, Idle}` imports both. An import cannot pass through a type
  alias: `use Alias::Variant;` is an error, so import from the enum it names.
- **Globs** import every public name of a module (or every variant of an enum)
  and are weaker than every explicit name: a local declaration or an explicit
  import shadows a glob-imported name silently. Two globs that bring the same
  name are an error only where that name is used. Two explicit imports of one
  name, or an explicit import and a local declaration, are an error.
- **Blocks.** A `use` may also open any block: a function body, a `process`, or
  a nested block. Its names are visible from the `use` to the end of that
  block and shadow the module's. It may not appear among the members of an `impl`, a struct, an enum
  or an entity interface.
- **Namespaces.** One import binds a name in every namespace it resolves in:
  types (modules, structs, enums, entities, views, traits, aliases), values
  (functions, constants, variants), macros (`assert!`, `print!`) and
  attributes (`attr` declarations, looked up only in attribute position). So a
  module `core::macros` and the macro `assert!` never collide.
- `type` names a type you could not name with a path: a sized vector, a
  ranged integer, an applied generic. The alias is transparent for type
  identity; a distinct type is the newtype form, `#[vector] struct
  Word([Bit]);` for a vector family (§3.28). A generic alias takes the same binder as other declarations and is
  applied like its target: `Pair<unsigned<8>>` is `Packet<unsigned<8>>`,
  and `type Pair<A, B> = (A, B);` names a tuple (§3.7a).
  An alias also names its type's constructor: `Word(x)` for
  `type Word = unsigned<8>;` is `unsigned<8>(x)`.
- **A `#[vector]` family whose parameters shape its base's index range** is
  that family over the range: for `#[vector] struct float<W: integer, M:
  integer>([Logic; W - M - 1 .. 0 - M]);`, `float<32, 23>` is `float` over `[8..-23]`, as a type and as a
  constructor (`float<32, 23>(1.5)`). The parameters are the only spelling —
  `float[8..-23]` written by hand is an error that names them — so `[...]`
  keeps meaning an array's size or range. Impls are written once for the
  family (`impl Mul<float, float> for float`) and read the range through
  `self::high`/`self::low`. Without `#[vector]`, `struct Word<N:
  integer>([Logic; N]);` is an ordinary generic struct holding its array as
  `.0`.
- A call's explicit generic arguments may be values as well as types, as a
  type's may: `float<32, 23>(1.5)`, `read<String>(path)`.
- An applied type heads a path to its associated functions, and is their
  `Self`: in `ufixed<6, 2>::resize(x, Overflow::Wrap, Rounding::Truncate)`,
  `Self::high`/`Self::low` inside `resize` describe `ufixed<6, 2>`, while the
  parameter's own attributes (`value::low`) describe the argument. A result
  declared as the bare family (`-> ufixed`) or `Self` is that applied type.
- Operators never need an import: `a + b` finds its `impl Add<…>` through
  the operand's type (§3.25). Every module reached by any `use` form
  contributes its user operators' precedences.
- `pub use` and glob imports are never reported by the `unused_import` lint.
- The removed `using` keyword is an error whose help gives the `use` or `type`
  line that replaces it.

In Phase 2 analogue, local paths will use `let`, not an import or alias.

---

### 3.5 `attr` declares, binds and reads metadata

Metadata is declared and bound with `attr`, and read with `::`:

```text
attr <name>: <Type> for <targets> = <default>;   // declaration
attr <name> for <object> = <value>;              // binding, named
attr <name> = <value>;                           // binding, enclosing item
<object>::<name>                                 // read
```

Only a declaration has `: Type`, and only a declaration may be `pub`. An
attribute must be declared (or imported) before it is bound.

```siox
pub attr test: Bool for entity = false;
pub attr keep: Bool for let, port = false;
pub attr library: [Char] for entity = "";
pub attr name: [Char] for entity = "";
pub attr precedence: integer for impl = 0;

// A vendor integration owns its own metadata namespace.
pub attr vivado_top: Bool for entity = false;
```

**Bindings.** A binding attaches a value from outside the declaration it
describes, so it cannot be mistaken for a driver: `=` after `attr` is never a
signal assignment.

- Inside an implementation, a named binding names one of the entity's `let`s
  (in any of its implementation blocks in the module) or one of its ports:
  `attr keep for probe = true;`.
- An objectless binding binds the enclosing item. Inside an operator impl,
  `attr precedence = 40;` binds that implementation (`precedence` is declared
  `for impl`). Inside an entity's implementation, an attribute declared
  `for entity` binds the entity itself, since the entity body holds only ports:
  `attr vivado_top = true;`.
- At module level a named binding names an entity: `attr vivado_top for Top =
  true;`. An objectless binding at module level has nothing to bind
  (`E-P029`).
- A binding may come before or after the declaration it names. Binding one
  attribute twice on one declaration is `E-P030`: unlike drivers, a later
  binding does not override an earlier one.
- The value must have the attribute's declared type (`E-P007`), and the target
  must be one the declaration lists (`E-P006`).

```siox
impl BinaryOperator<"nand", Logic, Logic> for Logic {
    attr precedence = 40;              // the enclosing implementation
    fn apply(rhs: Logic) -> Logic { ... }
}

impl Top {
    attr keep for probe = true;        // a named `let`
    attr external_clock for p = true;  // a named instance

    let probe: unsigned<8>;
    let p: Pll = { .clk = clk, .locked = l };
}
```

**Reads.** `object::name` reads an attribute of a `let`, port, instance or
entity. It answers with the binding on that object, else (for an instance) the
binding on its entity, else the declared default, so a read of a declared
attribute is total. A read with none of the three is `E-P031`; a declaration
without a default is still legal for attributes nobody reads. Bindings are
elaboration-time constants: a read folds to its value before name resolution,
so `if p::external_clock { ... }` costs nothing at run time. A declared
attribute may not take a system attribute's name (`length`, `event`, …),
so `x::length` keeps its meaning.

**Type attributes.** An implementation may declare an attribute that every
value of its type answers, written in terms of `self`:

```siox
impl ufixed {
    pub attr integers: integer = self::high + 1;    // x::integers
    pub attr fractions: integer = 0 - self::low;    // x::fractions
}
```

`x::integers` reads it for any `ufixed` `x`, and `Self::integers` inside the
type's implementations (`ufixed<6, 2>::resize` reads its target's format so).
A type attribute is a **shape fact**, a constant as `x::high` is: its value may
read only `self`'s attributes (system ones, or other type attributes),
constants, and arithmetic or free functions over them, never the value
itself. A computation on the value is a method. It may not take a system or a
declared metadata attribute's name, belongs to the type's own (not a trait's)
implementation, and without `pub` is read only inside that type's
implementations; any of these is `E-P037` (privacy is `E-P024`). VHDL's
user-defined attributes are constants specified per named item; a type
attribute is how siox's library states the per-type facts VHDL leaves to
`'high`/`'low` arithmetic.

**`#[...]` is for directives.** A directive changes what the compiler emits,
accepts, or reports; removing metadata changes only what a tool sees. Metadata
written as `#[...]` is `E-P032`, and the help names the binding that replaces
it for that position. As with rustc's built-in attributes, the directives are
built into the compiler and declared nowhere: they cannot be imported,
renamed or shadowed, take no `= value`, and are written without a path. A
module's own `attr test` is metadata (`attr test for X = …;`) and never makes
a test.

- `#[test]` compiles an entity into the `sioxc --test` executable.
- `#[should_fail]` on a `#[test]` entity has the test pass exactly when it
  fails. A test that could not be run at all does not count as failing.
- `#[ignore]` on a `#[test]` entity leaves it out of a run, counted, until
  `--ignored` or `--include-ignored` asks for it. Both need `#[test]`
  (E-P006).
- `#[allow(lint, …)]`, `#[warn(…)]`, `#[deny(…)]` and `#[forbid(…)]` set lint
  levels, as in rustc (below).
- `#[inline]`, `#[inline(always)]` and `#[inline(never)]` on a function choose
  how the simulation runs its calls (below). Anywhere but on a `fn` they are
  an error, as is any other mode.
- `#[track_caller]` on a function reports its failures where it is called
  (below). Anywhere but on a `fn` it is an error, as is an argument.
- `#[derive(Eq, Ord, Add, ..)]` on a struct writes its comparison and operator
  impls (below).
- `#[vector]` on a newtype over an array makes it a vector family
  (§3.28): `#[vector] struct Flags([Bit]);`. It takes no value. On anything
  but a struct over an array (or over another family) it is `E-P043`.

**`#[derive]` writes the impls a user would.** Before a struct, `#[derive(Eq)]`
writes `impl Eq<S> for S` comparing field by field, and `#[derive(Ord)]`
writes `lt`/`le` comparing the fields lexicographically in declared order;
`ne`, `gt` and `ge` keep the traits' defaults. A generic struct derives for
every instance (`impl<A, B> Eq<Pair<A, B>> for Pair<A, B>`), and a newtype
compares its value as its base. The impls belong to the struct's module, so
coherence is never in question; the trait is always `core`'s, also beside a
trait `Eq` of the module's own. An error in one (a field whose type has no
`==`) is shown in the written code, noted with the derive it came from. A newtype
also derives operators: `Add`, `Sub`, `Mul`, `Div`, `Rem`, `Neg`, `Not`, `And`,
`Or`, `Xor`, `Shl` and `Shr`. Each is its base's operator on the values, wrapped
again: `#[derive(Div)] struct Celsius(signed<8>);` divides two `Celsius` into a
`Celsius`. The right operand is the newtype; a shift's count is an `integer`. A
failure in one (a division by zero) is reported at the line that uses the
operator. A base without the operator is an error in the written impl. An
operator on a struct with several fields, on a tuple struct or on a `#[vector]`
family is `E-P040`, as is any other trait. `Resolve` does not
derive: a struct with fields has no `Resolve` impl, because a driven struct
resolves leaf by leaf.

There is no `#[cfg]`. The compile-time target is the value `std::target`,
folded before reachability and target validation: it selects code within one
pipeline, type-checks both branches and keeps one IR, where a directive that
deletes code could let two configurations drift apart.

**Inlining is a simulation choice.** A call means the same whatever the
compiler does with it. In the native simulation each call either runs in place
or calls one compiled copy of the function, and functions that compile to the
same code are one. Without a directive the compiler does whichever is less
code: a function called once, or one that is hardly more than its call, runs in
place. `#[inline(always)]` always runs in place, `#[inline(never)]` asks for
the call, and `#[inline]` is a hint to run in place. A directive never changes
what a function means in hardware.

A call is made only where the two are interchangeable, so these run in place
whatever is asked for:

- a function that waits, drives a signal or calls a foreign function;
- a function with loops or changing locals, called in hardware;
- an argument that is written to, where the place is a signal, has a range, is
  an element or a slice of an array, or is read by another argument too;
- a function that computes on logic values, where a metavalue (`'X'`, `'U'`,
  …) may reach it.

A `-g` build calls every function of some size, so that a debugger can step
into it.

### 3.5a Lint levels

Every warning is a *lint* with a snake_case name; the first one of each kind
says so (``note: `#[warn(unused_signal)]` on by default``). The compiler owns
the names, as rustc's lint registry does:

| lint | code | | lint | code |
| --- | --- | --- | --- | --- |
| `possible_latch` | W-P002 | | `suspicious_reset` | W-P009 |
| `unused_signal` | W-P003 | | `combinational_loop` | W-P010 |
| `unused_param` | W-P004 | | `undriven_output` | W-P011 |
| `unused_import` | W-P005 | | `unconnected_input` | W-P012 |
| `unreachable_match_arm` | W-P006 | | `dead_assignment` | W-P014 |
| `non_exhaustive_match` | W-P007 | | `unimplemented_attr` | W-P015 |
| `suspicious_logic_compare` | W-P008 | | `incomplete_struct_literal` | W-P016 |
| `unknown_lints` | W-P017 | | `overlapping_range_endpoints` | W-P018 |
| `non_constant_loop_bound` | W-P019 | | `renamed_default` (retired) | W-P020 |
| `unwired_instance` | W-P021 | | `unused_variable` | W-P023 |

`warnings` names all of them at once.

`unused_variable` reports a `let` of a function or process, a parameter, a name
a pattern binds or a loop variable that nothing reads. A name that starts with
`_` is meant to be unused and is never reported; `for _ in 0..3` names no
variable at all.

```siox
module design;
#![deny(warnings)]                    // every warning in this module fails the build

impl Pipeline {
    #[allow(undriven_output)]         // a probe kept for the waveform
    let probe: unsigned<8>;

    process {
        #[allow(possible_latch)]      // this latch is meant
        if en { q = d; }
    }
}
```

- `allow` drops the lint's warnings, `warn` reports them (the default),
  `deny` reports them as errors, and `forbid` is `deny` that nothing inside may
  lower: an inner `allow`, `warn` or `deny` of a forbidden lint is `E-P033`.
- A directive governs the item, implementation member or statement it
  precedes. `#![...]` right after the module path governs the whole module and
  must come before any item. Only lint directives may precede a statement.
- The command line sets levels for every module: `-A`/`--allow`,
  `-W`/`--warn`, `-D`/`--deny` and `-F`/`--forbid` take a lint name and apply
  in the order written (`sioxc -D warnings -A unused_signal design.siox`).
  Directives in the source then apply from the outermost item inwards, so the
  innermost level wins.
- A denied lint is an error: it stops later stages and fails the build. An
  error or warning a level produced points at the directive that set it, or
  names the flag.
- An unknown lint name is the `unknown_lints` warning, which can itself be
  allowed. `#[allow]` without a lint list is `E-P034`.

**`#[track_caller]` blames the call.** A failure in such a function is reported
where the function was called, as in Rust: `error!`, `assert!`, `warn!` and the
like, and the kernel's own (a division by zero, an index or a number out of
range, a conversion that does not fit). A method's call is reported at its name,
an operator's at the start of its expression. Where the caller is
`#[track_caller]` itself, the place is that one's caller, and so on. The directive
covers what is written in the function, not the functions it calls that lack it;
an argument that fails is reported at the argument. It never changes what a
function computes. `unwrap`, `expect`, the operators of `time` and the divisions
of vectors and fixed-point numbers have it. What is known to fail when the design
is built is reported at the call too.

**Vector families are declared with `#[vector]`.** A struct over an array is
an ordinary struct: `struct Pair([unsigned<8>; 2]);` holds its array as `.0`
(`let p: Pair = Pair([2, 3]); p.0[1]`), generic or not, in hardware and in a
testbench. `#[vector] struct unsigned([Logic]);` instead declares a **vector
family**: a packed N-element nominal array, sized in angle brackets
(`unsigned<8>`, `unsigned<7..0>`), with indexing, slices, `::length` and the
element-wise operators on the value itself. This is Rust's opt-in,
`#[repr(simd)] struct Simd<T, N>([T; N])`, rather than a reading of the
declaration's shape. The directive needs a newtype over an array of
single-bit enum elements (`Logic`, `Bit`, a user enum); an array of anything
else (`#[vector] struct P([unsigned<8>; 2]);`, `[T; 4]` over a type
parameter) is a type error, and `#[vector]` on a function, an entity, a
struct with a body or a newtype over a scalar is `E-P043`. Family syntax on a
struct that lacks the directive (`Word<8>` for `struct Word([Logic]);`) is
`E-P043` too, with a machine-applicable fix that adds `#[vector]`. A newtype
over a family (`struct Byte(unsigned<8>);`) is itself a family and needs no
directive. Types derived from a family inherit its representation. The
compiler tracks **no signedness at all** — `unsigned` and
`signed` have the same representation (`[Logic]`), and their difference is
entirely their **operator impls**:
`signed` has a signed `Ord` (compare), an arithmetic `>>`, and a signed `/`;
`unsigned` uses the kernel's unsigned operators. There is no `signed`/`unsigned`
marker (attribute or trait) — signedness is behaviour, and behaviour lives in
impls. Sign extension when widening is std's too: `signed<16>(x)` calls
`impl From<signed> for signed` (§3.17), and `std::bits::sext` (re-exported
by the prelude) reads a signed vector's value as a kernel integer.

Array behavior is reusable without making nominal vectors interchangeable:

```siox
impl<T: Resolve> Resolve for [T] {
    fn resolve(rhs: [T]) -> [T] {
        let result: [T] = self;
        for i in self'range { result[i] = self[i].resolve(rhs[i]); }
        return result;
    }
}

impl<T: And<T, T>> And<T, T> for [T] {
    fn and(rhs: [T]) -> [T] {
        let result: [T] = self;
        for i in self'range { result[i] = self[i] and rhs[i]; }
        return result;
    }
}
```

The generic parameter list precedes the trait, as in Rust. A vector family
forwards such an implementation only when its scalar element satisfies the
constraint. Thus `unsigned([Logic])` receives element-wise `Resolve` and
`and` because `Logic` implements both, while `#[vector] struct
Codes([Code]);` receives neither unless `Code` opts in. A direct impl on the
family takes precedence and is the mechanism used for signed-specific behavior.
Phase 1 lowers this form for `Resolve` and the core `and`/`or`/`not`
contracts; other blanket array traits are rejected until their generic bodies
can be monomorphized without an intrinsic lowering.

**Type-targeted attributes.** A target may also be a *type name*, declaring
an attribute valid only on that entity/struct or on declarations/instances
of it — vendor metadata, like Vivado's `ASYNC_REG`/`DONT_TOUCH`:

```siox
pub attr external_clock: Bool for Pll = false;

attr external_clock for p = true;
let p: Pll = { clk, locked };
```

Applying it to anything else is `E-P006`. Instance attributes are preserved
through elaboration (visible with `sioxc file.siox --emit tree`, as
`p: Pll [external_clock = true]`) so synthesis/constraint backends can export
them to external tools.

---

### 3.5b Conditional compilation

Exactly as Rust: `#[cfg(predicate)]` on an item, implementation member or
statement removes it when the predicate is false, and `cfg!(predicate)` is the
predicate's value as a `Bool`. A predicate is a name (`unix`), a name and
string value (`feature = "fast"`), or `all(..)`, `any(..)` and `not(..)` over
predicates (`all()` is true, `any()` false).

```siox
#[cfg(feature = "wide")]
const WIDTH: integer = 64;
#[cfg(not(feature = "wide"))]
const WIDTH: integer = 32;

impl Core {
    #[cfg(feature = "trace")]
    let probe: Bit = '0';
    process {
        if cfg!(target_os = "linux") { print!("on linux"); }
    }
}
```

Options are set by the build: the host facts `sioxc --print cfg` reports
(`target_arch`, `target_os`, `unix`, …) plus each `--cfg` option; Wafer
passes enabled features as `--cfg feature="name"`. Removed code must still
parse, but is never resolved or type-checked, so the two `WIDTH` definitions
above never conflict. `cfg` is a compiler directive (built in, declared
nowhere) and is the only way to select items: a structural `if` keeps both
branches checked.

---

### 3.6 Metadata attributes do not change core semantics by default

Metadata attributes guide tools, passes, external libraries, tests, or backends.

They should not silently change language semantics.

Examples:

```siox
// Metadata: preserved for tools, but not interpreted by sioxc.
use std::attrs::top;
entity Top { ... }
attr top for Top = true;

// The one directive: compile this entity into the native test executable.
#[test]
entity CounterTest { ... }

extern entity Counter { ... }
attr library for Counter = "work";
attr name for Counter = "ExternalCounter";
```

`top` is std's base metadata (`std::attrs`), for tools that need to know the
design's top entity; the frontend retains it for those output consumers. It
does not select sioxc elaboration roots or alter entity semantics. Ordinary elaboration reaches every uninstantiated
structural root of the file being compiled; native object output accepts the
sole root by default and requires `--top <entity>` when several roots exist.
An imported module is a library: its unused entities are never roots, so a
design that imports `wishbone` and instantiates only its `Interconnect` has
one root. A library is analysed as a root by checking the library file
itself, where a generic entity has no values for its parameters: loops over
them, arrays sized by them and indices into those arrays are left unchecked
until an instantiation fixes them.

More than one `#[test]` entity may share a leaf when they belong to different
modules. Generated executables report and filter them by qualified test name,
and keep their simulation roots and native function symbols independent.

The compiler may have special passes that consume known attributes, but normal language expressions should not depend on arbitrary metadata.

---

### 3.7 `struct` is ordinary digital data

A `struct` groups fields. It does not define port directions.

Valid:

```siox
struct Packet<T> {
    valid: Bit,
    data: T
}
```

Invalid:

```siox
struct Packet<T> {
    valid: Bit in,  // invalid: directions do not belong in normal struct fields
    data: T out
}
```

Directions are applied at entity ports or on the fields of views.

---

### 3.7a Tuples are anonymous structs

A tuple groups values by position instead of by name: several results from
one function, or several signals matched at once.

```siox
fn divmod(a: unsigned<8>, b: unsigned<8>) -> (unsigned<8>, unsigned<8>) {
    return (a / b, a % b);
}

let (q: unsigned<8>, r: unsigned<8>) = divmod(x, 7);
let pair: (Bit, unsigned<4>) = ('1', 9);
let low: unsigned<4> = pair.1;

match (state, start, count) {
    (State::Idle, '1', _)   => next = State::Run,
    (State::Run,  _, 0..14) => next = State::Run,
    (State::Run,  _, _)     => next = State::Done,
    _                       => next = State::Idle,
}
```

**Syntax.**

- A type is `(T1, T2, ..)`, with two or more elements; `(T)` is `T`. It may
  be indexed like any type (`(Bit, Bit)[4]`) and named by an alias, generic
  or not (`type Pair<A, B> = (A, B);`).
- A value is `(a, b, ..)`; a parenthesized single expression stays grouping.
- A position is `t.0`, `t.1`; `t.0.1` reads a nested tuple's position.
- A pattern is `(p1, p2, ..)`, each position any pattern, nested tuples
  included.
- `let (q: A, r: B) = e;` declares each name. Every name declares a type, as
  every `let` does: by itself, or through a type on the whole pattern,
  `let (q, r): (A, B) = e;` (an alias works too). `_` declares nothing.
  Patterns nest: `let ((hi: A, lo: A), odd: B) = e;`.
- `(q, r) = e;` assigns existing places, in a process or as a concurrent
  assignment; `_` skips a position. `let (..) = e;` is its declarations
  followed by exactly this assignment.
- A bare comma is not a tuple: `let a, b: T = v;` declares two names with one
  type and value (VHDL's `signal a, b : T := v;`).

**Meaning.** A tuple is the struct whose fields are its positions: `(A, B)`
is `struct (,)<T0, T1> { 0: T0, 1: T1 }` applied to `A, B`. So a tuple port,
signal or return flattens as a struct does (waveforms show `t.0`, `t.1`) and
costs nothing beyond its elements. In hardware a tuple is wires.

- **Assignment** is by position, with each element's own rules: a literal
  reads through its position's type (`('1', 9)` into `(Bit, unsigned<4>)`),
  and widths must match exactly.
- **Destructuring** evaluates the value once, then writes each position, so
  `(a, b) = (b, a);` swaps in a process.
- **Comparison** is `==` and `!=`, position by position through each
  element's own equality; every position must have one. A tuple has no other
  operator.
- **Printing** with `{:?}` is Rust's form, `('1', 9)`.
- **Matching:** a tuple pattern matches when every position does, the
  conjunction of the positions' conditions, so it inherits everything a
  single pattern does (`Match` bit patterns, `Ord` ranges, enum variants);
  first match wins. A tuple literal scrutinee is never built: its positions
  are matched where they are. Exhaustiveness is checked over the
  combinations of the enum positions (`Bool`, `Logic`, a `State`); a match
  naming every combination needs no `_`, and a missing one is reported by
  name (`` `(State::Idle, Bool::false)` is not covered ``). Any other
  position is covered only by `_`.
- A generic function's tuple return takes its parameters from the arguments,
  as a bare `-> T` does: `swap<T>(a: T, b: T) -> (T, T)`.

Not part of tuples: the unit type `()` (a function without a value has no
return type), single-element tuples `(T,)`, named tuple structs
(`struct Point(integer, integer)`; one-field newtypes already exist, and a
one-field struct over an array, `struct Pair<T>([T; 2]);`, holds it as `.0`),
destructuring in function parameters, and matching a tuple of vectors with
one concatenated bit pattern (write a tuple pattern).

---

### 3.8 Enums are finite digital states

Enums represent finite value domains.

Basic enum:

```siox
enum State {
    Idle,
    Start,
    Shift,
    Done
}
```

Enum identity includes its declaring module. Separate modules may export the
same enum leaf; qualified types and variants select the intended declaration:

```siox
left: protocols::spi::State in,
ready = protocols::spi::State::Idle;
```

Inherited variants, discriminants, first-variant defaults, match patterns, and
waveform symbols retain that identity. Output metadata uses the short enum name
when it is unique and the qualified name when another loaded module declares
the same leaf.

Enum with explicit discriminants — the *values* are pinned, and the width
follows from them (§3.28); an enum never declares a storage width of its own:

```siox
enum State {
    Idle  = 0,
    Start = 1,
    Shift = 2,
    Done  = 3
}
```

A discriminant may be negative or leave gaps (`enum Step { Up = 1, Down = -5 }`);
`integer(Step::Down)` is -5. Storage does not depend on the numbers: a value
holds which variant it is, in as many bits as the count of variants needs.

**Sum types.** A variant may carry data, by position or by name, as Rust's.
Such an enum is a *sum type*: its variants are
names only, with no character variants and no explicit discriminants, and it
may take type parameters.

```siox
enum Command {
    Idle,
    Write { addr: unsigned<16>, data: unsigned<32> },
    Read(unsigned<16>),
}
let c: Command = Command::Write { .addr = 0x10, .data = word };
let r: Command = Command::Read(7);

match c {
    Command::Idle => ready = '1',
    Command::Write { addr, data } => { memory[addr] = data; }
    Command::Read(addr) => q = memory[addr],
}
```

A variant pattern binds its fields' names for that arm (`Command::Read(addr)`,
`Command::Write { addr, .. }`); `_` skips one, and a field takes any pattern
(`Some(0..15)`, `Command::Write { addr: 0x10, data }`), arms tried in order. Every variant must be covered, or `_`
present. A name in a pattern is the variant or constant of that name in scope,
whatever its case, as in Rust: after `use self::State::Idle`, `Some(Idle)`
matches that variant, and `Some(LIMIT)` the constant's value. The nearest
declaration decides, so a parameter or a local hides a constant; a name that is
neither binds. A constant pattern needs a type with an order, or an enum. A sum type is a tag (the variant) and its variants' fields. Only
the tagged variant is ever read, so in memory the variants share one region
after the tag, as wide as the widest (`Command` above is its tag plus 48
bits, not 64). In hardware each field is still its own signal; sharing them
is a synthesis choice, made only where the logic allows it. It prints as Rust's `Debug` writes it:
`Some(3)`, `None`, `Write { addr: 16, data: 255 }`.

core has `Option<T>` (`Some(T)`, `None`) and `Result<T, E>` (`Ok(T)`,
`Err(E)`), in the prelude with their variants bare, and `is_some`/`is_none`,
`is_ok`/`is_err`, `unwrap_or` and `unwrap` (which stops the test on
`None`/`Err`).

**Errors are values.** siox has no exceptions: hardware has no stack to
unwind, and a value works the same in a testbench and in logic. Expected
absence is an `Option` (std's collections return one where a lookup can
find nothing), an expected failure with a reason a `Result<T, E>`, and a bug
stops the test (`unwrap`, `assert!`). Catching one is a `match` where it is
handled.

Bare `Some`, `None`, `Ok` and `Err` always mean `core`'s variants, also in a
module with an `Option` or `Result` of its own; those are written
`Option::None`.

**`?` passes a `None` or `Err` up.** In a function returning an `Option` or a
`Result`, `e?` is the value inside `e`, or returns `None` / `Err(error)` from
the function at once. The error converts to the function's through an `Assign`,
implicitly, as anything stored does. It works in hardware functions too: it
is an early return.

```siox
fn route(m: BTreeMap<integer, integer>, a: integer) -> Option<integer> {
    let hop: integer = m.get(a)?;     // None here returns None
    return m.get(hop);
}
```

A `?` that would run only sometimes (an `else if` or `while` condition, an
`if`/`match` expression's branch, the right of `and`/`or`) is an error: bind
the value with `let` first.

---

### 3.9 Digital system attributes exist on every digital/discrete value

The language has two accessors:

- `.` — instance values and methods (`pkt.data`, `clk.rising()`).
- `::` — modules, types, static members and attributes
  (`std::logic::Bit`, `Color::Red`, `Stream<T>::Source`, `sig::event`, `x::length`).

An attribute is not necessarily compile-time: `sig::event` reads current
simulation activity. Namespace members and enum variants retain their ordinary
meaning; name resolution distinguishes them from attribute reads. A declared
type attribute cannot collide with another inherent member of the same type.
For attribute reads, local value bindings shadow module qualifiers, including `self`:
inside a method, `self::width` reads an attribute, not a module constant.
Use the module's name for a module constant there, or `Self::name` for a
static member of the implementing type.
A port of the entity and a field of the receiver do the same: in a module `m`,
`m::event` and `m::old` of a port `m` are the port's attributes, as `m'event`
is in VHDL, and `m::LIMIT` is still the module's constant.
Implicit field names do not hide type qualifiers; write `self.field::length`
to read an attribute of a field whose name also denotes a type.
Apostrophes are only character-literal delimiters (`'0'`, `'X'`); the former
`sig'event` attribute spelling is rejected. Range and slice syntax is unchanged.
Every digital/discrete value has:

```siox
x::event
x::old
```

This includes:

- `Bit`.
- `Logic`.
- `Bool`.
- `unsigned<N>`.
- `signed<N>`.
- Enums.
- Arrays of digital values.
- Structs whose fields are digital.

Meaning:

```text
x::event
    true if x changed value during the current simulation step/delta cycle

x::old
    value of x before its last change
```

`x::old` is VHDL's `'last_value`: it stays until `x` changes again, so it can
be read at any time, not only where `x::event` is true. Before the first
change it is the value `x` starts with. For an input of a design that is the
value the connected signal was declared with, as `'last_value` of a port is
that of its actual: with a test's `let x: integer = 5;` connected to an input
`d`, `d::old` is 5 until `x` changes. To ask whether `x` changed in this
delta cycle, read `x::event`; `x != x::old` is true from the first change on.

Enum example:

```siox
if state::event {
    changed = '1';
}

if state::old == State::Idle and state == State::Start {
    started = '1';
}
```

Struct example:

```siox
struct Packet {
    valid: Bit,
    data: unsigned<32>
}

let p: Packet;

if p::event {
    packet_changed = '1';
}

if p::old.valid == '0' and p.valid == '1' {
    packet_became_valid = '1';
}
```

A struct value is built with a construction literal. The type name may be
omitted when it is fixed by context — the declared type of the assignment
target:

```siox
let p: Packet = Packet { .valid = '1', .data = 5 };  // explicit
let q: Packet = { .valid = '1', .data = 5 };         // type from `q: Packet`
```

**Literals default to their core type, and context narrows them.** Every
literal has a default (core-kernel) type, which a supplied type — an
annotation, a port, an assignment target, a comparison counterpart — overrides:

| literal | default | narrows to (with context) |
| ------- | ------- | ------------------------- |
| `42`      | `integer` | `unsigned<N>` / `signed<N>` |
| `3.14`    | `real`    | — |
| `'0'`     | `Char`    | `Bit` / `Logic` / any enum with that char variant |
| `"abc"`   | `[Char; 3]` (fixed text) | `String` (growable testbench text) |
| `true`    | `Bool`    | — |

An uncontextualized `'0'` expression has type `Char`, but
`let i: Logic = '0';` is a `Logic` and `let b: Bit = '1';` a `Bit`.
An uncontextualized `42` expression has type `integer`, but
`let n: unsigned<8> = 42;` is an `unsigned<8>`. Every `let` still requires
its type annotation. The context reaches through an
if-expression too: `b = if c { '1' } else { '0' };` with `b: Bit` types the
branches as `Bit`. Char literals are ambiguous by nature because
`Bit`/`Logic` are enums whose variants are *written* as char
literals — context is what resolves `'0'`.

Bits are concatenated with a brace list of positional values, most-significant
first (distinguished from a struct literal by the absence of leading `.`):

```siox
let byte: unsigned<8> = { hi_nibble, lo_nibble };  // hi occupies bits 7..4
```

As a target, the list takes a value apart the same way, from its leftmost
element on, whichever way it counts (VHDL's `(x, y) <= c`). The value is taken
once, before any part is written:

```siox
{ hi_nibble, lo_nibble } = byte;
{ x, y } = c;          // c: [Logic; 2] = "10": x is '1', y is '0'
{ a, b } = { b, a };   // swaps
```

For structs:

```text
p::event = any field changed
p::old   = each field's value before that field's last change
```

For arrays:

```text
array::event = any element changed
array::old   = the array's value before its last change
```

A struct is a signal for each field, as a record in VHDL: `p::old` after
`p.a` and then `p.b` changed holds both values from before, not `p.a` as it is
now. An array that is one signal has one old value, the array before the last
change of any element; an array of wires is a signal for each element and has
each element's own. Read `x::old` where `x::event` is true and the two agree.

---

### 3.10 Clock helpers are `ClockLike` methods over `'event` and `'old`

`rising`, `falling`, and `edge` are **trait methods** — `clk.rising()` — not
system attributes. `'event` and `'old` are the compiler primitives (the
engine tracks the event/history); the edge helpers are ordinary library code
built from them, in `std::logic`. A user type is a clock by implementing
`ClockLike`; writing `clk::rising` is an error (use `clk.rising()`).

Definition (`std/logic.siox`):

```siox
trait ClockLike {
    fn rising() -> Bool;
    fn falling() -> Bool;
    fn edge() -> Bool;
}

impl ClockLike for Logic {
    fn rising() -> Bool {
        return self::event and (self::old == '0' or self::old == 'L')
            and (self == '1' or self == 'H');
    }

    fn falling() -> Bool {
        return self::event and (self::old == '1' or self::old == 'H')
            and (self == '0' or self == 'L');
    }

    fn edge() -> Bool {
        return self::event;
    }
}
```

`rising` and `falling` of a `Logic` or `ULogic` read both values as `to_x01`
does, as VHDL's `rising_edge` and `falling_edge`: a weak `'L'` to `'H'` is a
rising edge too, and `'X'` to `'1'` is not. `impl ClockLike for Bit` compares
with `'0'` and `'1'` alone.

Usage:

```siox
if clk.rising() {
    q = d;
}
```

The compiler recognizes that `clk.rising()` depends on `clk::event`, so the block is event-controlled.
What counts is that the method reads `::event`, not its name: a `rising` of a
type of one's own that does not read it is an ordinary condition.

---

### 3.11 Processes are concurrent; their bodies are sequential

An entity implementation uses `process { ... }` to introduce ordered
behavior. A process may carry a VHDL-style label — `update: process { ... }` —
so IR and diagnostics can identify it. A label is never required, never
changes behavior, and must be unique in the entity implementation namespace.
The older `process update { ... }` spelling is an error that names the
labelled form. This follows the VHDL model without requiring an explicit
sensitivity list:

```siox
impl Register {
    update: process {
        if clk.rising() {
            q = d;
        }
    }

    changed = q::event;  // concurrent assignment, outside the process
}
```

The rules are:

- Every `process` is a separate concurrent driver context. Its optional label
  is descriptive and does not change scheduling. Processes do not run
  one after another merely because they are written in that order.
- Statements inside one process execute in source order. Later assignments in
  that same process can override earlier assignments under their conditions.
- A bare assignment outside a process is concurrent and forms its own driver
  context. Several such assignments to one unresolved signal are conflicting
  drivers; a type implementing `Resolve` folds them. A port connection may be
  written after the declaration (`e.step = step;`); it is the same connection as
  one in the block and follows its source. In a test, assignments outside
  processes are concurrent too, unless another statement such as `await` also
  stands there; then all of them run in order, once. A test is a driver
  as an entity is: each of its processes that assigns a name it declares, each
  assignment outside a process and each instance output connected to the name
  is a source. A type with `Resolve` folds them (`'0'` against `'1'` on a
  `Logic` is `'X'`); on any other type two sources are `E-P014`. A process
  drives the fields and the elements that it assigns and no other; one that it
  picks with an index known only when it runs may be any, so that is a source
  of all of them. A name that starts with what only the run gives (a function
  with a `static let`) is not resolved in a test yet: the last write wins.
- Any assignment may carry a label, concurrent or inside a process, including
  indexed, field, compound and `after`-delayed ones: `sum: y = a + b;`,
  `step: n = n + 1;`. Like a process label it is never required and never
  changes behavior. A concurrent assignment's label names its driver context,
  so a conflicting-driver error (`E-P014`) and the IR dump identify it by
  name. Labels at the top of an implementation share its member namespace;
  labels inside one process share that process's namespace (`E-P002` on a
  duplicate).
- Persistent signal assignments take effect at the end of the process/event
  step. Process-local `let` bindings update immediately. In a test, a `let`
  outside the processes is such a signal, whoever uses it; a `let` inside a
  process is that process's variable.
- Entity instances, persistent state declarations, constants, and helper
  functions are declared at impl scope, outside processes. Generate `for`/`if`
  constructs that create instances are also structural and stay outside.
- Entity instantiation inside a process is `E-P020`: runtime control flow cannot
  create hardware. A process itself is only legal in an inherent entity impl
  (`E-P027`). Function bodies are already sequential and do not use `process`.

Event control within a process is inferred. No VHDL-style explicit sensitivity
list is needed.
This holds in a test as in an entity; a process that waits has no sensitivity
there, as in VHDL.

This process:

```siox
process {
    if clk.rising() {
        q = d;
    }
}
```

is event-controlled because the condition depends on `clk::event`.

This process:

```siox
process {
    if en {
        y = a;
    }
}
```

is not event-controlled by itself. It is ordinary conditional logic.

Inside an event-controlled block:

```siox
if clk.rising() {
    if en {
        q = d;
    }
}
```

`en` is sampled when the clock event occurs.

What a process reads only inside event-controlled blocks does not wake it: the
process above runs when `clk` changes, and not when `en`, `d` or `q` do, as
VHDL's `process (clk)`. What it reads outside them does, so the reset of
`if rst == '1' { q = 0; } else if clk.rising() { q = d; }` acts at once.

#### Scoped blocks

A `{ … }` block at implementation scope groups signals, instances, processes,
concurrent statements and nested blocks under a scope of its own; a label is
optional. A member is visible in its block and the blocks nested in it; names
from enclosing scopes are visible inside, and a member may not repeat one
(`E-P002`). Every member is private to its block, as a process's locals are
to the process: naming one from outside is `E-P001` (bare) or `E-P024`
(through the label). A value used outside is declared in the enclosing scope
and driven from inside. `pub let` is an error everywhere in an
implementation. Functions, constants and mode fields stay at the root.

```siox
impl Cpu {
    let wrapped: Bit = '0';              // shared: declared outside
    counter: {
        let n: unsigned<8> = 0;          // a register, private to the block
        step: process {
            if clk.rising() { n = n + 1; wrapped = if n == 255 { '1' } else { '0' }; }
        }
    }
    overflow = wrapped;
}
```

A labelled block is a hierarchy scope: its members are `counter.n` in the IR,
waveforms and the debugger, and nested labels compose. An unlabelled block
adds no level, so two of them declaring the same name collide (`E-P002`).
Blocks add no semantics. Inside a generate body a block is a scope of each
iteration: `stages: for k in 0..1 { acc: { let n: .. } }` declares
`stages[0].acc.n` and `stages[1].acc.n`, and an unlabelled one's members join
the iteration's scope, private to the block.

---

### 3.12 Assignment uses one operator

The language uses only `=`.

Its meaning depends on context.

Declaration initialization:

```siox
let value: unsigned<8> = 0;
```

Combinational assignment:

```siox
y = a and b;
```

Sequential/event-controlled update:

```siox
if clk.rising() {
    q = d;
}
```

Instance connection:

```siox
let c: Counter<W = 8> = {
    .clk = clk,
    .rst = rst,
    .count = count,
};
```

**Two connection forms** (the same two a struct literal accepts):

1. **Explicit** — `.port = signal`, as above. Every `.port` takes a value;
   there is no bare `.port` name-shorthand.
2. **Positional** — a bare expression bound by declaration order:

   ```siox
   let c: Counter<W = 8> = { clk, rst, count };   // by port order
   ```

A block is either all-explicit (form 1) or all-positional (form 2); the two
cannot be mixed.

A connection is concurrent, in an entity and in a test: `.a = x * 2` follows
`x`, as `.a = x` does, for as long as the design runs. As in VHDL, connecting
a signal, a part of one (`.a = x[3..0]`) or a conversion of one
(`.a = signed<8>(x)`, any function of one argument) takes no delta cycle: the
port changes together with the signal, so a clock that passes through a part of
a bus does not race with its data. Any other expression is a process of its
own, and the port changes one delta later. Its width and length
must be the port's: a slice of another width, or an array literal with another
number of elements, is `E-P003`.

**Post-declaration connection.** Instead of a connection block, an instance's
ports may be wired after it is declared, addressing each port through the
instance (the struct-field form). An input port is driven by assigning to it;
an output port is read by naming it:

```siox
let dut: Counter<W = 8> = {};
dut.clk = clk;          // drive an input port
dut.rst = rst;
count = dut.count;      // read an output port
```

A port driven this way counts as connected (no missing-connection error), and
`inst.port = producer.other` between two instances is a wire, exactly like a
block connection. The forms may be combined: connect some ports in the block
and the rest post-declaration.

**A port has one actual.** Outside a process, `inst.port = x;` connects the
port. `x = inst.port;` connects an output, or a part of one, that has no
connection yet; `x` is then the port's actual, as `port => x` is in VHDL. A
further read of an output that is already connected, and any read of an input
port, is an ordinary concurrent assignment, one delta cycle later:

```siox
let s1: Inc = { .a = a, .y = m };
tap = s1.y;     // y is connected to m already: tap <= m
was = s1.a;     // an input: was <= a

let s2: Inc = {};
s2.a = a;
q = s2.y;       // the first read connects the output: y => q
tap2 = s2.y;    // a further read is an assignment: tap2 <= q
```

The rule is the same for a plain instance, an element of an instance array
(`st[0].a = a; y = st[0].y;`) and a generated instance, in an entity and in a
test.

---

### 3.13 Sequential assignments use next-state semantics

In an event-controlled block, assignments to persistent state update at the end of the event step.

Example:

```siox
process {
    if clk.rising() {
        a = b;
        b = a;
    }
}
```

Meaning:

```text
next_a = old_b
next_b = old_a
```

This swaps `a` and `b`.

Local variables update immediately:

```siox
process {
    if clk.rising() {
        let tmp: unsigned<8> = a;
        a = b;
        b = tmp;
    }
}
```

---

### 3.14 Assignments use source-order override inside one process

Within one process, later assignments override earlier assignments under their
conditions. Source order never gives priority between separate processes or
between separate concurrent assignments.

Example:

```siox
process {
    y = b;
    if sel {
        y = a;
    }
}
```

Meaning: a mux — `y` takes `a` when `sel` holds, else `b`.

This allows clean default-then-override coding.

**There is no ternary `?:` operator.** Conditional selection is always written
with `if`/`else`. Two forms exist and lower to the same select:

```siox
// process statement form: default then override
process {
    y = b;
    if sel { y = a; }
}

// expression form (Rust-style; `else` is required, branches are single
// expressions, `else if` chains allowed)
y = if sel { a } else { b };
z = if x > 200 { 200 } else if x < 10 { 10 } else { x };
```

The condition follows the same `Boolean` rule as statement `if` (spec 3.16).

Diagnostics and resolution:

- An overwritten signal write may be eliminated, but selected host/foreign
  effects in its guard or right-hand value still execute in source order.
  Its discarded value does not trigger a destination range check: the signal
  never held it. Shared call results retain their canonical identity rather
  than executing again for each projected struct/array leaf.
- W-P014 reports two unconditional assignments to the same target only within
  a hardware driver context, where source-order override makes the earlier
  assignment unobservable. It does not apply to `#[test]` stimulus, though
  there too the last of two writes without a wait between them is the one
  the design sees, as in VHDL: a pulse needs an `await` between its edges.
- Missing default assignment that creates latch-like behavior. What a process
  does not write holds, as in VHDL, element by element: with `if en == '1' {
  r[3..0] = d[3..0]; }` the low half keeps its value while `en` is `'0'`,
  whatever else drives the rest of `r`. After a write at a run-time index
  (`r[i] = v`), elements written earlier hold when `i` moves on. A process
  keeps driving what it last assigned, as a VHDL driver does: beside another
  driver, `if en == '1' { bus = d; }` holds `d` after `en` falls, and a
  tri-state driver says `else { bus = 'Z'; }` itself. Until its first
  assignment a driver holds the signal's declared value (`'U'` for a `Logic`
  or a vector of it without one), and bits of a partly written vector that nothing drives keep
  the declared value too.
- Multiple unrelated driver contexts fold through the signal type's
  `impl Resolve`; this is explicit type-defined behavior and is legal.
- Multiple unrelated contexts on a type without `Resolve` are conflicting
  sources and produce E-P014, with each known connection site labeled.

---

### 3.15 Reset is normal logic

Reset is not a magic built-in concept.

Synchronous reset (inside a process):

```siox
process {
    if clk.rising() {
        if rst == '1' {
            q = 0;
        } else {
            q = d;
        }
    }
}
```

Asynchronous reset pattern:

```siox
process {
    if rst == '1' {
        q = 0;
    } else if clk.rising() {
        q = d;
    }
}
```

The compiler may recognize these patterns later for synthesis diagnostics, but Phase 1 simulation treats them as normal logic and events.

---

### 3.16 Digital conditions

A condition (in `if`, and later `while`/assertions) must have a type that
implements the `Boolean` trait — a type provides a truth representation, which
is applied only in condition position (not as a general implicit cast). Truth
is the system `Bool` type: `true`/`false`, not an integer code.

```siox
trait Boolean {
    fn as_bool() -> Bool;
}
```

- `Bool` and `Bit` have built-in `Boolean` impls, so both are valid conditions.
- `Logic` has **no** `Boolean` impl, so it requires an explicit comparison —
  because `Logic` may be `'X'`, `'Z'`, etc.
- A user type opts in by implementing `Boolean` for it.

Valid (`ready: Bit`):

```siox
if ready {
    y = '1';
}
```

Valid (explicit comparison yields `Bool`):

```siox
if rst == '1' {
    q = 0;
}
```

Invalid (`rst: Logic` has no `Boolean` impl):

```siox
if rst {
    q = 0;
}
```

A user type becomes usable as a condition by implementing `Boolean`:

```siox
impl Boolean for State {
    fn as_bool() -> Bool {
        match self {
            State::Idle => return false,
            _ => return true,
        }
    }
}
```

---

### 3.17 No implicit broad conversions

Avoid hidden conversions between unrelated digital types. Numbers are the one
exception, and only inside arithmetic (below): storing a value still takes an
explicit conversion.

Use constructors/casts:

```siox
let b: Bit = Bit(x);
let l: Logic = Logic(b);
let u: unsigned<8> = unsigned<8>(value);
```

This is especially important for `Logic` to `Bit` because unknown/high-impedance states may need explicit handling.

`unsigned` and `signed` are unrelated in this sense: neither is stored in the
other without a written conversion, in an assignment, an initial value, an
argument, a return value, a field, an element or a connection.
`let s: signed<8> = u;` is a type mismatch; `signed<8>(u)` rereads the bits and
costs nothing. A concatenation has the type of its parts: with a `v: [Logic; 2]`,
`{ '1', v }` is a `[Logic; 3]`, and `{ '1', unsigned(v) }` fills an `unsigned<3>`. One of each in an
operation (`u + s`, `u > s`) is allowed and wraps like other vector arithmetic.

The same holds between any two vector types: `ufixed` and `sfixed`, fixed point
and an integer vector, `float`, a type declared with `#[vector]`, and a plain
array of bits (`[Logic; 8]`) and any of these. A
conversion `T(x)` is written, or an `Assign` permits the store. Between formats
it converts the number; otherwise it rereads the bits and costs nothing.

A connection compares types as an assignment does, whichever way it is written:
a port of another fixed-point format, or of a struct with other type arguments,
is a mismatch. `Bit`, `Logic` and plain arrays of them connect to one another at
a port, whole or in part (`.b = v[1]`); a number vector takes
`unsigned([Logic](b))`. A `Bit` port then gets what `Bit(l)` gives:
`'1'` for `'1'` and `'H'`, and `'0'` for all else, an unset `Logic` too.

std has these as `From` implementations (`std/logic.siox`). `Bit(l)` of a
`Logic` or a `ULogic` is std_logic_1164's `to_bit`: `'1'` for `'1'` and the
weak `'H'`, `'0'` for every other value, the metavalues too. `Logic(b)` and
`ULogic(b)` of a `Bit` are `to_stdulogic`: `'1'` for `'1'` and `'0'` for `'0'`.

---


**Explicit conversions** use type application — `T(x)` — plus `resize`:

```siox
y = unsigned<16>(a);  // widen: zero-extends
z = signed<16>(s);    // widen: sign-extends (std's From<signed> for signed)
n = unsigned<4>(a);   // narrow: truncates
k = integer(s);       // the number: -5 of a signed<8> holding -5
r = resize(a, W + 1); // same rule, width as a const-evaluable value
```

**A stored number must fit.** Without a written conversion, an `integer` or
`natural` stored in an `unsigned<N>` or `signed<N>` must be a number the vector
has: `let u: unsigned<8> = n;` stops the test when `n` is 300 or -1, wherever the
value goes (a variable, a field, an element, an argument, a result). A literal
that does not fit is a compile error: `let s: signed<8> = 200;`,
`let u: unsigned<8> = -1;`. A hexadecimal, octal or binary literal is a bit
pattern: `let s: signed<8> = 0xFF;` is -1. A written conversion keeps the low
bits: `unsigned<8>(n)`. `+`, `-`, `*` and the bitwise operators of a vector and
an `integer` still wrap in the vector: `u + n`, also for a negative `n`. `/` and
`%` count the number in full, as numeric_std does: 200 in an `unsigned<8>`
divided by 300 is 0, and `u % 256` is `u`. A negative number that divides, or is
divided by, an `unsigned` is an error (`E-P003` for a constant, a stop of the
test otherwise); convert the vector first, `integer(u) / n`. A comparison of a vector with an
`integer` compares the numbers, as numeric_std does: the integer is not cut to
the vector's bits first, so 200 in an `unsigned<8>` is less than 300 and is not
456; a `signed<16>` holding 0xFFF0 equals -16 and `0xFFF0`, not 65520. A
constant beside a vector in `+`, `-`, `*` or a bitwise operator must still fit
its bits, also where both are constants. A metavalue in the
vector makes the comparison false, and `!=` true.

`integer(v)` and `natural(v)` give the number a vector holds, by its sign for a
`signed`. They stop the test when the result does not have it: a negative
`signed` as a `natural`, or an `unsigned<64>` past 2^63 - 1 as an `integer`.
A vector that holds a metavalue gives 0, whatever its other elements are:
`integer(v)` of "01X1" is 0, and a memory read at the address "1X" reads word 0.
numeric_std's `to_integer` gives 0 too, and warns. `'L'` and `'H'` count as
`'0'` and `'1'`.

Between vectors a conversion is a **raw resize**, zero-extend or truncate, unless the
target family declares `impl From<S> for T` for the source's type (below).
Between `integer` and `real` it converts the *number*: `integer(r)`
rounds to the nearest whole number, a half away from zero, as VHDL does
(1.5 is 2, 2.5 is 3, -1.5 is -2), and `real(n)` is exactly n. `natural(r)`
rounds and then checks: `natural(-0.4)` is 0, `natural(-0.5)` stops the test.
A vector from a `real`
converts the number too, in hardware and in simulation alike:
`unsigned<8>(100.75)` is 101, through `integer` (#568). `time * real` gives
the nearest femtosecond: `3fs * 0.5` is 2 fs, as VHDL's `t * r`. `trunc`,
`floor`, `ceil` and `round` of `std::math` are there for the other roundings:
`integer(trunc(r))` drops the fraction. A real's IEEE-754
bit pattern is read explicitly with `core::intrinsics::to_bits(r)`, a
`natural`, as rustc's `f64::to_bits`. An `integer` is also
promoted to `real` implicitly, by value, where a `real` is expected
(`let r: real = n;`, `1.5 + n`). The compiler tracks no signedness (§3.10);
std's `From<signed> for signed` is what makes `signed<16>(s)` copy the sign
bit, as VHDL's `resize` does when it widens:

```siox
z = signed<16>(s);   // -56 stays -56
k = integer(s);      // the number; sext(s) is the same
```

Narrowing a `signed` keeps the low bits, as wrapping arithmetic does. This is
not what VHDL's `resize` does: numeric_std keeps the sign bit and the rightmost
bits. -75 of a `signed<8>` in 4 bits is 5 here and -3 there.

`resize(x, n)` takes its width as a value argument because the language is
static — a const-evaluable value argument in width position *is* a generic
argument.

**Constant conversion arguments must fit the target**: `unsigned<4>(300)` and
`signed<4>(-9)` are compile-time errors (`-8..7` is signed<4>'s domain), the same
rule as ranged-numeric initialisers. Dynamic writes to ranged-numeric values
are checked by the native simulation runtime; a violation fails the test and
reports the assignment's source location. Raw vector resizing still uses the
zero-extension/truncation rule above.

**Named types convert through the `From` trait** (std::ops): `T(x)` on a
struct/enum dispatches to `impl From<Source> for T`, selected by the
argument's type — `Complex(10)`, or the resolved/unresolved crossing
`Logic(u)` / `ULogic(l)` (both are std source). A `From` never fires
implicitly — only at a conversion expression or a numeric promotion. Kernel
numeric conversions stay width-driven builtins.

**`Assign` converts implicitly where a value is stored.** `impl Assign<S> for T`
makes an `S` convert wherever it is stored as a `T`: a `let` initializer, an
assignment, a call argument, a returned value, a struct-literal field. It is
written on the type that takes the value, as `From` is, and its own `assign`
body is the conversion; it may call a `From` but needs none, and a `From` does
not imply it. So `T(x)` is `From` and `a = b` is `Assign`: a conversion that
loses something stays one that is written. `Assign` gives a value and nothing
else: when a signal changes, and who drives it, is the assignment's as ever.
An operator's operand is never converted, because `a +
b` dispatches on the operands' own types, so a mix is an error whose help
writes the conversion out:

```siox
struct Celsius { pub degrees: real }
impl Assign<real> for Celsius {
    static fn assign(value: real) -> Celsius { return Celsius { .degrees = value }; }
}
let r: real = 21.5;
let c: Celsius = r;                // Assign<real> for Celsius
let t: Celsius = c + r;            // error: `+` does not convert
```

std uses `Assign` for the containers of `std::linalg` alone. Bits and numbers
convert only where it is written.

**Vector bounds go in angle brackets.** `unsigned` and `signed` are always
vectors, so their bounds are written as a format's are (`ufixed<8, 4>`):
`unsigned<8>` gives a width, `unsigned<7..0>` a range of bit positions, and
both take constant expressions (`unsigned<W * 2>`). An array of them is
written as any array is: `[unsigned<8>; 4]` is four of them. The older `unsigned[8]` is an
error (E-P042) with a fix to `unsigned<8>`. A one-bit `signed` (`signed<1>`) is an
error: it would hold only its sign bit, which is a `Bit`.

A nominal vector family and a plain array of the same elements (`unsigned<8>`,
`[Logic; 8]`) are different types, and each conversion is written, as in VHDL:

```siox
let arr: [Logic; 8] = "00011000";
let u: unsigned<8> = unsigned(arr);        // 24
let f: ufixed<8, 4> = ufixed<8, 4>(arr);   // 1.5: the format places the point
let a: [Logic; 8] = [Logic; 8](u);         // std_logic_vector(u), length checked
let b: [Logic] = [Logic](u);               // as long as `u`
let c: [Bit; 8] = [Bit](arr);              // to_bitvector(arr)
```

`[T; N](x)` and `[T](x)` call an `impl From<S> for [T]`, which a program may
write too; an alias (`type Bus = [Logic; 8];`) converts by its name, `Bus(u)`.
std has them from `unsigned`, `signed`, `ufixed`, `sfixed` and `float`, and
between `[Bit]` and `[Logic]`. The elements keep their order, the leftmost first,
whichever way either side counts, and metavalues are kept (a `Bit` has none). A
literal needs no conversion: `"0Z01"` and `x"8F"` are the elements they spell,
also in `{ arr, x"F" }` and `arr == x"18"`. Conversions between families
(`ufixed` and `unsigned`, two fixed formats) scale, round or saturate.

**Numbers promote in arithmetic.** In `a op b` for an arithmetic or
comparison operator on two numbers of different types, both promote to the
higher rung of one ladder, and the result has that type:

```
integer  →  unsigned / signed  →  ufixed / sfixed  →  float<W, M>  →  real
```

- **The result holds both operands exactly** below `float`: the larger
  integer part and the larger fraction, and one more integer bit for an
  `unsigned` beside a signed type. `unsigned<8> + signed<8>` is a
  `signed<9>`; `sfixed<8, 4> + sfixed<12, 6>` is an `sfixed<12, 6>`;
  `sfixed<8, 4> + unsigned<8>` is an `sfixed<13, 4>`. Two floats take the
  wider exponent and mantissa.
- **An `unsigned` and a `signed` meet without a conversion, and the result
  wraps.** numeric_std has no such operator. The operation wraps in the
  promoted vector as other vector arithmetic does, for a vector is bits, not a
  range: 200 of an `unsigned<8>` plus 100 of a `signed<8>` is -212 in the
  `signed<9>`. A comparison compares the numbers: 200 of an `unsigned<8>` is
  greater than -56 of a `signed<8>`. Storing a `signed` in an `unsigned`, or
  the reverse, needs a written conversion.
- **A promotion is the constructor**: an operand becomes `T(x)` through std's
  `impl From<S> for T`. The promoted format holds every value of the
  operand's, so the impl takes its exact path, chosen on formats alone
  (`Self::low <= value::low`, a constant condition that hardware folds): it
  only shifts a binary point and extends a sign, with no rounding or
  saturation, so a promotion below `float` is wiring. Into `float` it
  normalizes, rounding to nearest even where the format cannot hold the
  value; into `real` it is `impl From<T> for real`.
- **An `integer` beside a fixed or float format is its value**: `s + 1` adds
  1.0, and `x == 40` compares the number; `integer(x) == 40` compares the raw
  word. Beside `unsigned`/`signed`, where the two agree, nothing changes: a
  comparison compares the numbers, also for an integer the vector cannot hold
  (`u < n` with `n` at 300 is true for an `unsigned<8>` at 200), and
  arithmetic wraps in the vector.
- **Storing stays strict** (§3.12): only a value of the place's own type
  stores without a conversion, so a promoted result is written back with
  `T(x)` or `T::resize(x, ..)`, where rounding and overflow are chosen:

```siox
let y: sfixed<8, 4> = sfixed<8, 4>(a + s);   // sfixed<9, 4> back to 8 bits
sqrt(i + r + u - s)                          // up to real, simulation only
```

`time`, `frequency`, enums and `Logic` are not on the ladder. A format is
part of a fixed or float type: a `ufixed<8, 4>` does not assign to a
`ufixed<8, 2>` without a conversion.

### 3.18 `in`, `out`, and `inout` are permission/connection semantics

Directions define who may drive/read a field at an entity boundary.

They are not normal runtime values.

An `inout` port is a source of its net from the start, whether or not its
entity ever assigns it, as in VHDL: it drives the port's start value, `'U'`
for a `Logic` or a vector of it, until the entity assigns it, and the net starts from its
drivers, not from the value the wire is declared with. A port that only
listens is an `in`; a pad that is silent writes `'Z'`.

An `inout` port may be connected to a part of a signal, an element or a
slice: it is a source of that part and reads what the part resolves to. The
net may be one that a test declares. A process of the test then drives it by
assigning the whole name; writing only a part of it there is an error
(`E-P008`), because a part has no driver of its own in a test yet.

A port is written like a struct field — `name: Type` — with the slot after
the type holding the direction, and the whole list comma-separated so every
brace-delimited declaration in the language reads the same way. That slot
takes a **view** instead when the port carries a bus (§3.19), since a view
is what supplies direction for a struct.

The comma separates members rather than terminating them, so the last port
carries none. A trailing comma is still accepted — in ports, struct fields,
view fields and enum variants alike — but the canonical form printed by
`sioxc --emit source` omits it.

Valid:

```siox
entity Producer {
    data: unsigned<8> out,
    bus: Stream Source,          // a view in the direction slot
}
```

Inside the producer implementation, `data` is writable.

From outside the producer, `data` is readable as the output of the instance.

Port direction is primarily compiler/type-checker information, not a normal user-facing system attribute.

---

### 3.19 Views are directional roles over structs

Structs define layout and field types, but do not contain direction. A view
defines a named protocol role such as `Source`, `Sink`, `Master`, or `Slave`.
Direction belongs to each leaf of that role; there is no direction on the view
declaration itself. Applying the view also explicitly exposes its named leaves
as that structural interface; the backing fields need not be `pub` for raw
value access.

A view always projects a reusable struct:

```siox
struct Handshake {
    valid: Bit,
    ready: Bit
}

view Source for Handshake {
    valid out,
    ready in
}
```

View fields inherit their types from the backing struct and therefore only
name their directions.

Example struct:

```siox
struct Stream<T> {
    clk: Bit,
    rst: Logic,
    valid: Bit,
    ready: Bit,
    data: T
}
```

Source role:

```siox
view StreamSource<T> for Stream<T> {
    clk in,
    rst in,
    valid out,
    data out,
    ready in
}
```

Sink role:

```siox
view StreamSink<T> for Stream<T> {
    clk in,
    rst in,
    valid in,
    data in,
    ready out
}
```

Usage:

```siox
entity Producer {
    bus: Stream<unsigned<32>> StreamSource
}

entity Consumer {
    bus: Stream<unsigned<32>> StreamSink
}
```

The applied type always writes the backing struct first and its view second:
`<struct> <view>` — the view sits after the type, as a port's direction does.
The same spelling is used for ports, inherent impls, and trait impls:

```siox
impl Stream<T> StreamSource {
    fn can_send() -> Bit {
        return self.ready;
    }
}

impl Source<T> for Stream<T> StreamSource {
    fn send(value: T) {
        self.valid = '1';
        self.data = value;
    }
}
```

Views overload by backing struct. Consequently, different protocols may reuse
the same role name without creating a global-name collision:

```siox
view Source for Stream {
    valid out,
    data out,
    ready in
}

view Source for Queue {
    data out,
    full in
}

impl Send<Byte> for Stream Source { /* ... */ }
impl Send<Byte> for Queue Source  { /* ... */ }
```

The nominal identity is the pair `(resolved backing struct, resolved view)`.
`Stream Source` and `Queue Source` are therefore distinct types even though both
views are named `Source`. The same leaf may also be declared in separate
modules; an import or qualified view path selects that module's declaration.
Inherent-member coherence, trait dispatch, direction layouts, and lowering all
use the complete pair, so applied views cannot exchange behavior merely because
their leaf spellings match and may independently define a method with the same
name.

```siox
let wire: Stream<unsigned<32>>;
let p: Producer = { .bus = wire };
let c: Consumer = { .bus = wire };
```

Compatibility and driver checks operate on the backing struct and the leaf
directions. For example, an implementation may write the `out` leaves of its
port but not its `in` leaves. Two real drivers of one unresolved leaf remain a
normal driver error.

A view on an array type applies to each element, as a port's direction applies
to each element of an array port. `down: [Bus; N] Requester` is `N` elements of
`Bus Requester`: `down[i]` is the applied view, so an implementation may write
`down[i]`'s `out` leaves, may not write its `in` leaves, and may read any
element at a run-time index. An array connects to a port **by position**, as
an assignment does: `[T; 4]` on a `[T; 3..0]` port puts element 0 at
label 3. A parent connects the whole array to a
`let wires: [Bus; N];` and each element to its endpoint:

```siox
entity Hub<N: integer> { up: Bus Completer, down: [Bus; N] Requester }

let wires: [Bus; 2];
let hub: Hub<2> = { .up = up, .down = wires };
let a: Device = { .bus = wires[0] };
let b: Device = { .bus = wires[1] };
```

---

### 3.20 Traits are compile-time contracts

Traits are not runtime polymorphism.

They define required functions/methods/properties for compile-time checking and generic code.

Example:

```siox
trait Source<T> {
    fn send(value: T);
    fn can_send() -> Bit;
}
```

Implementation:

```siox
impl Source<T> for Stream<T> StreamSource {
    fn send(value: T) {
        self.valid = '1';
        self.data = value;
    }

    fn can_send() -> Bit {
        return self.ready;
    }
}
```

No `virtual`, no vtables, no dynamic dispatch in Phase 1.

A method declared in a bounded impl (`impl<T: Ord<T>> Vec<T> { fn sort() }`)
exists only where the bound holds: `names.sort()` on a `Vec<String>`, whose
elements have no order, is an error naming the bound, as in Rust.

A **blanket impl**, whose target is its own type parameter, implements a
trait for every type, as in Rust. A type's own method of the same name wins:

```siox
impl<T> ToString for T {           // std: every value has `to_string()`
    fn to_string() -> String { return format!("{}", self); }
}
```

An **associated type** is a type each impl names once, as Rust's. The
trait declares it (`type Item;`) and uses it as `Self::Item`; an impl names
it (`type Item = integer;`), and must name each one its trait declares. A
type implements such a trait once, so the type a use means is never in
doubt. `S::Item` on a bounded parameter (`fn first<S: Source>(s: S) ->
Option<S::Item>`) is the type the argument's impl names. An associated type may
be a type argument, as here and in `Option<Self::Item>`. An impl's methods are
checked against the types it names: with `type Item = integer;`, a `->
Self::Item` of the trait is `-> integer`.

`T::f(x)` in a generic body calls the static function of the type bound to `T`, and
`T::default()` is that type's default value. A type may implement one trait for
several sources (`TryFrom<integer>` and `TryFrom<natural>`); the argument's type
selects the impl. A character or text literal passed to a parameter written `T`
takes the type bound to `T`: `bits.contains('1')` compares a `Bit`.

A **bound** holds through a generic impl when that impl's own bounds hold:
`impl<T: Eq<T>> Eq<Vec<T>> for Vec<T>` makes a `Vec<Raw>` comparable only if
`Raw` is. A `Vec<Vec<Raw>>` can be made and used all the same. An enum and
`String` satisfy `Eq`; a tuple, a plain array and `Char` do not satisfy the
arithmetic traits.

**Iteration** goes through two core traits, as Rust's. `for x in c` takes
`c.into_iter()` and binds `x` to what the iterator's `next()` returns, until
that is `None`; an iterator passed to `for` is used as it is. std's
collections and `Range` implement `IntoIterator`; a user type can too.
Arrays, `Vec` and range literals keep their built-in loop; hardware unrolls
those of fixed length, arrays and ranges. A `Vec`, a `String` or an iterator in
a hardware process is `E-P017`.

```siox
pub trait Iterator {
    type Item;
    fn next() -> Option<Self::Item>;
}
pub trait IntoIterator {
    type Item;
    type IntoIter;
    fn into_iter() -> Self::IntoIter;
}

for x in queue { .. }          // VecDeque: front to back
for e in map { e.0; e.1; }     // BTreeMap: (key, value) in key order
let r: Range = 3..1;
for k in r { .. }              // 3, 2, 1
```

An iterator of one's own:

```siox
pub struct Countdown { pub left: integer }
impl Iterator for Countdown {
    type Item = integer;
    fn next() -> Option<integer> {
        if self.left == 0 { return None; }
        self.left = self.left - 1;
        return Some(self.left + 1);
    }
}
```

Until 2026-12-24 the trait had `done()` too, and `next()` returned the item. An
impl of that form is an error that says what to write.

Indexing has two standard compile-time contracts. Built-in packed vectors and
arrays use intrinsic lowering; other types fall back to these traits:

```siox
trait Index<I, Output> {
    fn index(index: I) -> Output;
}

trait IndexAssign<I, Value> {
    fn index_assign(index: I, value: Value);
}
```

`value[index]` dispatches to `Index`, while `value[index] = next` dispatches
to `IndexAssign`. An inclusive range index is passed as the standard
`Range { left, right }` value, so integer and range indexing may be overloaded
independently:

```siox
impl Index<integer, Byte> for RegisterFile { /* ... */ }
impl Index<Range, Word> for RegisterFile { /* ... */ }
impl IndexAssign<integer, Byte> for RegisterFile { /* ... */ }
```

---

### 3.21 `override` is not needed for traits

Trait implementations do not use `override`.

Reserved future rule:

- `override` should only be for runtime virtual inheritance/polymorphism, if that ever exists.
- Phase 1 has no runtime virtual dispatch.

---

### 3.22 Pattern matching supports digital values

Phase 1 should support `match` over enums and simple bit/vector patterns.
Several values match at once as a tuple, `match (a, b) { ('1', _) => .. }`
(§3.7a).

Enum match:

```siox
match state {
    State::Idle => {
        next = State::Start;
    }
    State::Start => {
        next = State::Shift;
    }
    _ => {
        next = State::Idle;
    }
}
```

Bit-pattern match with wildcard:

```siox
match opcode {
    "00------" => op = Op::Alu,     // bare string, '-' = don't-care bit
    "01------" => op = Op::Load,
    "10------" => op = Op::Store,
    x"A?"      => op = Op::Ext,     // radix prefix, '?' masks a whole nibble
    _          => op = Op::Nop,
}
```

A character literal matches a variant of a character-valued enum, `Logic`
above all — the same spelling that works in expression position (`l == '0'`),
and the only one that can tell a metavalue from a driven bit:

```siox
match line {
    '0' | '1' => level = Level::Driven,
    'Z'       => level = Level::HighZ,
    _         => level = Level::Unknown,
}
```

A bit pattern cannot express this: it tests the value bit only, so `'Z'` and
`'0'` are indistinguishable to it.

A bare string in pattern position is a per-element pattern: `0`/`1` are
fixed and `-` matches anything. A radix-prefixed string (`x"A?"` / `o"7?"`)
masks a whole group (nibble/triad) with `?`. These are not special literal
tokens — a prefixed string lexes as an identifier glued to a string.

How a fixed position matches is the element type's, through
`core::cmp::Match` (VHDL-2008's matching equality `?=`, separate from `==`):
the arm tests `scrutinee[k].matches('1')` for every position the pattern
fixes. `Logic` implements it as `std_match` in `std::logic`: `'H'` and `'L'`
read as `'1'` and `'0'`, and a metavalue (`'X'`, `'Z'`, `'U'`, `'W'`) matches
nothing but a `-`. So a `"0X11"` scrutinee falls through `"01-1"` and lands
in `_`; in a testbench such a `match` also warns, as `std_match` reports a
metavalue. An element type without `Match` compares its value bits.

```siox
pub trait Match<Pattern> {
    fn matches(pattern: Pattern) -> Bool;  // one element, one pattern character
    fn unknown() -> Bool;                    // a value no pattern matches
}
```

A pattern of numbers (`0`, `1..7`, a constant) matches where `==`, `>=` and
`<=` hold, so it does not take an `unsigned` or `signed` with an unknown
element: only `_` does, as `when others` in VHDL. Where the numbers cover every
value and there is no `_`, the last arm takes the rest.

A bit pattern is only meaningful in `match` position — it is not a value:

```siox
let x: unsigned<4> = "10--";   // '-' here is the std_ulogic value, not a wildcard
```

Patterns are checked against the matched value's domain. An enum arm must use
the scrutinee's own qualified variants (`State::Idle`, not another enum's
equally named variant), integer/range patterns require a numeric scrutinee, and
bit patterns require a packed vector. Alternatives joined with `|` obey the
same rule independently.

Numeric literal and range patterns compare in the scrutinee's own domain:
unsigned vectors remain unsigned, `signed` vectors and kernel `integer` use
signed ordering, and integer endpoints are promoted when matching a `real`.
The scrutinee is evaluated once and retains its complete width.

A range's bounds are any constant expressions of the scrutinee's type, and
either end may be open; it matches through the type's `Ord`, so any ordered
type works, `time` and the fixed-point formats included. Like every siox
range it is a set: `9..3` matches what `3..9` does.

```siox
match n {
    ..-1           => sign = Sign::Negative,
    0..DEPTH - 1   => slot = n,
    DEPTH..        => overflow = true,
}
let slot: integer = match t { 0ns..9ns => 1, 10ns..19ns => 2, _ => 3 };
```

Arms may overlap: the first that matches wins, as in an `if` chain, and a
partial overlap (`0..9` then `5..20`) is ordinary priority. Two overlaps
warn. An arm the earlier ones cover between them can never match
(`unreachable_match_arm`): `3..8` after `0..5` and `6..9`. Two ranges that
share exactly one value (`0..10` then `10..20`) are usually an off-by-one,
since both ends are included (`overlapping_range_endpoints`).

Bounds that fold to integers (literals, constants, integer arithmetic over
them, open ends) take part in both warnings and in the coverage check of a
sized vector. Typed bounds (`10ns`, `1.5`) and anything not constant step
aside, so such a match needs a `_` for the coverage check.

---

### 3.23 Arrays and ranges

Array types are written as Rust writes them: `[T; N]` is `N` elements of `T`,
`[T; lo..hi]` names the index range, and `[T]` is unconstrained. Nesting is
explicit and reads outside-in, the order indexing uses: `[[unsigned<8>; 2];
3]` is three rows of two bytes, indexed `m[row][column]`. The postfix form
`T[N]` is retired (E-P042, with a machine-applicable fix). A vector's width
is not an array: it goes in angle brackets, `unsigned<8>`, as it does for a
user vector family `struct Word([Logic]);` (`Word<8>`); `[unsigned; 4]` is
an error.

**Repeating a value.** `[value; count]` is an array of one value, written as its
type is: `let a: [integer; 4] = [7; 4];`, and `[0xAB; 2..5]` with the labels 2 to
5. It is VHDL's `(others => value)`. The count is a constant of at least 1. The
value is evaluated once and copied. A single bit also fills a vector:
`let v: unsigned<8> = ['1'; 8];`. A wider value does not join into one:
`[byte; 4]` is an array of four bytes. For rows, repeat the row: `[[0; 4]; 2]`.

**Joining.** `{ a, b }` concatenates, the leftmost part the most significant. An
array of single bits joins as its elements, the leftmost first. Into an array of
another type whole elements join, and arrays of them:
`let c: [T; 3] = { a, x };`.

Phase 1 should support:

```siox
let data: [Logic; 31..0];
let byte: [Logic; 7..0] = data[7..0];
let bit0: Logic = data[0];
```

**Partial (slice) assignment.** The left side of an assignment may be a
bit-slice, updating only those bits and holding the rest:

```siox
y = 0;
y[3..0] = a;          // low nibble = a, high nibble stays 0  -> y = a
status[7] = err;      // set one bit
status[index] = err;  // runtime bit position
```

It is a read-modify-write. Combinational partial writes merge with the
signal's prior driver in the same context (`y = base; y[hi..lo] = v;`); in a
clocked block a partial write holds the untouched bits from the register's
current value (`if clk.rising() { reg[3..0] = x; }` writes the low nibble and
keeps the top).

**Direction.** A width-only array index is ascending: `[Bit; 4]` declares
elements `0..3`. A width-only vector family descends, as VHDL's
`unsigned(7 downto 0)`: `unsigned<8>` is `unsigned<7..0>`, so `x[0]` is its
LSB. A written range keeps its direction: `[Logic; 7..0]` declares
elements 7 down to 0 (descending), `[Bit; 0..3]` ascending. The range also
gives the bit order: the left index is the MSB and the right the LSB, whichever
way the range runs, as in VHDL's `unsigned(0 to 7)`. For
`x: unsigned<0..7> = 0x80`, `x[0] == '1'`, `x[0..7] == x`, and
`x[0..3] = 0x5` writes the top nibble (`0x50`). Slices follow the
written order too: `w[7..4]` extracts MSB-first (the natural bit order),
while `w[4..7]` extracts the same bits with the order reversed. VHDL rejects
a slice against the direction of its prefix; Siox keeps it on purpose: a range
follows the direction of its bounds. A range
slices at every width: `w[3..3]` is a one-element vector, as `w(3 downto 3)`
is in VHDL, and `w[3]` is the element. Code generic over a width `W` therefore
reads `w[W - 1..0]` the same way when `W` is 1.

**Labels of a slice.** A slice keeps the labels of what it is taken from, as in
VHDL. The range changes only where a new one is declared:

```siox
let v: [integer; 0..4] = [10, 11, 12, 13, 14];
v[1..3][1]          // v[1], which is 11
v[1..3][0]          // error: 0 is outside 1..3
v[0..4][1..3][2]    // v[2]
v[1..3]::left       // 1

let s: [integer; 0..2] = v[1..3];   // s[0] is 11: `s` has a range of its own
let t: [integer] = v[1..3];         // t[1] is 11: `t` has that of the slice
```

This holds for reads and writes, arrays and vectors, and either direction. An
index that is not constant fails the test when it is outside the slice. A slice
of an array with bounds known only at run time can be read, not written: write
the element of the array itself.

A parameter is a place like any other: `x: [integer; 0..2]` takes its elements
by position and counts from 0, while `x: [integer]` or `x: unsigned` has the
labels of its argument, so `x[x::left]` is its first element. A `Vec` and a
`String` have labels of their own and count from 0, whatever is stored in them.

A runtime scalar index is supported for packed vectors in hardware and native
testbench code. Reads select one element and writes are read-modify-writes that
preserve every other bit. A constant index outside the declared labels is a
compile-time error. A runtime index outside them is a simulation failure for
both reads and writes; the report includes the value, the range in its declared
direction, and the indexed expression's source location. There is no implicit
zero, clamp, or no-op fallback. Source that wants fallback behavior must guard
the access and select that behavior explicitly. Logic-family writes update the
element's full metavalue discriminant as well as its value bit, so writing `'X'`
or `'Z'` and reading it through another runtime index preserves the symbol.

Explicit nonzero labels occupy compact storage by subtracting the declared
low bound. For `unsigned<15..8>`, label 8 is storage bit 0 and label 15 is
storage bit 7; the vector is still eight bits wide. This mapping applies to
constant and runtime indices and slices.

Ranges are inclusive, including partial ranges. A partial range follows the
indexed object from its left to its right: an omitted bound is the declared
left or right, not the low or high one, so `v[..]` is `v`. That is so for a
packed vector and for an array, whichever way its range runs:

```siox
let down: unsigned<8>;       // 7..0, as unsigned<7..0>
down[..4]   // down::left..4  = 7..4, the high nibble
down[3..]   // 3..down::right = 3..0, the low nibble
down[..]    // down::left..down::right = 7..0, which is `down`

let up: unsigned<0..7>;
up[..4]     // 0..4
up[4..]     // 4..7

let arr: [unsigned<8>; 10..13];
arr[..12]   // elements 10, 11, 12, in order
```

Because `..` is already inclusive, `..=` is invalid. Partial ranges require an
indexed value that supplies `'left` and `'right`; a standalone `..4` or a
partial range passed to a custom index type without declared bounds is an
error. Full `left..right` ranges are ordinary `Range` values for custom `Index`
implementations.

Intrinsic array and packed-vector indices are integer or packed-numeric values;
the same requirement applies to every explicit range endpoint. A user-defined
scalar `Index<I, Output>` may deliberately choose another `I`, but a `Range`
still contains integer-like `left` and `right` bounds. In an implementation,
`Self` in either indexing contract names the implementation target, just as it
does in ordinary method signatures:

```siox
impl Index<Self, Self> for Cursor { /* index and result are Cursor */ }
impl IndexAssign<Self, Self> for Cursor { /* index and value are Cursor */ }
```

**Unconstrained arrays.** `[T]` leaves the range to be set at use (VHDL's
`range <>` box):

```siox
fn count(text: [Char]) -> integer { return text::length; }  // the argument supplies the range
s: [Char; 5] in,                                             // a sized use: [Char; 5]
```

An array type never fills another's range: `[[Char]; 5]` is five
unconstrained texts, not `[Char; 5]`, and `[[integer]]` is an array of
`[integer]`. An unconstrained
array never grows: growth and a run-time length belong to `Vec<T>`, so
`push` onto a `[T]` is an error pointing at it. A local `[T]` takes its
length from its value at every level (`let rows: [[integer]] = [[1, 2],
[3, 4]];` is an `[[integer; 2]; 2]`, and a ragged literal is an error); one with
no value (`let xs: [integer];`) is an error.

Using an unconstrained array where a concrete size is needed (a port, a
signal) without supplying one is an error. A **text literal supplies the
length**: `let s: [Char] = "hello";` infers `[Char; 5]`, assigns one code
point per element, and whole-text equality (`s == "hello"`) compares
element by element. Whole-array assignment of the same element type and
length copies (`o = s`).

**Text.** Fixed text is `[Char; N]`: a literal, a port, a field, a ROM of
characters. Growable text is std's `String` (`std::string::String`, in the
prelude), Rust's `String`: testbench storage with no hardware form. A
`[Char; N]` assigns or passes into a `String` (`let s: String = "hi";`, a
`String` parameter given a literal); a `String` never becomes a `[Char; N]`.
`String` compares with `String` or fixed text, indexes to a `Char`, prints
with `{}`, and grows with `push`/`push_str`; `format!(..)` builds one. See
[std.md](std.md#stdalloc-growable-storage).

**Array literals.** Square brackets build an array value, one expression per
element, most-significant/first element leftmost:

```siox
let table: [unsigned<8>; 4];
table = [10, 20, 30, 40];   // four 8-bit elements
y = table[sel];             // runtime index reads the lookup table

let matrix: [[unsigned<8>; 3]; 2];
matrix[row][column] = value;
y = matrix[row][column];    // every runtime dimension is supported
```

The literal's length must match the target array's length, and each element
reads through the element type (so bare integer/char literals are polymorphic,
as in an initialiser). Array literals use `[..]` — distinct from `{..}` bit
concatenation, which packs its parts into one wider vector.

Runtime indices may be chained through nested arrays and struct fields, for
example `packets[slot].data` or `matrix[row][column]`. Lowering expands a read
into muxes over the flattened scalar leaves and a write into one gated update
per possible leaf. Each dimension is checked independently at runtime, and an
active out-of-range read or write fails simulation. An access in an untaken
`if`/conditional branch is not active and does not fail, which permits an
explicit bounds guard. Future RTL elaboration must prove an index constrained
to the declared labels or retain such a guard; it must not invent a simulation
fallback value in synthesized logic.

**Named ranges.** A `range` constant names a range, preserving direction,
usable in both type and slice position:

```siox
const BYTE: range = 7..0;
b: [Logic; BYTE] in,
z = w[BYTE];
```

Module constants and `type` aliases participate in widths, lengths, and
slice bounds (`const N: integer = 4; let a: [Bit; N];`). Their identity includes
the declaring module, so unrelated modules may export constants or exact type
aliases with the same leaf name; a qualified path or imported name selects the
intended declaration. That identity is retained through constant-evaluated
functions, alias chains, signal layout, native execution, and foreign ABI
classification.

**Range attributes.** A vector or array exposes its declared index range
through VHDL-style attributes (elaboration-time constants). There is one count
attribute — `'length` — because for a flat vector the element count *is* the
bit width; the older separate `::len`/`::width` pair collapses into it (an array
*of* vectors distinguishes them: `tab::length` counts elements,
`tab[0]::length` the bits of one).

```siox
let data: [Logic; 31..0];
```

| attribute | value | meaning |
| --------- | ----- | ------- |
| `data::left`      | 31    | first declared bound |
| `data::right`     | 0     | second declared bound |
| `data::high`      | 31    | `max(left, right)` |
| `data::low`       | 0     | `min(left, right)` |
| `data::length`    | 32    | element count (= bit width for a flat vector) |
| `data::ascending` | false | direction: `true` for `[0..N]` (`to`), `false` for `[N..0]` (`downto`) |

Direction is preserved from the declaration: a written range keeps its order
(`[Logic; 7..0]` is descending, `ascending == false`), while a width-only
`[Bit; 4]` (≡ `[Bit; 0..3]`) is ascending and a width-only `unsigned<8>`
(≡ `unsigned<7..0>`) descending. These are what data alignment leans on —
`left` is the MSB and `right` the LSB in either direction, `high`/`low` are
the numeric bounds, and `ascending` gives the orientation. (`data'range` as a first-class range value and `'direction`
as a `to`/`downto` symbol are reserved but not yet lowered; use `'ascending`.)

Important distinction:

```text
range direction
    array/vector direction such as ascending/descending

port direction
    in/out/inout compiler permission model
```

Both may use the English word “direction”, but they are different concepts.

---

### 3.24 Literal suffixes and bit-string literals

Integer and real digits may use `_` separators for readability; separators do
not affect the value. This applies to decimal, hexadecimal, and binary integers,
to either side of a real literal's decimal point, and wherever a literal is
used as a type width, range bound, index, constant, or ordinary expression:

```siox
const WIDTH: integer = 1_28;
let mask: unsigned<WIDTH> = 0xffff_ffff_ffff_ffff;
let lanes: [Bit; 0x3..0b0];
let rate: real = 1_000.25_5;
```

A real literal may have an exponent, as in Rust and VHDL: `1.5e3` is 1500.0
and `2.5e-1` is 0.25. The exponent is `e` or `E`, an optional sign and digits.
A decimal literal with an exponent is a real with or without a fraction: `1e3`
is a real. A unit may follow (`1.5e3ns`). An `e` with no digit behind it is a
suffix, an `e` in a hexadecimal literal is a digit, and an exponent of more
than four digits is an error.

A numeric literal may carry an adjacent identifier suffix (no space):

```siox
let t: time = 10ns;           // std::sim::time(integer)
let f: frequency = 100MHz;    // std::sim::frequency(real)
let z: Complex = 5i;     // std::math::Complex
```

Suffixes and prefixes are *affixes*, parameterized by their symbol like custom
operators (3.25): the trait's first argument is the affix string and the impl's
target type is what the literal produces. `Suffix`'s `suffix` method builds the
value and is inlined at lowering, so the scale lives in std source:

```siox
impl Suffix<"ns", integer> for time {
    static fn suffix(v: integer) -> time { return time(v * 1000000); }
}
```

Two loaded types defining the same suffix is an ambiguity error at the use
site. An unknown suffix is an error. The time and frequency suffixes are declared
by `std::sim` like any other, so a compilation without std has none.

A one-letter prefix glued to a string is a bit-string literal (VHDL-style),
a sized `unsigned` constant. Prefixes are *radix conversions* — the compiler names
the `Prefix` trait, but std owns which prefixes exist. Evaluation stays a
compiler intrinsic until const string operations land, so the impls inherit
the empty default body:

```siox
// in std::bits
impl Prefix<"x", string> for unsigned {}   // hex:   4 bits/digit
impl Prefix<"o", string> for unsigned {}   // octal: 3 bits/digit
```

```siox
let a: unsigned<8>  = x"AB";        // hex: width = 4 * digits
let t: unsigned<6>  = o"17";        // octal: width = 3 * digits (= 15)
let k: unsigned<24> = x"123ABC";
let m: unsigned<8>  = "01010101";   // no prefix: a string of logic values
```

`x"…"` and `o"…"` are 2-value radix expansions. A prefix that no `impl Prefix`
declares is an error, and so is one std declares but the compiler cannot yet
evaluate — a new radix therefore takes two steps, the `impl Prefix` in std and
an entry in the compiler's `RADIX_PREFIXES` (`src/syntax/mod.rs`), which
supplies the digit width and, through it, the alphabet. Both positions report
it the same way. There is no binary `b"…"` prefix: a plain string is
already a sequence of `std_ulogic` values (metavalues too — `"01X0"`), read as
a Logic array by context (§3.17), so it covers the binary case directly.

**A literal takes the type of the place it stands in**, as in VHDL. `"0101"` is
the vector it is stored in, joined with, or written beside, on either side of an
operator:

```siox
let v: [Logic; 8] = "10000001"; let u: unsigned<8> = x"81";
v or "00001111"            // [Logic; 8]: 10001111
"0001" < u                 // unsigned<4>, compared as numbers: true
u + "0001"                 // 130
integer(unsigned("0101"))  // unsigned<4>, as VHDL's unsigned'("0101"): 5
match v { x"81" => .., _ => .. }
```

Its length is what it spells. Storing it, a pattern, a comparison with a plain
array and the bitwise operators need the length of the other side; numbers are
added and compared at any length. A character the element has no value for (`'X'`
in a `[Bit; 4]`, `"01a1"`) is an error, and so is a literal where nothing gives a
type: `let i: integer = "0101";`. Only a literal adapts: a `string` variable never
becomes a vector.

`_` is a digit separator in a prefixed literal, as it is in `0xAB_CD` and in a
bit pattern: `x"AB_CD"` is `x"ABCD"`, same value and same width. It is *not* a
separator in a plain string, where every character is a `std_ulogic` value (or
a `Char`) and `_` would be one of them. Digits must be valid for the base; widths participate in the strict
assignment/connection width rules (3.17) and in concatenation sizing.

---

### 3.25 Operator traits (Rust-style)

Operators are traits in `core::ops`, as rustc's. The **standard operators**
are a closed set with grammar-fixed precedence, so each has a named trait with
a method named after it, found by lang item; `Rhs` is the right operand's type
(overloads select by it) and `Out` the result's:

| operator | trait | method | operator | trait | method |
|---|---|---|---|---|---|
| `+` | `Add<Rhs, Out>` | `add` | `and` | `And<Rhs, Out>` | `and` |
| `-` | `Sub<Rhs, Out>` | `sub` | `or` | `Or<Rhs, Out>` | `or` |
| `*` | `Mul<Rhs, Out>` | `mul` | `not` (unary) | `Not<Out>` | `not` |
| `/` | `Div<Rhs, Out>` | `div` | `== !=` | `Eq<Rhs>` (`core::cmp`) | `eq`, `ne` |
| `<<` | `Shl<Rhs, Out>` | `shl` | `< <= > >=` | `Ord<Rhs>` (`core::cmp`) | `lt`, `le`, `gt`, `ge` |
| `>>` | `Shr<Rhs, Out>` | `shr` | `-a` (unary) | `Neg<Out>` | `neg` |
| | | | any other, infix | `BinaryOperator<"sym", Rhs, Out>` | `apply` |
| | | | any other, prefix | `UnaryOperator<"sym", Out>` | `apply` |

```siox
impl Add<Complex, Complex> for Complex {
    fn add(rhs: Complex) -> Complex {
        return Complex { .re = self.re + rhs.re, .im = self.im + rhs.im };
    }
}
// c1 + c2, or c1.add(c2)
```

rustc's `BitAnd`/`BitOr` are `And`/`Or` here: siox's `and`/`or`/`not` are one
boolean-per-bit family (below), not a bitwise/logical pair, so each trait takes
its operator's name. The method can be called directly (`a.add(b)` is
`a + b`), and a bound names the capability a generic body needs:
`fn sum<T: Add<T, T>>(a: T, b: T) -> T`.

Any **other symbol** — a word or punctuation the grammar does not reserve,
such as `xor`, `nand` or `^^` — is a **user operator**: infix,
`impl BinaryOperator<"sym", Rhs, Out> for T` with `fn apply(rhs: Rhs)`, or
prefix, `impl UnaryOperator<"sym", Out> for T` with `fn apply()`. Each binds
its precedence inside its impl:

```siox
impl BinaryOperator<"xor", Logic, Logic> for Logic {
    attr precedence = 35;
    fn apply(rhs: Logic) -> Logic { … }
}
impl UnaryOperator<"flip", Logic> for Logic {
    attr precedence = 100;
    fn apply() -> Logic { … }
}
// a xor b, flip a
```

A prefix operator's operand takes every operator binding tighter than its
precedence: at 85, `twice a * b + c` is `twice (a * b) + c`; at 100,
`inc a * b` is `(inc a) * b`. Prefix chains nest, `flip flip a`. One symbol
may be both prefix and infix (`fold a`, `a fold b`), each with its own
precedence. As in VHDL, where `function "and"` is called `"and"(a, b)`, an
operator is also called by its string name: `"flip"(a)` is the prefix form
and `"fold"(a, b)` the infix one. An operator word is reserved wherever it
is visible, as VHDL reserves `and`: a free function, variable or parameter
of that name is an error. Each file sees the operators of its own module and
of the modules it reaches by `use`, never those of a module that imports it,
so a library means the same in every program. A macro body keeps the operators
of the module that declares it.

A user operator spelled with several punctuation characters (`++`, `**`) is
read whole, ahead of the standard operator its first character spells, so
`a ++ b` is one operator and not `a + (+b)`. `->`, `=>` and `//` (a comment)
are grammar, never operators.

A standard symbol in `BinaryOperator` is an error whose help names its trait.
`CustomOperator`, the earlier name of `BinaryOperator`, is an error naming it.
`Operator`, the single symbol-parameterized trait these replaced, is gone; a
use of it is an error naming the replacements. Using an operator on a user struct/enum
without a matching impl is an error (`==`/`!=` stay built-in on enums as
discriminant comparison). `Self` in an impl refers to the implementing type.

Custom operator declarations may live in an imported module. Before parsing
expressions, the compiler follows the exact transitive `use` graph and reads
their precedence attributes; it does not scan unrelated source files. Thus a
re-exported operator behaves identically to one declared in the entry file,
without letting an unreferenced module change expression grouping.

Logical shifts are total operations: a shift count greater than or equal to
the operand width produces zero, and so does a negative count. This is decided:
VHDL's `shift_left(a, -1)` fails, and `a sll -1` shifts the other way. This
applies identically in compiled design logic and native testbench expressions;
it never inherits C undefined behavior or LLVM poison semantics. A constant
expression can acquire a wider contextual width, so `unsigned<128>(1) << 64`
remains a valid cross-word shift.

**An operator keeps its receiver's format.** When an impl returns its own
receiver type, the result has the receiver's declared index range as well as
its width: `(a + b) * c` on `ufixed<8, 4>` operands is still a
`ufixed<8, 4>`, so a body applied to it can read `self::low`. Inside an impl,
`self::left`, `'right`, `'high`, `'low` and `'length` describe the operand
actually passed.

**Reserved symbols cannot be overloaded.** The grammar owns `=`, `::`, `:`,
`.`, `..`, `->`, `=>`, `,`, `;`, `#`, the brackets, and the like, so a
`BinaryOperator<"=", …>` impl is an error. The six comparison operators
(`< <= > >= == !=`) are reserved too — implement `Eq`/`Ord` instead. `<=>`
is not an operator: a `BinaryOperator<"<=>", …>` impl is an error whose help shows
the `Eq`/`Ord` impls that replace it.

**Comparisons.** As rustc's `PartialEq`/`PartialOrd`, each comparison is a
method of a `core::cmp` trait (in the prelude), returning `Bool`:

```siox
pub trait Eq<Rhs> {
    fn eq(rhs: Rhs) -> Bool;                                  // ==
    fn ne(rhs: Rhs) -> Bool { return not (self == rhs); }     // !=
}

pub trait Ord<Rhs> {
    fn lt(rhs: Rhs) -> Bool;                                  // <
    fn le(rhs: Rhs) -> Bool;                                  // <=
    fn gt(rhs: Rhs) -> Bool { return rhs < self; }            // >
    fn ge(rhs: Rhs) -> Bool { return rhs <= self; }           // >=
}
```

`a == b` calls `a.eq(b)`, `a < b` calls `a.lt(b)`, and so on. The compiler
finds the traits by lang item (`eq`, `ord`), selects the impl by the right
operand's type (an integer literal adopts the left operand's type), and
inlines the method like any other. Equality and order are separate: a type
with no order implements `Eq` alone, and an order may leave values unordered —
`std::float` follows IEEE-754, where every comparison with a NaN is false
except `!=`. Only `eq`, `lt` and `le` are required; a type may override the
defaults. There are two traits, not rustc's four: nothing in siox relies on a
total order, so the partial/total split would be names without behaviour.

```siox
impl Eq<Version> for Version {
    fn eq(rhs: Version) -> Bool {
        return self.major == rhs.major and self.minor == rhs.minor;
    }
}

impl Ord<Version> for Version {
    fn lt(rhs: Version) -> Bool {
        return self.major < rhs.major or (self.major == rhs.major and self.minor < rhs.minor);
    }
    fn le(rhs: Version) -> Bool { return not rhs.lt(self); }
}
// v1 < v2, v1 >= v2, v1 == v2, ... all work.
```

Inside a comparison method, the comparison it answers is the built-in one:
`unsigned`'s `lt` is `return self < rhs;`, the kernel's unsigned compare of
the words. Built-in comparison also stays where no impl exists — the kernel
types (`integer`, `real`, `Char`), enums by discriminant, and `Logic`-element
vectors. Two such vectors are equal element by element, by identity, as VHDL's
predefined `=` on `std_logic_vector` (`"10XZ" == "10XZ"`), and a string
literal beside one is its symbols (`v == "1010"`); `unsigned`/`signed`
compare as numbers instead. `core::cmp::Ordering` (`Less`/`Equal`/`Greater`) remains an ordinary
enum for code that wants a three-way answer; the compiler gives it no meaning.

**`%` is the remainder**, the core operator `Rem<Rhs, Out>` (`fn rem`),
binding like `*` and `/`. It takes the dividend's sign: `-7 % 2` is `-1`, as
Rust's and Verilog's `%` and VHDL's `rem`, which is what synthesis builds.
Kernel `integer` and `real` have it built in (C's `fmod` on reals),
`unsigned` and `signed` implement it in `std::bits`, and `%=` desugars like
`/=`. A zero divisor stops the test, as for `/` (3.26).

**`abs`, `rem` and `mod` are functions**, as in mathematics. They live in
`std::math` with `min`, `max` and the constants (`PI`, `E`), generic over the
numeric types: `abs(x)`; `rem(a, m)`, the same remainder as `%`; `mod(a, m)`,
with the divisor's sign (VHDL `mod`). `rem(0 - 7, 2)` is `-1` and
`mod(0 - 7, 2)` is `1`. A call inlines, so the body uses the argument type's
own operators: `abs` on a `signed` compares signed and on a `float` negates
by `Neg`.

The intrinsic numeric operators on `unsigned`/`signed`/`integer` keep their built-in
semantics; operator traits extend the same syntax to std and user types
(`Logic` truth tables, `Complex`, ...).

**Boolean operators are boolean-per-bit.** `and`/`or`/`xor`/`nand`/`nor`/
`xnor`/`not` are one family — there is no separate bitwise-vs-logical pair.
Two vectors or arrays under one of them have one length (`E-P003` otherwise, as
VHDL stops): `resize` the shorter.
Their meaning is fixed by the operand type: on a `Bool` they are plain
boolean; on a **bit-derived type** (`Bit`, `Logic`, `unsigned`, `signed`, any
any bit-vector family) they apply **per bit and return the same bit array**, the
way VHDL's `and`/`or` work on `std_logic_vector` (`"1010" and "0110"` =
`"0010"`). Boolean is simply the one-bit case of boolean-per-bit. Because it
is intrinsic to being bits, no per-type `impl` is needed — the kernel
provides it for every bit-derived type; only `Logic` overrides it, for its
nine-value `'X'`/`'Z'` truth table. These operators are **rejected on the number kernels** `integer` and `real`
(and on `Char`): a number is not a bit collection, so per-bit boolean has no
meaning — `intA and intB` is an error. A literal is exempt (it is a bit-mask
that takes the other operand's width: `b and 0xFF`). Comparison operators
(`==`, `<`, `>=`, ...) yield a `Bool`, so their results *do* combine with
boolean operators: `(a >= b) and (c < d)` is the idiomatic way to build a
compound condition from numbers.

Operator impls whose body is one value are **inlined at lowering time** into
shared value graphs: it may use local `let` aliases, `return e;`, and `if`/`else`
or `match` branches ending in returns. Repeated uses of a local reuse its value
identity, rather than copying its expression. Any other body (it checks, prints,
loops or writes a local) is called like a function. Inside an operator's own body
its symbol is the built-in operation: `self / rhs` in the `Div` of `unsigned`. Enum- and struct-typed operands are supported (a struct result
lowers to one driver per field).

**Mixed operands** use the `Input` type argument (the second parameter);
impls on `integer` catch literal left operands:

```siox
impl Add<Complex, Complex> for Complex {
    fn add(rhs: Complex) -> Complex { ... }
}

impl Add<integer, Complex> for Complex {
    fn add(rhs: integer) -> Complex { ... }   // z + 3
}

impl Add<Complex, Complex> for integer {
    fn add(rhs: Complex) -> Complex { ... }   // 10 + 5i
}
```

Selection is by (symbol, lhs type, rhs type) — the `Input` argument declares
the rhs, falling back to the method's rhs parameter type. `Self` reads as
the impl target.

---

### 3.26 Ranged numerics

A value-range constraint on the numeric base types uses the parameter
brackets — `[]` stays bit/array-shaped:

```siox
type Byte = integer<0..255>;
type Short = integer<-32768..32767>;
const SHORT: range = -32768..32767;
type Short2 = integer<SHORT>;         // range constants compose
let gain: real<0.0..1.0>;
```

Semantics:

- **Storage width** derives from the range: the smallest width whose
  domain covers it (two's complement when the range dips below zero).
  `integer<0..255>` is 8 bits; `integer<0..1114111>` is 21.
- **Constant range check**: `let b: Byte = 300;` is a compile-time error, and so
  is a named constant that does not fit (`const BIG: integer = 300; let b: Byte =
  BIG;`).
- **One evaluation of constants**: an array length, a range's bound, a generic
  argument, a `const`, a generate condition and a pattern accept the same
  expressions and give the same values.
- Assignments between differently constrained `integer` values are ordinary
  numeric assignments, not implicit packed-vector resizes. The destination
  constraint governs validity and storage; widening sign-extends the value.
  A connection is such an assignment, in each direction: a port may have another
  range than the signal or variable it is connected to, and every value is
  checked against the range of where it arrives. An `inout` port's net must be in
  both ranges. `integer` and `natural` do not connect without a conversion, with
  a range or without. `natural<lo..hi>` is checked like `integer<lo..hi>`; its
  bounds are never negative. Assigning or connecting a whole array or struct
  converts and checks each number against the destination's range.
- **Runtime range check**: every dynamic driver/update is checked before
  destination truncation. A write to a local or to a testbench's own `let`
  is checked where it is made: a value outside the
  range stops the process there, as an index out of range does, and nothing
  after it runs. A local's failure names that assignment; a testbench `let`'s
  names its declaration, as stimulus does. A read of a ranged local therefore
  always sees a value in its range, and an index of one needs no check of its
  own when the range fits the array. A ranged signal is checked at the
  assignment too, in a design and in a test alike, and the process stops there,
  as in VHDL: `r = n; r = 3;` with `n` outside the range of `r` stops the test
  at `r = n`, whatever the same process assigns after it in that delta cycle.
  The generated test executable fails with the signal path and declared
  domain. Checks cover both design-internal assignments and external testbench
  stimulus before either is narrowed to the destination storage.
- **A range holds wherever its type is written**: for a struct's field, an
  array's element, a tuple's part, an enum's payload, a function's parameter
  and its result, also where the range comes in as a type argument
  (`Pair<Byte>`). A whole value is checked when it is assigned or passed to a
  type with narrower ranges: a `Vec<integer>` given to a `Vec<Byte>` stops the
  process if one element does not fit, whatever the elements are: numbers,
  enums with a payload, or structs, tuples and arrays that hold arrays.
- `real<left..right>` documents and (later) checks the constraint; storage
  stays f64.
- **Arithmetic failures** follow VHDL. `integer` is a mathematical value, so
  an `integer` division or remainder by zero, and a `real` beyond `integer`
  converted to one, are run-time errors reported at the operation (an
  unselected `if`-expression arm never fails). `natural` arithmetic leaving
  0..2^64 - 1 is one too, and so is an `integer` result outside 64 bits: of
  `+ - *`, of a negation, and of the least `integer` divided by -1. `time` is
  counted in an `integer` and overflows as one: a `time` literal longer than
  9223372036854775807fs, about 9223 s, is a compile error, and only a literal that
  is the whole delay of `await` or `after` may be longer, up to
  18446744073709551615fs. In a constant an arithmetic failure is a compile
  error (`E-P021`), a division by zero of vectors and fixed-point numbers too. A result that comes back in range later (`high + 1 - 1`)
  has still left it. The compiler leaves the check out where the ranges of the
  operands show that the result fits, as for the counter of a loop over known
  bounds. `real` is IEEE-754, as VHDL's:
  `1.0 / 0.0` is infinity and `0.0 / 0.0` is NaN; `float` is too.
- **Vectors wrap, but do not divide by zero.** `+ - *` on `unsigned` and `signed`
  are modular. `/` and `%` by zero on them, and `/` on `ufixed` and `sfixed`, stop
  the test like Rust's panic: std's `Div` and `Rem` check the divisor and call
  `error!`. A divisor that a design may hold at 0 is guarded: `q = if b == 0 { 0 } else { a / b };`.

`std::numeric` provides the everyday names: `Byte`, `Short`, `Int`,
`Long`, `Positive` (the unsigned 64-bit number is the kernel `natural`). (`Char` is *not* among them — characters
are non-numeric symbols; see "The type kernel".)

---

### 3.27 Foreign C functions (`extern "C"`)

C libraries connect through Rust-style extern blocks:

```siox
extern "C" {
    pub fn cbrt(x: real) -> real;      // from the C math library
    pub fn labs(v: integer) -> integer;
}
```

Type mapping: `real` is `double`; `integer` (including aliases and constrained
forms) is the signed 64-bit ABI word; packed word-sized numeric types use the
unsigned 64-bit ABI word. The `std::ffi` types (`c_int`, `c_uint`, `c_short`,
`c_long`, `c_float`, …) cross at their C widths, `c_long` at the build host's,
and their results are extended back to the word. Calls are usable in combinational hardware
expressions, clocked updates, and testbenches; results are converted to the
destination's storage width.
The native binary resolves symbols at link time (the math library is linked by
default). Only the `"C"` ABI is open to programs; `"intrinsic"` is `core`'s,
for the compiler's built-in `real` math (`std::math`'s `sqrt`, `sin`, …).

The implemented boundary is scalar: a packed numeric must be 1 through 64
bits, and a function returns `real`, `integer`, one such packed value, or
nothing. A function with no return type is C `void`: a statement in a
testbench (or a function one calls), run in order, and an error wherever
hardware would reach it. A struct or fixed array of C scalars is passed by
pointer to a C-laid-out copy, which a process-local variable argument receives
back after the call (an out-parameter); such a function is testbench-only. An
aggregate result follows the build host's struct-return rules (x86-64 SysV,
AArch64), and a packed value wider than 64 bits crosses as little-endian words.
Generic declarations and `Char` are rejected before lowering. Compiler-emitted
objects leave foreign symbols for their consumer to link; generated native test
executables link the system C and math libraries plus any `--link FILE`.


## 4. Historical Phase 1 implementation plan

> **Status:** This section records the order used to bootstrap the compiler. It
> is not the active work queue. Implemented items remain useful as acceptance
> criteria, but current gaps and ownership live on [the project
> board](https://github.com/orgs/Siox-lang/projects/1), by Area (AST, IR, LLVM, Output, API, std, …).

Phase 1 was originally planned in stages, each with a concrete end goal and
acceptance tests.


### 3.28 Nominal type derivation

A new nominal type may derive from an existing one, reusing its representation
while being a distinct type. `type` stays an exact alias; parentheses make a
**newtype**:

```siox
enum Logic(ULogic);             // same variants, new type (gains its own impls)
#[vector]
struct Word([Bit]);             // a vector family: a packed newtype over an array
struct Meter(real);             // a newtype over a scalar
struct Pair([Meter; 2]);        // no directive: an ordinary struct, `.0` is the array
```

The parentheses are the same ones the type's constructor takes: `struct
Meter(real);` declares exactly the shape of `Meter(x)`, the conversion of the
next paragraph. They also leave nowhere to put a body, so **extension is not
expressible** — the rule below is enforced by the grammar, not by a check.
`:` is then only ever type ascription (fields, parameters, trait bounds).

Alias chains are exact and transitive: if `B = A` and
`A = integer<-16..15>`, a `B` signal has the same five-bit ranged-integer
representation and behavior. An array of an alias is an array of it:
`[Bytes; 4]` is four `Bytes`, whatever `Bytes` is.

**Derivation never extends.** A derived type has exactly its base's variants
or fields — it cannot add. To build a bigger type, use **composition**:

```siox
struct Header { valid: Bit, kind: unsigned<4> }
struct Packet { header: Header, data: unsigned<8> }   // holds one, not extends it
```

and read through the field that holds it (`pkt.header.valid`). Nested struct
fields flatten to dotted leaf signals, so composition costs nothing in
hardware.

The reason is that extension points opposite ways for the two kinds. Adding
*fields* narrows a struct — every `Packet` is still a `Header`, so the child
is a subtype. Adding *variants* widens an enum — every `Bit` is already a
`ULogic`, so the child is a **supertype**. Under a single `:` those two would
mean opposite things, and inherited behaviour would break differently in each:
a struct method returning `Self` could not fill a child's new fields, while an
enum method matching on `self` would meet variants it has no arm for. The
second is unfixable and hits every method, since enum methods match on `self`.
So siox has one rule instead: derivation shares representation and identity,
never members, and never behaviour — **a base's trait impls do not descend to
a derived type, and a derived type's impls do not leak to its base**. That is
how `Logic(ULogic)` gains `Resolve` while `ULogic` stays unresolved.

A newtype's value has its base's representation, and moving between the two is a
conversion like any other. `S(x)` of `struct S(signed<8>);` converts `x` as
`signed<8>(x)` does, sign and binary point kept, and a value its base cannot
hold stops as it would there. A written conversion of a newtype's value
(`integer(s)`, `real(q)`) goes through its base, unless a `From` is written for
the newtype itself.

So a `struct` newtype has only the operators and comparisons it defines or
derives (§3.5): `a / b` on `struct Celsius(signed<8>);` is an error until
`Celsius` has a `Div`. `type Celsius = signed<8>;` is the way to have everything
of the base. A literal beside a newtype over a vector is one of it, as in
`let c: Celsius = 1;`; any other value is converted by hand. A literal pattern on
such a newtype needs its `Eq`, a range pattern its `Ord`. Enums keep their own
`==` and `!=`.

An enum's base must itself be an enum. **An enum does not declare a storage
width.** Its width is derived, wide enough to hold every value it can take —
the larger of what the variant count needs and what the biggest explicit
discriminant needs (`enum Code { Lo = 1, Hi = 9 }` is two variants and four
bits). Where a *particular* wire width matters, it belongs to the thing
carrying the value — a port, a struct field, a function's return type — each
of which already declares a type, so the encoding is an ordinary conversion at
that boundary rather than a property of the enum:

```siox
enum State { Idle, Run, Done }
fn encode(s: State) -> unsigned<8> { … }   // the return type sets the width
```

**Conversions follow from derivation.** `T(x)` (the only conversion syntax —
no `as`, never implicit) is *auto-synthesized* along a derivation chain, where
it is always total because a newtype holds exactly its base's values
(`Logic(u)` between `Logic(ULogic)` and its base). Every other conversion —
including between two unrelated types whose values happen to line up, such as
`ULogic(bit)` — requires an explicit `impl From<S> for T`, which `T(x)` also
dispatches to. Because the mechanism is a constructor call, a conversion is
always visible at the site.

**A sized family's constructor.** For a `#[vector]` family, `T<range>(x)` — or
`T<args>(x)` for a family shaped by its parameters (§3.4) — is the kernel's
raw resize (`unsigned<16>(x)`) unless the family declares
`impl From<S> for T` for the argument's type: then it calls that impl, whose
body reads the format being built as **`Self::left`, `'right`, `'high`, `'low`
and `'length`**, VHDL's type attributes. That is how `std::fixed` and
`std::float` construct a number in any format without a separate conversion
function:

```siox
impl From<real> for float {
    static fn from(value: real) -> float { return float_word(value, Self::high, 0 - Self::low); }
}

let x: float<32, 23> = float<32, 23>(1.5);   // IEEE binary32 1.5
```
---

### 3.29 Uninitialized values (`default`)

Every signal always holds a value — there is no "no value" state. A declaration
without an initializer takes its type's **default**, written `T::default()`:

```siox
let p: Phase;          // == Phase::default(): the default Phase
let n: unsigned<8>;    // every element 'U'
let i: integer;        // == 0
```

The initializer of a hardware signal is one constant of the declared type, as
VHDL elaborates a default: literals, constants at any depth of a struct or an
array, and calls that fold, with branches and loops. A port or a signal
anywhere inside it is `E-P021`.

**Group declaration.** One `let` may declare several names with one type and
initializer, as VHDL's `signal a, b : bit := '0';` does. It is the sequence of
single declarations, each with its own copy of the initializer, wherever a
`let` may stand (signals, testbench storage, function and process locals):

```siox
let a, b: Bit = '0';           // let a: Bit = '0'; let b: Bit = '0';
let lo, hi: integer;           // both the default, 0
```

Extracting a tuple will be parenthesized, `let (q, r) = divmod(a, b);` (the
tuples proposal), so the two forms never share a spelling.

`default` is siox's default constructor — the `Default` trait, `fn default() ->
Self`, as rustc's. It is written either as `T::default()` (the trait method) or,
equivalently, as
**`T()`** — the zero-argument member of the same `T(...)` construction family
whose one-argument form `T(x)` is the conversion of §3.28. `T(...)` reads as
"construct a `T`", dispatched by its arguments: `T()` builds the default from
nothing (`Default::default()`), `T(x)` transforms an existing value. This is still a
*function* acting to produce data — the type name in call position names the
constructor, it does not invoke the inert data — consistent with every other
trait (`From::from`, `Add::add`, `Boolean::as_bool`). `new` is an ordinary
name: `S::new(42)` is a constructor the type declares, the Rust convention.
`T::new()` on a type that declares no `new` was the default's old spelling; it
is now an error (E-P001). The warning `renamed_default` (W-P020) is retired.

```siox
let p: Phase;                        // implicit: the default Phase
let p2: Phase = Phase();             // explicit: the same default, written out
let p3: Phase = Phase::default();    // and the trait spelling of it
let n: unsigned<8> = unsigned<8>();  // every element 'U'
```

**The derived default is structural** (VHDL's `T'LEFT`), applied recursively:

- an **enum** → its **first variant** (§3.8) — so an enum whose first variant
  carries a non-zero `= n` still defaults to a valid member, not a bare `0`;
- a **vector** → each element is its element type's default: an `unsigned`, a
  `signed` or a newtype over one is a vector of `Logic`, so it starts at all
  `'U'`; a vector of `Bit` starts at all `'0'`;
- a **number** (`integer`, `natural`, `real`) → zero; a **ranged number**
  (`integer<2..5>`) → zero, or the value nearest to it where the range leaves
  zero out (2);
- a **struct** → each field defaulted by its own type, and so is a field a struct
  literal leaves out (warned about, W-P016);
- an **array** → each element defaulted.

**A register needs a start value or a reset.** A counter without either stays
unknown, as in VHDL: arithmetic on a vector with an unknown element gives all
`'X'`, and `==` with it is not true, so `n = n + 1` never leaves `'X'` and
`await n == 3` never ends. Give the signal a value where it is declared, or
assign one under a reset:

```siox
entity Count { clk: Bit in, q: unsigned<8> out }
impl Count {
    let n: unsigned<8> = 0;              // without `= 0`, `q` stays unknown
    process { if clk.rising() { n = n + 1; } }
    q = n;
}
```

A port has no initializer, so an output that counts is driven from such a
signal. A signal in a generate `for` cannot have an initializer yet
(`E-P017`): reset it. A memory that nothing resets reads `'U'` where nothing
has been written.

A type **overrides** the structural default with `impl Default for T { static fn default() -> T { … } }`
(the body must be a constant). The std library uses this for the IEEE 1076-2019
defaults: `impl Default for Bit` → `'0'`, and `impl Default for Logic`/`ULogic` → `'U'`
(uninitialized), so an undriven `Logic` signal, alone or in a vector, powers on to `'U'`
rather than a plausible `'0'`. Applies to hardware signals and testbench locals alike.

**Uninitialized is not undriven.** The default is what a signal *starts* at;
whether anything ever drives over it is separate. A signal with no driver simply
keeps its `default()` value forever — deterministic, `'U'` for a `Logic` and never
an `'X'` (an undriven signal is a *warning*, §3.15/diagnostics, not an error). `'X'`/`'Z'`
arise only from genuine unknowns, never from the mere absence of a driver.

A type-level default is a **simulation** power-on value, not a synthesizable
reset — real hardware powers up indeterminate, and a defined reset value comes
from reset logic (§3.15). `default()` gives waveforms and testbenches a clean,
known starting state; it does not substitute for a reset.

---

### 3.30 Macros

A `macro` generates siox syntax at compile time. It is for abstractions that
must produce *structure* (signals, processes, items) or keep *syntax* that a
function would lose; behavior belongs in a function, parameterized hardware
in a generic entity, and regular repetition in a `for` generate. Macros
follow Rust's declarative macros 2.0: ordinary items, imported with `use`,
hygienic at the definition site.

```siox
pub macro twice($x: expr) { $x + $x }

macro probe($name: ident, $ty: type) { let $name: $ty; }

macro check($c: expr) { assert!($c); }                 // two forms,
macro check($c: expr, $m: expr) { assert!($c, $m); }   // chosen per call

impl Cpu {
    probe!(sum_q, unsigned<32>);       // implementation members
    process {
        check!(twice!(a) == 2 * a);    // a statement, around an expression
    }
}
```

- **Declaration.** `pub? macro name($p: kind, …) { body }` at module level,
  order-independent like every item. The body is tokens, parsed only when the
  macro is invoked. A parameter is `$name` in the list and in the body.
- **Fragment kinds.** `expr` (substituted as one operand: `$x * 2` with
  `$x = a + b` is `(a + b) * 2`), `ident`, `type`, `path`, `stmt` (without
  its `;`), `item`, and `tokens` (anything balanced). Each argument is checked
  against its kind at the call.
- **Repetition.** A last parameter written `$xs: expr...` takes the
  remaining arguments, zero or more. In the body, `for macro $x in $xs { … }`
  repeats its contents once per argument, `for macro $x in $xs join T { … }`
  puts the token `T` between repetitions, `$xs` forwards the arguments
  separated by commas, and `$xs::length` is their count:

  ```siox
  macro all($cs: expr...) { for macro $c in $cs { assert!($c); } }
  macro all_of($cs: expr...) { for macro $c in $cs join and { $c } }
  macro trace($fmt: expr, $args: expr...) { print!($fmt, $args); }
  ```

  The repetition happens during expansion; the generated code has no loop.
- **Forms.** A name may be declared several times; a call uses the first form,
  in declaration order, whose parameter count and kinds its arguments match.
  No match is an error listing the forms.
- **Invocation.** `name!(…)`, `name![…]` or `name!{…}`, by name, imported
  name or path (`debug::probe!(x)`). The position decides the expansion: one
  expression; statements; implementation members; or module items. In the
  last three a `()`/`[]` call ends with `;` and a `{}` call does not. siox has
  no block expressions, so an expression macro expands to one expression.
- **Hygiene.** A name the body declares (`let`, `for`, a label, an item) is
  private to that expansion and shows as `name#n` in diagnostics and
  `--emit expanded`. A name passed as an argument is the caller's. A free
  name in the body means what it means in the macro's module, so a public
  macro may call its module's functions (which must be `pub` to be usable at
  the call site) and its module's private macros.
- **Resolution.** Macros have their own namespace: `fn f` and `macro f`
  coexist. `use`, renames, globs and `pub use` re-exports work as for items;
  an imported macro never invoked is reported by `unused_import`.
- **Built-in macros.** `assert!`, `warn!`, `print!` and `error!` are ordinary
  macros declared in `core::macros` and visible everywhere through
  `core::prelude`; a user macro of the same name shadows one. Each expands to
  a compiler primitive, `builtin # assert(…)`, which only `core`'s macros may
  write. `error!("message")` fails the simulation unconditionally, like
  Rust's `panic!`. Written over these are `assert_eq!`, `assert_ne!`,
  `matches!`, `unreachable!`, `todo!` and `eprint!`; `format!` and `write!`
  make text ([std.md](std.md), `core::macros`).
  A function of your own called `print`, `assert`, `stop` or `read` is an
  ordinary function; `print(x)` calls it and `print!(..)` is the macro.
- **Expansion** happens after parsing and before name resolution, so
  generated code is checked exactly like handwritten code. A macro may invoke
  macros, at most 128 deep (rustc's default `recursion_limit`); an expansion
  may not declare a `macro`. Errors in an argument point at the call; errors
  in the body point into the declaration with the note `in an expansion of
  `name!``, from every stage. A built-in `assert!`, `warn!` or `print!` in a
  body reports the location of the outermost invocation at run time, as
  Rust's `line!()` does.
  `sioxc --emit expanded file.siox` prints the entry module after expansion.
- There is no `macro_rules!`, no procedural macro, and no user-defined `#[…]`:
  expansion substitutes syntax and runs no user code.

---

## Historical Stage 1 — Syntax freeze and examples

### Goal

Freeze the Phase 1 surface syntax enough to build the parser and early compiler.

### Work items

Define exact syntax for:

- Comments.
- Modules.
- Imports.
- Type aliases.
- Parameter lists.
- Structs.
- Enums.
- Entities.
- Implementations.
- Traits.
- Trait implementations.
- Attribute declarations.
- Attribute applications.
- Function/method declarations.
- Assignments.
- If/else.
- Match.
- Loops over static ranges (inclusive and directional: `0..2` is `0,1,2`,
  `2..0` is `2,1,0`) and over arrays of fixed length.
- Instance construction.
- Array/range syntax.
- Literals.
- Path syntax with `::`.
- Field syntax with `.`.

### Endgoal

A document named something like:

```text
siox_phase1_syntax.md
```

containing a frozen grammar sketch and 10 to 20 valid examples.

### Acceptance criteria

The following examples must have final Phase 1 syntax:

- Counter.
- Register with reset.
- Combinational mux.
- FSM.
- Ready/valid stream producer.
- Ready/valid stream consumer.
- Enum transition monitor using `'old`.
- Test entity with assertions.
- External entity binding.
- Attribute declaration and usage.

---

## Historical Stage 2 — Lexer and parser

### Goal

Parse Phase 1 source files into an AST.

### Work items

Implement:

- Tokenization.
- Source spans.
- Error recovery.
- Module item parser.
- Type parser.
- Expression parser.
- Statement parser.
- Attribute parser.
- Entity parser.
- Impl parser.
- Trait parser.
- Struct parser.
- Enum parser.
- Instance construction parser.
- Pattern parser.

### AST should represent

- Modules.
- Imports/aliases.
- Attributes.
- Attribute declarations.
- Entities.
- Structs.
- Enums.
- Traits.
- Implementations.
- Functions/methods.
- Parameters.
- Ports.
- Types.
- Expressions.
- Patterns.
- Statements.
- Assignments.
- Instances.

### Endgoal

The compiler can run:

```bash
sioxc counter.siox --emit source
```

and print a stable AST or pretty-printed source.

### Acceptance criteria

- Valid examples parse successfully.
- Invalid syntax gives useful error spans.
- Parser can recover after common mistakes.
- Pretty-printer round-trips simple examples.

---

## Historical Stage 3 — Name resolution and module system

### Goal

Resolve all names to declarations.

### Work items

Implement:

- Module namespace tree.
- Imports with `use`.
- Type aliases.
- Public/private visibility.
- `::` path resolution.
- Associated items on types.
- Trait names.
- Impl target names.
- Entity instance type names.
- Attribute names.

### Name-resolution rules

`use` imports names:

```siox
use std::logic::{Bit, Logic};
```

An import is resolved against the exact module named before `::{...}`. Loading
a module does not otherwise place its declarations in scope, and an imported
name may not collide with another import or a declaration in the importing
module. `pub use` re-exports the imported name as part of the importing
module's interface.

For a file compiled directly by `sioxc`, an ordinary module path maps relative
to the entry file (`use bus::spi::Master;` loads `bus/spi.siox`). `std::`
paths map relative to the configured `--std` directory instead.

Aliases create local names:

```siox
type Word = unsigned<32>;
```

Fully-qualified paths remain valid:

```siox
std::logic::Bit
```

They likewise select that exact module; the compiler never substitutes an
equally named declaration from a different loaded module. The implicit
`std::prelude` is the one exception to explicit importing. Its public
re-exports are available in every module.

### Endgoal

The compiler can say exactly what declaration every identifier refers to.

### Acceptance criteria

- Unknown names are reported.
- Ambiguous imports are reported.
- Private items cannot be accessed from outside their module.
- Attribute usage fails if the attribute was not declared/imported.
- Associated paths like `State::Idle` resolve correctly.

---

## Historical Stage 4 — Type system and kind checking

### Goal

Check all Phase 1 types and expressions.

### Work items

Implement:

- Primitive digital types.
- Integers and widths.
- `Bit`, `Logic`, `Bool`.
- Struct types.
- Enum types.
- Array/vector types.
- Entity types.
- Directional views.
- Bus modes.
- Function/method signatures.
- Trait bounds.
- Attribute value typing.
- Pattern typing.

### Digital type rules

Digital/discrete values support:

```siox
x::event
x::old
```

Range-like values support:

```siox
x::length
x::high
x::low
x::left
x::right
x::ascending
x'direction
```

Analogue attributes are not part of Phase 1:

```siox
x::ddt // invalid in Phase 1
```

### Endgoal

The compiler can reject ill-typed programs before elaboration.

### Acceptance criteria

- Cannot assign `unsigned<8>` to `unsigned<16>` without explicit conversion, unless widening rules are explicitly added.
- Cannot use undeclared attributes.
- Cannot apply attributes to wrong targets.
- Cannot write to `in` ports inside an entity.
- Cannot read unconnected outputs before they are driven, where detectable.
- Cannot call methods that are not available for a type or directional mode.
- Cannot use `Logic` as a condition without explicit comparison, if that rule is kept.

---

## Historical Stage 5 — Entity specialization and elaboration

### Goal

Turn parameterized entities and instances into a concrete elaborated hierarchy.

### Work items

Implement:

- Entity parameter substitution.
- Type parameter substitution.
- Instance creation.
- Port connection resolution.
- Shorthand `.clk` connection.
- Nested hierarchy.
- External entity stubs.
- Bus mode expansion.
- Direction checking.
- Constant expression evaluation for parameters.

### Elaboration example

Source:

```siox
let c: Counter<W = 8> = {
    .clk = clk,
    .rst = rst,
    .en = en,
    .count = count8,
};
```

Elaborated result:

```text
instance c: Counter<W=8>
    clk   -> local clk
    rst   -> local rst
    en    -> local en
    count -> local count8
```

### Endgoal

The compiler can produce a concrete instance graph.

### Acceptance criteria

- All entity parameters are known after elaboration.
- All required ports are connected or given a defined default policy.
- Direction violations are reported.
- Bus modes expand to leaf permissions.
- External entities are represented as black boxes.
- The elaborated hierarchy can be printed as a tree.

---

## Historical Stage 6 — Digital IR generation

### Goal

Lower typed/elaborated code into a simulator-friendly digital IR.

### Work items

Represent:

- Signals/state values.
- Combinational drivers.
- Event-controlled blocks.
- Assignments.
- Next-state updates.
- Instance connections.
- System attribute reads.
- Method calls after resolution/inlining or dispatch lowering.
- Match expressions.
- Assertions.

### Important IR distinction

Combinational assignment:

```text
Driver(signal, expression, condition/context)
```

Sequential assignment:

```text
OnEvent(event_condition): next(signal) = expression
```

`x::event` and `x::old` should become explicit IR operations.

Example:

```siox
if clk.rising() {
    q = d;
}
```

IR concept:

```text
EventBlock(
    condition = Rising(clk),
    updates = [Next(q) = Current(d)]
)
```

Where `Rising(clk)` lowers to:

```text
Event(clk) && Old(clk) == '0' && Current(clk) == '1'
```

### Endgoal

The compiler can print a normalized digital IR.

### Acceptance criteria

- Event dependencies are explicit.
- Combinational dependencies are explicit.
- Sequential updates are separated from immediate local assignments.
- `'event` and `'old` are represented directly.
- Method calls used in hardware code are resolved or lowered.

---

## Historical Stage 7 — Event-driven simulator core

### Goal

Simulate Phase 1 digital designs.

### Required simulator concepts

- Current value.
- Old value.
- Event flag.
- Delta cycle.
- Driver evaluation.
- Next-state queue.
- Commit phase.
- Wakeup scheduling.
- Stable-state detection.

### Basic simulation loop

```text
1. Apply initial values.
2. Evaluate combinational drivers.
3. Commit signal changes.
4. Mark 'event for changed values.
5. Wake event-controlled blocks whose event conditions may now be true.
6. Evaluate event-controlled blocks.
7. Queue next-state updates.
8. Commit next-state updates.
9. Repeat delta cycles until stable, or fail the test at the delta limit.
10. Advance simulation time when requested by test/stimulus.
```

### `'old` rule

For every digital value:

```text
x::old = value of x before its last committed change
x      = current value after the committed change
```

It is kept until the next change (VHDL's `'last_value`).

### `'event` rule

```text
x::event = true in the delta cycle where x changed
```

The value a signal is declared with is the value it starts with, and no event,
as a VHDL initial value: `let clk: Bit = '1';` in a test gives the hardware no
rising edge at time zero. What hardware computes from those values at time zero
is a first assignment, and an event one delta cycle later if it changes the
signal.

For structs:

```text
struct::event = any field changed
```

For arrays:

```text
array::event = any element changed
```

For enums:

```text
enum::event = variant changed
```

### Endgoal

The simulator can run basic designs and produce final signal values.

### Acceptance criteria

Must simulate correctly:

- Combinational mux.
- Register.
- Counter.
- FSM.
- Ready/valid handshaking.
- Enum transition monitor using `'old`.
- Struct event detection.
- Array element event detection.

---

## Historical Stage 8 — Test entities, assertions, and stimulus

### Goal

Allow users to write tests in siox itself.

### Test entity

```siox
#[test]
entity CounterTest {
}
```

A test entity may instantiate a DUT and create simulation stimulus.

### Phase 1 minimum test syntax

Keep this small initially.

Primitives — `await` is the one timing primitive (there is no `wait`, and a
manual clock pulse is plain code; `tick()` returns later as a std function):

```siox
await 10ns;                            // advance simulation time
clk = '1'; await 5ns; clk = '0';       // a manual pulse is just code
assert!(condition, "message");
```

#### `after`, `await`, and background clocks

Testbench assignments take an optional VHDL-style **`after`** delay: a
delayed write (the value is evaluated at schedule time, VHDL waveform
semantics). The self-toggle written outside a process is the canonical clock
generator:

```siox
clk = not clk after 5ns;    // outside a process: free-running clock, 10ns period
rst = '0' after 12ns;       // one-shot: applied 12ns from now
```

Outside a process the self-toggle is VHDL's concurrent
`clk <= not clk after 5 ns;`, a process sensitive to `clk`: it runs at time
zero and again each time `clk` changes, so the clock runs free. Alone in a
process it is the same clock, as in VHDL's `process (all)`: the process has no
`await`, so it follows what it reads. In a process that waits it is one delayed
write like any other, and is made once.

**A process of a test that waits runs its statements once**, as a VHDL process
ending in `wait;` does. One without `await`, also in what it calls, follows
what it reads, as one of an entity does ([3.11](#311-processes-are-concurrent-their-bodies-are-sequential)):
`process { c = b + 1; }` runs at time zero and at each change of `b`, and so
does a process that only checks or prints `b`. One that reads no signal runs
once. A test ends when its processes that run once have ended; those that
follow what they read do not keep it going.

`after` is **not a keyword** — like `not` and `await` it is a plain
identifier recognized by position (between an assignment's value and `;`),
and stays usable as a name everywhere else. `after` is testbench-only in
Phase 1; hardware impls reject it. (The old `clock()` sugar was removed —
the after-form is the one generator.)

The Process runtime recognizes the self-toggle outside a process as a
free-running clock and queues one-shot writes, the self-toggle inside a
process that waits among them, with their exact-width value, packed X/Z companion
plane and physical target offset captured at schedule time. Static and
dynamically indexed/field targets use the same queue; later selector changes
cannot retarget a pending write. One-shot writes use VHDL default-inertial waveform semantics: the pulse
rejection limit equals the delay, projected transactions are keyed by source
driver and physical scalar subelement, and a later assignment preserves only
the earlier equal-valued suffix within that rejection window. Composite and
overlapping whole/slice assignments are edited per scalar subelement. Phase 1
does not expose explicit `transport` or custom `reject` syntax. See
[simulation.md](simulation.md#simulation-time-and-the-event-wheel).

**A plain write beside a delayed one is a write `after 0fs`.** Where a process
of a test writes a signal with a delay, its plain writes of that signal
(`x = 7;`) are writes `after 0fs` on the same projected waveform, as `x <= 7;`
is `x <= 7 after 0 fs;` in VHDL. A plain write deletes that process's pending
delayed writes of `x`. A delayed write of another value after it in the same
delta cycle replaces it, by the inertial rule:

```siox
x = 1 after 5ns; await 1ns; x = 7;   // x is 7 at 1ns; the 1 never shows
x = 7; x = 1 after 5ns;              // x is 1 at 5ns; the 7 never shows
```

So a plain write and a delayed write in one process with no wait between them
give no pulse, as in VHDL. A wait between them lets the first value show:

```siox
rst = '1'; rst = '0' after 12ns;              // no pulse: rst never shows '1'
rst = '1'; await 0fs; rst = '0' after 12ns;   // '1' for 12ns
```

A signal declared with the value (`let rst: Bit = '1';`) needs only the delayed
write. A plain write of a signal that its process never writes with a delay is
written as before.

A computed delay that is negative (`x = 1 after b - a;`) fails the test where
the assignment is made, as in VHDL and as a negative `await` does: the error is
"`after` was given a negative time", with the line of the write, and the
process does not go on. A computed delay of no time is a delta cycle.

#### Generic functions and trait bounds

A function may be generic over a type with an optional trait bound:

```siox
fn maxi<T: Ord<T>>(a: T, b: T) -> T {   // or:  fn maxi<T>(a, b) where T: Ord<T>
    if a > b { return a; }
    return b;
}
```

Functions inline, so a call is its own monomorphization: the body dispatches
operators on the caller's concrete type (`signed`'s signed `Ord`, not the kernel
compare), and the bound is checked at the call site — a named struct/enum must
carry an explicit `impl Tr`, while kernel scalars and vectors satisfy the
built-in capabilities. `where T: Ord<T>` is exact sugar for `<T: Ord<T>>`; the two
forms parse to the same declaration. Abstract bodies are not type-checked on
their own — each call is.

#### Macros vs. functions

The **bang marks a macro** — a compile-time syntactic form (format-string
expansion, source-location capture), like Rust's. Everything else is an
ordinary function; the language does not classify functions as pure,
impure, or procedures:

```siox
print!("n = {} and sqrt({}) = {}", n, x, y);  // macro: {} expands per argument kind
assert!(cond, "message");                     // macro: captures the source location

stop();                                       // function: halt (test passes so far)
finish();                                     // function: end the simulation cleanly
seed(42);                                     // functions: deterministic RNG
let r: unsigned<8> = randint(10, 20);             //   (runtime-provided, std::rand)
```

`print!` auto-newlines (like `$display`); real values print as floats, `Char`
as the Unicode character, strings as Unicode text, and everything else as
decimal. Decimal formatting preserves the complete declared width, including
values wider than the target ABI word. Range violations on ranged numerics
report automatically — no syntax.

#### Format strings

`print!`, `assert!`/`warn!` messages and `write!` take Rust's format strings.
`{}` takes the next argument; `{{` and `}}` are literal braces; arguments are
taken in order (`{0}` and named arguments are errors). A placeholder may carry
a spec, `{:[[fill]align][+][#][0][width][.precision][type]}`:

| spec | meaning | example |
| --- | --- | --- |
| `.3` | three digits after the point (reals; `float`/fixed through `Display`) | `{:.3}` of `1.25` → `1.250` |
| `e`, `E` | scientific, Rust's form (`1.23e4`, `1.23E-4`); with `.n`, `n` digits | `{:.2e}` of `12345.678` → `1.23e4` |
| `x`, `X`, `b`, `o` | hex, binary, octal of an integer or vector; a negative kernel integer prints its two's complement | `{:x}` of `31` → `1f` |
| `#` | a radix prefix: `0x`, `0b`, `0o` | `{:#x}` → `0x1f` |
| `+` | always write a number's sign | `{:+}` → `+42` |
| width | pad to this many characters; numbers sit right, everything else left | `{:6}` → `    42` |
| `<` `^` `>` | align left, centre (odd padding goes right) or right, with an optional fill character before | `{:*^7}` → `**42***` |
| `0` | pad a number with zeros after its sign and prefix | `{:#06x}` → `0x001f` |
| `?` | the built-in form even when the type implements `Display`, with strings and characters quoted and a real keeping its point (Rust's `Debug`) | `{:?}` of `Pair { a: 1, b: 2 }` → `Pair { a: 1, b: 2 }`; of `"hi"` → `"hi"`; of `2.0` → `2.0` |

A malformed spec is an error, as is a radix form on a `real` or a precision or
notation on text or an enum. A width pads a placeholder's whole output, so a
struct or a `Display` impl's text aligns as one piece; the precision and
notation reach every number inside it.

Values without a `Display` impl print in a built-in form, after Rust's
`Debug`:

- numbers, `Char`, strings and enum variants as above;
- a struct (or a value declared through a view) as `Name { field: value, .. }`,
  recursively; a view prints its own name and fields;
- an array as `[a, b, c]`;
- a vector of character-literal enums (`Bit`, `Logic`) as its symbols in
  declared order, `10XZ`, as VHDL's `to_string` writes it; `unsigned` and
  `signed` stay numbers.

An `unsigned` or `signed` with an unknown element (`'U'`, `'X'`, `'Z'`, `'W'`,
`'-'`) is no number, and `{}` prints its elements: `UUUU`, `1X0Z`. `'L'` and `'H'`
count as 0 and 1. `{:b}` prints the elements, weak levels too, as VHDL's
`to_string` does; `{:x}` and `{:o}` print the digits of `to_hstring` and
`to_ostring`: `Z` where all bits of the digit are `'Z'`, `X` where another one is
unknown. A `ufixed`, `sfixed` or `float` prints as its value, 0 for an unset one.

A type prints its own way by implementing `core::fmt::Display` (in every
prelude, with `Formatter` and `write!`):

```siox
impl Display for Complex {
    fn fmt(f: Formatter) {
        write!(f, "{} + {}i", self.re, self.im);
    }
}

print!("z = {:.3}", z);   // z = 1.000 + 2.500i
```

A `fmt` body is a sequence of `write!` calls and `let`s, expanded where the
value is printed, so the runtime only ever writes text and numbers. A plain
`{}` inside it takes its caller's precision and notation, which is how
`{:.3}` reaches the parts above. `std::float`'s `float` and `std::fixed`'s
`ufixed`/`sfixed` implement `Display` as their value, so `{:.2}` of a
`ufixed<8, 4>` prints its two-decimal value.

`warn!(cond, "msg")` is the **non-fatal** sibling of `assert!`: a false
condition reports to stderr and counts toward the test's warning total, but
the test still passes. It is the recoverable tier of error handling.

A function may return an unsized vector (`-> [Logic]`, `-> unsigned`): the
size is set in its body, by the sized `let` it returns
(`let r: [Logic; 5..0] = ..; return r;`) or by the argument it returns.

A call evaluates each of its arguments once, in source order, before its body,
whether the body reads them or not, and every statement of a function runs where
it is reached, once and in order: `pick(z, 7 / z)` stops when `z` is 0, and so
does `let d: integer = 7 / z;` in a function that returns before it reads `d`.
An operator evaluates both operands. Only `and`, `or`, `nand` and `nor` of `Bool`
and `Bit` skip the right one where the left decides, as in VHDL, so
`valid and mem[i]` guards an index; `Logic` and vectors evaluate both. An arm of
an `if` or `match` that is not chosen does not run.

In hardware, a function call becomes combinational logic, so its body is
evaluated as values. It may contain `let`s, reassignment of its own locals,
`if`/`match` and `return`, and `for` loops whose bounds are constant once
the arguments' shapes are known (`for k in 0..v::length - 1`) or that go over
an array, as a VHDL function's variables and loops are. A loop unrolls; an `if` without a
`return` becomes a select per variable it assigns. A write to one element of
a local at a constant index (`r[v::low + k] = v[v::high - k];`), or to a
constant slice of an array local (`r[3..0] = v;`), replaces those elements.
An element holds whatever value of its enum is written, `'X'` as much
as `'1'`: as in VHDL, a metavalue means something only to a resolution
function or a numeric operator. A loop whose bounds depend on a runtime
value, and an element write at a runtime index, have no RTL form. A loop
whose bound is not constant still **simulates**: the process or concurrent
statement that reaches it runs as procedural code, re-run whenever a signal
it reads changes (a clocked one on its edge, as any process), and
`non_constant_loop_bound` (W-P019) warns that it has no RTL form.

In a simulation process, a function with or without a return value may contain locals,
branches, matches, loops, nested calls and `await`. Its body shares the caller's
canonical Process control flow: `return;` leaves that call and resumes the
caller, not the enclosing process. Each inline call site has its own locals.
Writable receivers and place arguments refer to the caller's storage; dynamic
selectors are captured before the callee runs, so changing a selector does not
retarget an already-bound argument. Computed arguments are evaluated once in
source order and retained across suspension. Signal writes still commit through
the scheduler; local writes remain immediate. A value return writes an ordinary
caller-owned result local before resuming the caller. Scalar, recursive struct,
directed-array and inferred generic returns retain their representation and
X/Z data across suspension, including types used only in lexical locals.
Conditional expression calls, including runtime file reads and foreign C calls,
execute only in the selected `if`/`match` arm;
loop-iterable calls execute once at loop entry, not on each back-edge. Reading
a parameter before a mutating call snapshots that value without redirecting
the parameter's writable alias; subsequent reads observe immediate writes.

**A parameter that the function only reads holds the value at the call**, as
VHDL's parameter of class constant. It does not change when the caller's
variable is written through another parameter, nor when a signal given for it
changes during a wait inside the function:

```siox
fn twice_more(n: integer, v: integer) { n = n + v; n = n + v; }
fn show_later(v: integer) { await 2ns; print!("the parameter is {}", v); }

twice_more(a, a);   // a variable `a` of 10 becomes 30, not 40
show_later(s);      // prints the value the signal `s` had at the call
```

A parameter stays the caller's object, for a signal the signal itself, when the
function assigns it, waits on it (`await p == '1';`, `p::event`, `p::old`),
calls a method on it (`clk.rising()`), or passes it to a function that does.
There is no word for VHDL's `signal` in a parameter list, so the use decides.
The catch: a function that polls a read-only parameter in a loop
(`while done != '1' { await 1ns; }`) sees the value from the call, and never the
change. Wait on it instead (`await done == '1';`).

A call that writes a parameter given a test's signal reads the signal's current
value, not its own pending write, as the same statements in the process do and
as VHDL's signal parameter does: `twice_more(a, 10)` on a signal `a` of 7
leaves it at 17 a delta cycle later, not at 27.

Testbench functions may recurse. A function whose body is one value (`if`/
`return` over operators and calls without effects: `fact`, `fib`, mutually
recursive `even`/`odd`) calls one shared native copy, each call running only on
the path its selection takes. So does one with loops and changing locals, if it
keeps to its own locals. Recursion deep enough to exhaust the native stack
fails the test, naming the function. Any other recursive function is expanded
once and keeps a frame per call on the process's runtime stack, so `await`,
signal writes, foreign calls and written parameters work inside it; in a `-g`
build one with loops does too. A frame saves each local
with its X/Z plane. Its parameters are copies, and a written parameter is
copied back to its argument when the call returns, so a parameter still writes
through to the caller's local as in a plain call (copy-in/copy-out: the same
variable passed for two parameters that are both written is where this differs
from aliasing; a parameter that is only read holds the value at the call in a
plain call too).
Writing back to a signal or storage argument from a recursive function is a
compile-time error (`E-P038`). Unsupported call forms must fail closed before argument or callee
effects escape a failed inline. Reset-time impl declarations execute
as source-ordered initialization CFGs before reactive hardware bootstrap and
ordinary stimulus. Calls may use loops, early returns and suspension here too;
the same scheduler resumes them. Initialization that suspends advances time
before ordinary processes start. A condition requiring hardware that has not
started cannot bootstrap itself; without a future initializer event this fails
explicitly. A test run initializes and runs only the selected test's own
declarations, hardware and connections, as VHDL elaborates each testbench by
itself; another test's design that never settles does not affect it.
Declarations after the first statement of a legacy implicit process retain that
process's source ordering.
Packed return metadata and initialized DUT input bindings publish before
hardware observes them; intermediate reset defaults are not waveform samples.
Literal empty-string initializers retain their zero-element semantics without
a packed assignment; runtime reads still execute even if their input is empty.
Functions in `after` expressions use the same lexical name/type checking and
call lowering. Delayed writes capture their target selectors and RHS before a
delay function mutates caller state or suspends. Pending events own the chosen
physical offset and only the selected value/companion payload, not a snapshot
of the entire aggregate. Inertial comparison and cancellation include packed
X/Z metadata, and expiry preserves untouched fields and scalar lanes. Delayed
lexical-local writes and mathematically ranged endpoints remain unsupported;
their lifetime and wider-value diagnostic contracts are not yet implemented.

#### No exceptions

siox has no `throw`/`catch`. Hardware has no exceptions — no call stack, no
unwinding — and calls inline into canonical values or process control flow with
nothing to unwind, so exception control flow has no meaning here. Errors instead take
one of three forms: **hardware error conditions are ordinary signals**
(`out error: Bit`, ready/valid); **fatal simulation errors** (`assert!`,
range violations, missing files) fail the test, like a panic; and
**recoverable conditions** use explicit status values/signals or `warn!`.
`exists("fixture.bin")` probes a source-relative path without failing;
`read<T>` failures are fatal: runtime reads identify the read expression's
source location and stop its entry before subsequent initializer or process
effects. A `Result`-style
value would ride on future payload-carrying enums — never a keyword.

File-returning primitives are typed initializers. In hardware/top declarations,
the compiler opens the literal source-relative path and bakes a ROM image into
the design. In a native `#[test]`, the generated executable opens the path when
the test runs; there the path may be any string value, resolved against the
source directory as a literal is. `read<String>` decodes UTF-8 into a
`String` in a test; in hardware `read<[Char; N]>` bakes fixed text. `read<integer>` consumes raw little-endian binary, while a
packed numeric request such as `read<unsigned<16>>` reads the integer data and
uses the ordinary `unsigned<16>(integer)` construction. One numeric element
consumes `ceil(width / 8)` file bytes. A destination may be one requested value
or a fixed array of it; short input zero-fills, and oversized, missing, or
invalid input fails the owning compile or test phase. In a `#[test]`,
`read<Vec<T>>` instead reads the whole file into a `Vec<T>` (std's growable
vector, in the prelude): as many elements as it holds, a trailing partial
element being an error. `read<[T]>` is an error, since a `[T]` takes its
length from its value. A `Vec`'s elements are writable (`xs[i] = v`), and
like any array it is a value: assigning it copies. An element may be a fixed
array (`Vec<[unsigned<8>; 2]>`): its packed bits, inner index 0 lowest, and
`xs[i][j] = v` updates the element. `xs.push(v)` appends, as a Rust `Vec`
does; an unset `Vec`, or `[]`, is empty. A `Vec` of a character enum
(`read<Vec<Logic>>`, `read<Vec<Bit>>`) reads a text file instead, one symbol
per element with whitespace skipped, as VHDL textio reads a
`std_logic_vector`; X/Z values survive element writes and pushes. Vectors
nest (`Vec<Vec<integer>>`): `rows[i][j] = v` and `rows[i].push(v)` act on
the inner vector in place, and assigning or pushing one copies every level.
A fixed array or text becomes a `Vec` where one is expected
(`xs = [7, 8, 9]`, `names.push("de")`), and a `Vec<T>` copies into a
`[T; N]`, its length checked when the copy runs.

Testbench `let`s run in **statement order**; a name not connected to a DUT
port is a plain local. `for` binds its loop variable, read-only: each
iteration binds it afresh, so assigning it is an error, as for a VHDL loop
parameter (a body-level `let` of the same name shadows it). Any array iterates
directly, Python-style — length is the `'length` system attribute. It is an
elaboration-time fact for declared arrays and a runtime value for an
`String` returned by `read<String>`. Other scalar values are not
iterable. The same loop works in a hardware process, over any array of fixed
length, and as a generate over a constant array (`for w in WIDTHS { … }`), which
builds one copy per element, named by index. The loop goes over the elements as
they are when it starts, from the left bound to the right one.

`while cond { … }` repeats while its condition holds, tested before each pass
and read through `Condition` as an `if` is. Its length is decided at run time,
so it belongs to testbenches and the functions they call: a `while` in an
entity body is an error, and so is a hardware call to a function that
contains one (hardware loops unroll at elaboration; use a `for` with constant
bounds). There is no `break`, `continue` or `loop`; a condition variable ends
a loop early.

```siox
let edges: integer = 0;
while count != 6 {           // poll the design, counting clock edges
    await clk.rising();
    edges = edges + 1;
}
```


`static let` declares a local that keeps its value between activations and
calls, with variable semantics: a write takes effect at once. It stands
directly in a process or function body (not inside an `if`, loop or
`match`), its initializer is a constant run once, and it cannot hold an
entity; in an entity body it is an error, since every body `let` is already
declared once. In a function there is **one copy per function**, as C's
`static`: every call shares it, from any process, and each test starts from
the initializer again.

```siox
fn next_id() -> integer {
    static let n: integer = 0;
    n = n + 1;
    return n;              // 1, then 2, then 3, ...
}
```

In a testbench process it acts as an ordinary local, since the body runs
once. In a hardware process it is VHDL's process variable: each instance has
its own, a write is read at once within one clock edge, and the value is kept
to the next edge. It is written only under a clock edge; a write outside one is
an error.

```siox
entity Sum { clk: Bit in, d: integer in, q: integer out, twice: integer out }
impl Sum {
    process {
        static let v: integer = 0;
        if clk.rising() { v = v + d; q = v; v = v + d; twice = v; v = v - d; }
    }
}
```

A generic function's `static let`, one in a process inside a generate block,
and a call from hardware of a function that has one are reported as not
supported yet.

A numeric range `left..right` in a `for` is **inclusive and directional**, exactly
like a bit slice or array range (§ Bits and slices): `0..2` visits `0, 1, 2`
and `2..0` visits `2, 1, 0` — reversing the endpoints reverses the traversal
over the *same* set. (This is not Python's half-open `range`; siox gives `..`
one meaning everywhere.) Both endpoints must be integer or packed-numeric
values. So an index loop over an `N`-element array runs to `N-1`:

```siox
let acc: unsigned<8> = 0;
for x in xs { acc = acc + x; }          // element iteration (no bounds needed)
for i in 0..xs::length - 1 { acc = acc + xs[i]; }   // 0,1,...,length-1
for i in xs::length - 1..0 { acc = acc + xs[i]; }   // same, high index first
```

For edge/level-driven stimulus in asynchronous external testbenches, `await` waits
on the scheduler those clocks run on:

```siox
await 10ns;                 // advance simulation time
await clk.rising();          // wait for the next rising edge (also clk.falling(), 'event)
await count == 7;           // wait until a condition holds
await done == '1' for 8us;  // the condition, or 8 µs, whichever comes first
```

`await`'s three forms are: a **duration** (advance time), an **edge**
(`clk.rising()`/`clk.falling()`/`'event`), and a **condition** (any boolean).
An edge or condition may take a timeout, `for <time>`, as VHDL's
`wait until … for …`: the wait ends when the trigger fires or the time has
passed, whichever is first, and the statements after it re-read the condition
to tell which (`assert!(done == '1', "no response within 8 µs");`). The
timeout must be a time, and a plain delay is not given one (`await 5ns for
10ns` is an error). A condition is read when something it reads changes, a signal
or a variable of the test, as in VHDL's `wait until`: one that holds already
is waited for all the same, until such a change leaves it true (or the
timeout ends the wait). When the trigger
fires the process goes on in that delta cycle, again as in VHDL: after
`await clk.rising();` a register clocked by `clk` still holds its value from
before the edge (read it after `await clk.falling();`, or one edge later),
and a value the process writes next is sampled at the following edge. Edge
and condition forms are driven by the background clocks — the scheduler steps
the clocks until the trigger fires. The scheduler is compiled into the native
test binary. (`wait`/`tick` remain for straight-line, self-clocked stimulus.)

Example:

```siox
#[test]
entity CounterTest {
}

impl CounterTest {
    let clk: Bit = '0';
    let rst: Logic = '1';
    let en: Bit = '1';
    let count: unsigned<8>;

    let dut: Counter<W = 8> = {
        .clk = clk,
        .rst = rst,
        .en = en,
        .count = count,
    };

    clk = not clk after 5ns;       // background clock, 10ns period

    process {
        await 10ns;
        rst = '0';

        for i in 0..9 {            // inclusive: 0,1,...,9 — ten rising edges
            await clk.rising();
        }
        await clk.falling();       // the tenth edge is counted a delta later

        assert!(count == 10, "counter should increment 10 times");
    }
}
```

Native tests may use several independently suspending foreground processes
plus clocks, each a self-toggle statement outside a process
(`clk = not clk after 5ns;`). All selected processes become ready after
ordered initialization, together with the hardware, in the first delta cycle
of time zero. Each has its own continuation,
and an `await` suspends only that process. Clocks become ready regardless of
where they are declared relative to stimulus. The fixed scheduler cooperatively
dispatches ready entries in stable process-ID order on one host thread; it
never runs one foreground process to completion before starting the others.
A test's processes follow VHDL's rules for a testbench: a `let` outside
the processes is a signal, written a delta cycle later, and the
design is read after a wait ([simulation.md](simulation.md), "A test is a
VHDL testbench").
Parallel host-thread execution remains a Phase 2 runtime optimization.

Exact test-time syntax can be simplified for MVP.

### Endgoal

`sioxc --test` discovers `#[test]` entities and compiles a native test
executable. The compiler does not run it.

### Acceptance criteria

- Passing assertions report success.
- Failing assertions report file/span/message.
- Multiple tests can run.
- Simulation time can advance.
- Clock stimulus can be generated.

---

## Historical Stage 9 — Waveform and tracing output

### Goal

Export simulation traces for debugging.

### Work items

- Record signal changes.
- Record hierarchy paths.
- Record enum values as symbolic names.
- Record struct fields recursively.
- Export VCD and compressed FST from the same scheduler change points.

### Example CLI

The original `siox sim ...` sketch is obsolete: `sioxc` has no `sim` command.
The generated native test executable owns the waveform options and writes the
files directly: `./tests -o trace.fst` or `./tests -o trace.vcd`.

### Endgoal

The user can open a waveform file in GTKWave or another viewer.

### Acceptance criteria

- Counter waveform shows `clk`, `rst`, `en`, `count`.
- FSM waveform shows symbolic states or encoded values.
- Struct fields appear as separate trace paths.
- `'old` does not need to be dumped by default, but may be enabled as debug trace.

---

## Historical Stage 10 — Diagnostics and lint rules

### Goal

Make the compiler useful and safe to develop with.

### Required diagnostics

Errors:

- Unknown name.
- Duplicate item.
- Type mismatch.
- Invalid port direction write.
- Missing port connection.
- Invalid attribute target.
- Invalid attribute value type.
- Invalid method call.
- Invalid pattern.
- Compile-time hardware/top `read<T>` failure or data that does
  not fit its declared target (E-P023). The same failure in a native `#[test]`
  is reported by the generated executable and fails that test.
- Use of Phase 2-only analogue syntax.
- Signal driven from multiple independent contexts when its type has no
  `impl Resolve` (E-P014).
- A `match` expression that does not cover every value of its scrutinee
  (E-P039): it has no value to produce for the rest. The statement form, which
  may take no arm, is the warning below.

Warnings:

- Possible latch from incomplete combinational assignment.
- Unused signal.
- Unused parameter.
- Unused import.
- Unreachable match arm.
- Non-exhaustive `match` statement, if no `_` arm exists (W-P007).
- Suspicious `Logic` comparison.
- Reset pattern possibly unintended.

### Endgoal

Error messages should point to useful spans and explain the rule.

### Acceptance criteria

Every diagnostic should include:

- Error code.
- Main span.
- Clear message.
- Optional help text.
- Related spans where useful.

Example:

```text
error[E-P0XX]: cannot assign to input port `ready`
  --> stream.siox:42:9
   |
42 |         self.ready = '1';
   |         ^^^^^^^^^^ input fields are read-only in `Stream<T> StreamSource`
help: `ready` is declared as `in ready;` in this view
```

---

## Historical Stage 11 — Minimal digital standard library

### Goal

Provide enough standard types and helpers to write real Phase 1 examples.

### Modules

Suggested initial modules:

```text
std::logic
std::bits
std::ops
std::math
std::attrs
std::sim
std::assert
```

### The type kernel

The language kernel provides exactly four base types:

- **`integer`** — the signed 64-bit integer, a mathematical number: leaving
  it is an error, never a wrap. (Boolean truth is the `Bool` type —
  `true`/`false` — not `integer`; see 3.16.)
- **`natural`** — its unsigned counterpart, 0 to 2^64 - 1 (C's `unsigned
  long`), with the same errors (`n - 1` at 0, `/ 0`). It mixes with `integer`
  only through `natural(i)` / `integer(n)`, which check the range; a literal
  takes its type (`n + 1`).

  **An integer literal must fit its type.** A decimal outside the range is
  `E-P003`, never a wrap. A radix literal (`0x…`, `0b…`) of up to 64 bits is a
  bit pattern read by its type: `0xFFFF_FFFF_FFFF_FFFF` is -1 as an `integer`
  and 2^64 - 1 as a `natural`; a longer one fits neither.
- **`real`** — unconstrained float (f64 in simulation).
- **`Char`** — a character *symbol*, deliberately **non-numeric**.
  Characters and strings have no numbers: a numbering exists only relative
  to an encoding table (ASCII is not the only table), so `integer <-> Char`
  conversion goes through a named std table (`Unicode.code(c)`,
  `Ascii.char(65)`, ... — VHDL's `'pos`/`'val` made explicit and
  table-scoped). Equality on symbols is intrinsic; ordering and arithmetic
  are not. Storage is an implementation detail.

  **A character literal's identity comes from the context type**: against a
  `Char` (or an element of text) it reads through Unicode — the default
  table; against `Bit`/`Logic`/an enum it reads as the matching variant
  (`'Z'` is the Logic value, not code point 90); against a future encoding
  type (`Ascii`) it reads through that table. A context that cannot read a
  character — a numeric type — is an error: `n == 'c'` with `n: unsigned<8>`
  does not compile; convert through a table instead. Any Unicode symbol is
  a valid literal (`'€'`).

  A **string literal `"c"` is not a character**: double quotes always mean
  a *sequence*, never a single `Char`/`Logic`/enum value, so it cannot stand
  in for a scalar (`s: Logic = "0"` is an error — use `'0'`). Against an array
  target a string reads element-wise by context (like VHDL): a Logic vector
  takes each char as a `std_ulogic` value (`"01X0"`), and a char-enum array
  takes each char as a variant (`"rgb"`); the type error, when the shape
  doesn't fit, points at the string literal.

Plus the type machinery: enums (including character-literal variants —
symbol domains themselves), structs, arrays, ranges, value-range
constraints (3.26), and events. Every other type is declared in `std/` as
ordinary source, the way VHDL declares `bit`, `boolean` and `std_ulogic`
in library code — `unsigned<N>`/`signed<N>` derive from `Logic`, `std::numeric`
derives the C-style ranged integers, and fixed text is `[Char; N]` with its
length fixed at elaboration from the initializer; growable text is std's
`String`. UTF-8 is a std encoding table applied at
source/IO boundaries, never the in-memory shape.

The source declarations and operator/encoding implementations in `core/` and
`std/` are authoritative. The compiler identifies hook types/traits, while
enum values, truth tables and resolution behavior come from their source.

### `std::logic`

The current scalar declarations are (discriminants omitted here; see
`std/logic.siox` for the source-owned packed encoding):

```siox
pub enum Bit {
    '0',
    '1'
}

pub enum ULogic { 'U', 'X', '0', '1', 'Z', 'W', 'L', 'H', '-' }
pub enum Logic(ULogic);
```

`Bit` and `ULogic` are unresolved. `Logic` retains the nine-state domain and
adds source-defined resolution. `Bool { false, true }` is declared separately
in `core::primitive` and re-exported through the preludes.

There is no dedicated clock type: any `Logic`/`Bit` signal is a clock when edge
detection is applied to it (`clk.rising()`, per 3.10).

### `std::bits`

Contains the derived numeric vectors:

```siox
unsigned<N>   // vector of Logic, unsigned interpretation  (VHDL `unsigned`)
signed<N>    // vector of Logic, two's-complement          (VHDL `signed`)
```

Both are derived from `Logic` but accept the kernel base type `integer` on
assignment (`let x: unsigned<8> = 42;`), plus operations:

- Arithmetic.
- Bitwise logic.
- Comparisons.
- Shifts.
- Slices.
- Concatenation via `{hi, lo}`.

### `std::attrs`

The metadata declarations include:

```siox
pub attr keep: Bool for let, port = false;
pub attr library: [Char] for entity = "";
pub attr name: [Char] for entity = "";
```

`#[test]` is a directive, not an ordinary metadata attribute. A user-declared
`attr test` does not register a test entity.

### `std::sim`

Provides physical simulation quantities and their source-defined suffixes:

```siox
pub struct time(integer);       // femtoseconds
pub struct frequency(real);     // hertz
```

`await` and `after` use the fixed scheduler. `tick`/`run` are not current
library entry points; the compiler builds executables rather than running them.

### Endgoal

Examples should not need private compiler magic except for primitive types and system attributes.

### Acceptance criteria

- Counter compiles with standard imports.
- FSM compiles with standard imports.
- Stream bus compiles with standard imports.
- Tests compile with standard imports.

---

## Historical Stage 12 — CLI and project workflow

### Goal

Make Phase 1 usable from the command line.

### Commands

Minimum commands:

```bash
sioxc <file>
sioxc <file> --emit metadata
sioxc --test <file> -o <test-executable>
```

Useful debug commands:

```bash
sioxc <file> --emit ast
sioxc <file> --emit ir
sioxc <file> --emit tree
```

### Endgoal

A user can write examples, check them, run simulations, and inspect output.

### Acceptance criteria

- `sioxc counter.siox --emit metadata` reports success.
- `sioxc --test counter_test.siox -o counter-tests` produces a runnable test
  executable.
- The produced executable accepts a qualified test-name filter.
- Compiler exits nonzero on compilation failure; the test executable exits
  nonzero on test failure.

---

## 5. Phase 1 example suite

The Phase 1 repository should include examples that double as regression tests.

Required examples:

1. `basic_mux.siox`
2. `register.siox`
3. `counter.siox`
4. `fsm.siox`
5. `enum_event_monitor.siox`
6. `packet_struct_event.siox`
7. `stream_bus.siox`
8. `producer_consumer.siox`
9. `external_entity_stub.siox`
10. `attribute_usage.siox`
11. `counter_test.siox`
12. `fsm_test.siox`

These artifacts live in the sibling `siox-tests` repository. CI checks their
presence against this list before running the full corpus, so nearby tests
cannot silently substitute for a missing named example. Runnable examples
compile to native test executables with assertions and waveform checks.
`packet_struct_event.siox` includes whole nested struct/array `'old` snapshots,
directed array relabeling, current dynamic selectors and 128-bit X/Z data.
`external_entity_stub.siox` is deliberately a metadata/tree-only foreign black
box; it demonstrates parameterized ports and library/name annotations, not
foreign HDL execution. External library loading remains Phase 3.

---

## 6. Phase 1 final deliverable

Phase 1 is complete when the project can:

```text
1. Parse the Phase 1 syntax.
2. Resolve modules, names, attributes, and paths.
3. Type-check digital entities, structs, enums, traits, and impls.
4. Elaborate parameterized entities into a concrete hierarchy.
5. Lower designs into digital simulation IR.
6. Simulate combinational and sequential digital behavior.
7. Support `'event` and `'old` on all digital/discrete values.
8. Run `#[test]` entities.
9. Evaluate assertions.
10. Export waveforms.
11. Report useful diagnostics.
```

At that point, siox has a real digital HDL foundation. Phase 2 can then add analogue `domain`, `across`, `through`, `'ddt`, analysis domains, physical solvers, and mixed-signal bridges without destabilizing the digital core.

---

## 7. Historical Phase 1 implementation order

The shortest practical path is:

```text
1. Syntax examples and grammar sketch.
2. Lexer/parser/AST.
3. Pretty-printer.
4. Name resolution.
5. Type checking.
6. Entity specialization and elaboration.
7. Digital IR.
8. Event-driven simulator.
9. Test runner and assertions.
10. Waveform output.
11. Diagnostics polish.
12. Standard library cleanup.
```

Do not start analogue until the digital simulator is stable enough to support tests, clocks, events, and waveforms.

---

## 8. Phase 1 design philosophy

Phase 1 should stay strict and simple.

Prefer:

```text
clear type rules
explicit conversions
entity bodies as pure interfaces
attributes declared before use
single assignment operator by context
system attributes for simulation hooks
simulation-first implementation
```

Avoid:

```text
implicit broad conversions
hidden entity constants
payload enums
runtime virtual dispatch
analogue syntax
schematic syntax
synthesis-specific behavior
```

The result should feel like a modern, compact HDL core: less verbose than VHDL, more hardware-specific than Rust, and easier to simulate than a general-purpose language pretending to be hardware.
