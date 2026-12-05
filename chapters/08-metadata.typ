#import "../style.typ": *

= Metadata and directives

siox separates two things other HDLs mix: *metadata*, which only tools read,
and *directives*, which change what the compiler does.

#table(
  columns: (auto, auto, 1fr),
  table.header([], [*Spelling*], [*Removing it changes*]),
  table.hline(stroke: 0.5pt),
  [metadata], [`attr keep for probe = true;`], [only what a downstream tool sees],
  [directive], [`#[test]`, `#[allow(...)]`], [what the compiler emits, accepts, or reports],
)

== Declared attributes
#status("done")

An attribute is declared once, with a type, the targets it may apply to, and
a default. It is then bound from outside the declaration it describes, and
read back with the tick:

```siox
pub attr external_clock: Bool for Pll = false;   // declaration
pub attr speed: integer for entity, let = 1;

impl Top {
    attr external_clock for p = true;           // binds the instance `p`
    attr speed = 3;                             // binds the entity `Top`

    let p: Pll = { .clk = clk, .locked = l };

    count = p::speed;    // the binding on p, else Pll's binding, else the default
}
```

An implementation can also declare an attribute that every value of its type
answers, such as the fixed-point formats' `x::integers` and `x::fractions`
(type attributes, in the previous chapter).

Because every attribute has a default, a read always has a value. Bindings
are compile-time constants, so a read costs nothing in the circuit. Binding
an attribute twice on one declaration is an error; a binding never silently
overrides another. Metadata bound on an instance appears on it in the
elaborated instance tree (`p: Pll [external_clock = true]`), for netlist and
constraint tools to export.

== Directives
#status("done")

`#[...]` is reserved for directives. Like rustc's built-in attributes they
are part of the compiler and declared nowhere: they cannot be imported,
renamed or shadowed, and take no value. A module's own `attr test` is
metadata, bound with `attr test for X = …;`, and never makes a test.

- `#[test]` compiles an entity into the test executable.
- `#[allow(lint, …)]`, `#[warn]`, `#[deny]` and `#[forbid]` set lint levels.
- `#[inline(always)]` and `#[inline(never)]` choose whether the simulation
  expands a function's calls in place or calls one shared copy; `#[inline]` is
  a hint to expand. Without one, small functions are expanded and larger ones
  shared. It is a choice about the simulation only: a function means the same
  in hardware either way.
- `#[derive(Eq, Ord)]` on a struct writes its comparison impls.
- `#[latched]` and `#[latch]` will make a function a pipeline and mark its
  stages (@pipelines)
  #status("proposal").

There is deliberately no `#[cfg]`. The compile-time target is a value,
`std::target`, folded before reachability: both branches of a choice are
type-checked and there is one IR, where a directive that deletes code would let
two configurations drift apart.

Metadata written as `#[...]` is an error whose help gives the `attr` binding
that replaces it.

== Lints <lints>
#status("done")

Every warning is a *lint* with a snake_case name, as in rustc:
`possible_latch`, `unused_signal`, `undriven_output`, `combinational_loop`,
`dead_assignment`, `non_exhaustive_match`, `incomplete_struct_literal`, and
the others. A level is set for the item or statement a directive precedes, for
a whole module with `#![...]`, or for everything from the command line with
`-A`, `-W`, `-D` and `-F`:

```siox
module design;
#![deny(warnings)]                    // every warning in this module fails the build

impl Pipeline {
    #[allow(undriven_output)]         // a probe kept for the waveform
    let probe: unsigned[8];
}
```

The innermost level wins; `forbid` cannot be lowered by anything inside it.
A denied lint is a real error, and says which directive or flag made it one.
