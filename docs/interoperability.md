# Interoperability

How siox talks to the outside world: foreign C functions, foreign HDLs, file
I/O, editors, and compiler embedding.

## Foreign functions (`extern "C"`)

A design or testbench may call C functions declared `extern "C"`:

```siox
extern "C" { fn sin(x: real) -> real; }
```

Only the `"C"` ABI is supported. Its current contract is deliberately scalar:

- `real` maps to C `double`.
- `integer`, including aliases and constrained forms, maps to a signed 64-bit
  ABI word.
- A packed numeric type from 1 through 64 bits maps to an unsigned 64-bit ABI
  word; the result is converted to its declared storage width.
- A `std::ffi` type is passed at its C width: `c_int` as a 32-bit `int`,
  `c_uchar` as an `unsigned char`, `c_float` as a `float`, `c_long` at the
  build host's `long` width. Its result is extended back to the 64-bit word,
  sign-extended for the signed types. Declare a C function with these types
  whenever its prototype has them, since a narrower result read as a 64-bit
  word has undefined upper bits:

  ```siox
  use std::ffi::{c_int, c_double};
  extern "C" { fn ilogb(x: c_double) -> c_int; }
  ```

A declaration with a scalar return value is usable in combinational
expressions, clocked logic, and testbenches. A declaration with no return
type is a C `void` function, called for its effect:

```siox
extern "C" { fn srand(seed: integer); }
```

Its call is a statement in a testbench process, or in a function a testbench
calls, and runs in statement order. Hardware has no place to order an effect,
so a call from hardware is rejected: directly (`E-P008`), and through any
chain of function calls that reaches one. Using a void call as a value is a
type error. The same rule covers the runtime's own testbench-only intrinsics
(`rand`, `read`), which are not C functions.

A **struct or fixed array** parameter crosses by pointer, to a copy laid out
as C lays it out (natural alignment, zeroed padding), so a C function taking
`int *`, `double *` or `struct timeval *` can be declared directly:

```siox
use std::ffi::{c_int, c_double};
struct TimeVal { pub sec: integer, pub usec: integer, }
extern "C" {
    fn frexp(x: c_double, exponent: [c_int; 1]) -> c_double;
    fn gettimeofday(tv: TimeVal, zone: natural) -> c_int;
}
```

Its leaves must be C scalars: `integer`, `natural`, `real` (a `double`),
ranged integers (the smallest C integer holding the range, so a `c_int` field
is an `int`), `c_float` (a `float`), and packed values (up to 64 bits a C
integer, wider ones little-endian 64-bit words). When the argument is a
process-local variable it receives what C writes through the pointer, as an
out-parameter: after `frexp(8.0, e)`, `e[0]` is 4. Other arguments are passed
read-only. Such a function is testbench-only, since hardware holds an
aggregate as separate signals. An aggregate **result** follows the build
host's struct-return rules: on x86-64 SysV, up to 16 bytes come back in
registers by eightbyte class (INTEGER or SSE) and larger ones through a hidden
`sret` buffer; on AArch64, a homogeneous aggregate of up to four doubles or
floats comes back in vector registers, up to 16 bytes in x0/x1, and larger
ones through `sret`. Another host reports that it has no rule. An
`unsigned<128>` result is a C `unsigned __int128`.

A C pointer that siox only holds, such as a `FILE *` or a C model's context,
is a `std::ffi::Handle`. It crosses as the pointer itself, by value; siox can
store it, pass it back, compare it and test `is_null()`, while C creates and
frees what it points at:

```siox
use std::ffi::{c_int, Handle};
extern "C" {
    fn tmpfile() -> Handle;
    fn fputc(c: c_int, file: Handle) -> c_int;
    fn fclose(file: Handle) -> c_int;
}
```

Generic declarations and characters are rejected during type checking. Wrap
such an API in a C adapter that accepts and returns the types above.

In the **native binary**, symbols resolve at link time. `std::math` uses no
foreign symbols — its `real` functions are compiler built-ins — but the math
library is linked by default, so a C declaration of `sin`, `labs` and the
like resolves out of the box. A test executable links further objects and
libraries named with `--link FILE` (repeatable; `CompileRequest::with_link` in
the API), which is how a testbench reaches its own C models:

```sh
clang -c model.c -o model.o
sioxc --test model_test.siox --link model.o -o model-tests
```

Other symbols may be resolved by a consumer linking a compiler-emitted object.
Library search paths and `-l` discovery belong to the project tool.

## Foreign HDLs

Phase 1 meets other HDLs only at an `extern entity`: a black box whose
interface siox elaborates and checks, with `library`/`name` metadata naming the
foreign implementation (`siox-tests/external_entity_stub.siox`). Nothing
simulates or emits a foreign design yet; that is Phase 3 ([roadmap](roadmap.md)).
This section fixes what a siox value and a siox operation *mean* at such a
boundary, so a future co-simulation bridge, foreign-interface import, or
RTL/HDL exporter preserves siox semantics instead of inheriting the other
language's.

It covers VHDL, Verilog, SystemVerilog, SystemC, and Chisel/FIRRTL. Chisel
reaches other tools through the SystemVerilog `firtool` emits, so a Chisel
design meets siox there; its own rules matter only when one is written against
a siox interface.

### What crosses unchanged

| siox | VHDL | Verilog | SystemVerilog | SystemC | Chisel |
|---|---|---|---|---|---|
| `entity` + `impl` | entity + architecture | `module` | `module` | `SC_MODULE` | `Module` |
| `<W: integer>` | generic | `parameter` | `parameter` | template/constructor argument | Scala parameter |
| `<T>` type parameter | VHDL-2008 type generic | none | `parameter type` | template | Scala type parameter |
| `in` / `out` / `inout` | same | `input`/`output`/`inout` | same | `sc_in`/`sc_out`/`sc_inout` | `Input`/`Output`/`Analog` |
| `.x = y` | named association | `.x(y)` | `.x(y)` | port binding | `<>` / `:=` |
| `for`/`if` generate | `for`/`if generate` | `generate` | `generate` | constructor loop | Scala loop |
| `if clk.rising()` register | `rising_edge(clk)` | `always @(posedge clk)` | `always_ff` | `SC_METHOD` on `clk.pos()` | `Reg` (implicit clock) |
| impl-body statement | concurrent assignment | `assign` | `assign`/`always_comb` | `SC_METHOD` | `:=` |
| delta cycles, `after` (inertial), `transport` | identical | nonblocking update, `#` delay | same | `sc_signal` update phase | none (cycle-based) |
| `real` | `real` | `real` | `real` | `double` | none in hardware |
| `enum` | enumeration type | none | `enum` | C++ `enum` | `ChiselEnum` |

Traits, macros, `match`, inlining and generics are resolved before any boundary
and have nothing to map.

### Boundary rules

A bridge or exporter follows these. "4-state" means Verilog/SystemVerilog
`logic`/`wire` and SystemC `sc_logic`; "2-state" means SystemVerilog `bit`/`int`,
SystemC `bool`/`sc_uint`, and Chisel.

1. **Logic values.** A 4-state port is typed `Logic` (or `[Logic; N]`) on the
   siox side; the nine values are a superset of the four, so the boundary
   translates and the user writes nothing.

   - **Into siox** nothing changes: `0`, `1`, `x`, `z` are `'0'`, `'1'`,
     `'X'`, `'Z'`.
   - **Out of siox** each element is collapsed by IEEE 1164 `To_X01Z`, as
     mixed-language simulators do: `'L'`→`0`, `'H'`→`1`,
     `'U'`/`'W'`/`'-'`→`x`, and the other four pass through. This is the
     defined meaning of a siox value in Verilog, not a loss, and is not
     reported.
   - **`inout`**: the net stays a resolved siox `Logic`. The foreign driver
     joins it as one more `Logic` driver, and the foreign side reads the
     resolved value through `To_X01Z`. For strong drivers `Logic`'s
     resolution agrees with a Verilog `wire` (`0` against `1` is `x`, `z`
     yields to anything, `x` wins).
   - **Strength**, where a Verilog net carries it: `pull`/`weak` `0`, `1`, `x`
     enter as `'L'`, `'H'`, `'W'`, and `'L'`/`'H'` leave as `weak0`/`weak1`,
     so a Verilog `pullup` resolves against a siox driver as in Verilog. A
     bridge without strength sees a pull-up as a strong `1`.
   - **2-state** (`Bit`, `unsigned`, `signed`, and 2-state foreign types):
     `'1'` and `'H'` are `1` and everything else is `0`, as SystemVerilog's
     4-to-2 cast. An `x` or `z` reaching a 2-state siox port is the one real
     loss, and a bridge warns on the first one per port. Ports that face a
     4-state design should therefore be `Logic`.

   VHDL needs none of this: `Logic` is `std_logic` and `Bit` is `bit`, value
   for value.
2. **Widths.** A siox operator produces its operands' width and wraps, and an
   assignment must match its target's width exactly, as VHDL `numeric_std`.
   Chisel's `+` (`+%`) agrees; its `+&` widens. Verilog and SystemVerilog size
   an expression to its context, so the carry of a wider target survives: an
   exporter sizes every arithmetic subexpression explicitly (an SV
   `W'(a + b)` cast or a slice). SystemC's `sc_uint<W>` wraps only on
   assignment, so intermediate results are cast the same way.
3. **Signedness and shifts.** Signedness belongs to the type. siox promotes
   `signed` + `unsigned` to a signed format that holds both ([language §3.17](language.md)), which
   `numeric_std` and Chisel reject and Verilog/SystemVerilog compute *unsigned*:
   one unsigned operand makes the whole expression unsigned. An exporter emits
   the extension and the sign explicitly (`$signed({1'b0, u})`, `asSInt`,
   `signed(resize(u, n))`). `>>` on `signed` is arithmetic, as VHDL
   `shift_right` and Chisel; Verilog/SystemVerilog need `>>>` on a signed
   operand.
4. **Comparisons with metavalues.** siox follows `numeric_std`: `==`, `<`,
   `<=`, `>`, `>=` with an unknown operand are false and `!=` is true (checked
   against `nvc`, `siox-tests/xz_compare_test.siox`). Verilog/SystemVerilog
   answer `x`, which an `if` treats as false, so `!=` takes the other branch.
   SystemC's `sc_lv` compares symbols exactly (`"0X" == "0X"` is true). An
   exporter to 4-state code writes each relation `r` as `(r) === 1'b1` and
   `a != b` as `!((a == b) === 1'b1)`. 2-state targets have no unknowns. Bit
   patterns (`Match`, `'-'` don't-care) are SystemVerilog's `==?` and VHDL's
   `?=`/`std_match`.
5. **Integers.** The kernel `integer` is 64-bit signed at run time. VHDL
   guarantees 32 bits before VHDL-2019, Verilog `integer` and SystemVerilog
   `int` are 32-bit, and Chisel has no hardware integer. At a port an
   `integer` is a 64-bit signed vector (SV `longint`, VHDL `signed(63 downto
   0)`); a ranged `integer<lo..hi>` that fits 32 bits may map to VHDL
   `integer range lo to hi`.
6. **Initial values.** A siox signal starts at its type's default ([language §3.29](language.md)): `Bit`
   `'0'`, `Logic` `'U'`, an `unsigned` or `signed` all `'U'`, `integer` 0 and
   an enum its first variant. VHDL agrees except for `integer`, which starts
   at its lowest value; Verilog
   and 4-state SystemVerilog variables start `x`, 2-state ones `0`; SystemC
   `sc_logic` starts `'X'`. The values are a simulation power-on state. A
   co-simulated or exported design that must agree at time zero resets
   explicitly.
7. **Drivers.** Two drivers of an unresolved siox type (`Bit`, a struct
   without `Resolve`) are a compile error, as VHDL's unresolved types,
   SystemVerilog variables under `always_ff`/`always_comb`, and SystemC's
   default single-writer `sc_signal`. `Logic` resolves through
   `std_logic_1164`'s table, as VHDL `std_logic`, Verilog `wire`/`tri` and
   SystemC `sc_signal_resolved`. Chisel's last-connect rule (a later `:=`
   wins, at module level too) has no siox counterpart: in siox only a
   process's sequential statements override each other, and two
   impl-body statements are two drivers.
8. **Composite ports.** A struct port is a VHDL record and a SystemVerilog
   packed struct. A view ([language §3.19](language.md)) is a VHDL-2019 mode view, a SystemVerilog
   `interface` with one `modport` per view, and a Chisel `Bundle` with
   `Flipped` leaves; an array of views is an array of those. Verilog-2001 and
   SystemC have no directional bundles, so the port flattens to one scalar
   port per leaf, joined with `_` in declaration order (`bus.awvalid` →
   `bus_awvalid`, `down[2].awvalid` → `down_2_awvalid`); an exporter reports a
   flattened name that collides with another port. Tool support for VHDL-2019
   views is still thin, so a VHDL exporter may fall back to records split by
   direction.
9. **Fixed and float.** `ufixed<W, F>`/`sfixed<W, F>` and `float<W, M>` are
   VHDL-2008 `fixed_pkg`/`float_pkg` formats, ranges included (`ufixed<8, 4>`
   is `3 downto -4`). SystemC's `sc_fixed<wl, iwl>` takes the integer width:
   `iwl = W - F`. Verilog, SystemVerilog and Chisel have no fixed or float
   types, so these cross as plain vectors whose binary point the interface
   documents. Rounding and overflow styles ([std.md](std.md), `std::fixed`) are written out,
   never left to the other side's defaults.
10. **Time.** siox resolves time in femtoseconds, as VHDL's default. Verilog and
    SystemVerilog modules carry their own `timescale`/`timeprecision`, SystemC
    its `sc_time` resolution (1 ps by default): a bridge converts at the
    boundary and rejects a delay the coarser side cannot represent.
11. **Names.** siox identifiers are case-sensitive, like Verilog, SystemVerilog,
    SystemC and Chisel; VHDL's are not, so `Data` and `data` collide there. An
    identifier that is a keyword of the target (`next`, `range`, `type`,
    `select`, `wait`, `signal`, `buffer` in VHDL; `reg`, `wire`, `input`,
    `output`, `logic`, `bit` in Verilog/SystemVerilog) is escaped (VHDL
    `\next\`, Verilog `\reg `), never renamed silently.
12. **Simulation-only constructs.** `Char`, strings, file I/O, `print!`,
    testbench `await`, and hardware loops with non-constant bounds (W-P019)
    have no synthesizable counterpart in any of these languages. They stay on
    the siox side of a co-simulation boundary, and an exporter rejects them
    with the construct's span.

### Working with nvc

nvc is the reference simulator for siox's logic semantics, and the free
simulator most likely to sit on the other side of a boundary. This records
what nvc 1.23 offers (from its source, `src/elab.c`, `src/vhpi/`,
`src/jit/jit-ffi.c` and `lib/nvc/verilog*.vhd`) and how siox can use it.

nvc is GPL-3 and has no embedding API, so it is never linked into `sioxc` or
the siox runtime. Every arrangement below keeps nvc a separate program: siox
either runs as a VHPI plugin that nvc loads (as cocotb does) or produces VHDL
that nvc compiles. Mapping tables are taken from IEEE 1164 and 1364, not from
nvc's code. Both simulators count time in 64-bit femtoseconds (nvc signed,
siox unsigned) and share VHDL's delta-cycle model, so the two can step in
lock-step without translating time.

**nvc's own Verilog boundary.** For a VHDL instance of a Verilog module,
nvc's elaborator inserts conversion functions from its `NVC.VERILOG` package
into the port map, which is the arrangement rule 1 describes. It differs from
rule 1 in two places, and siox keeps its own choice in both:

| | nvc | siox (rule 1) |
|---|---|---|
| Verilog `x` enters as | `'U'` | `'X'`: `'U'` means never assigned, which `x` cannot say |
| `pull0`/`pull1` enter as | `'0'`/`'1'` (only weak, medium and small become `'L'`/`'H'`) | `'L'`/`'H'`, so a `pullup` resolves against a siox driver |

The outward direction agrees (`'U'`/`'X'`/`'W'`/`'-'`→`x`, `'L'`/`'H'`→weak
`0`/`1`). nvc accepts only `input` and `output` across the language boundary
and rejects `inout`, so it is no reference for rule 1's `inout` case.

**What nvc's VHPI supports.** Value-change, end-of-processes, next-time-step
and end-of-elaboration callbacks, object-model iteration over ports and
generics, and `vhpi_put_value` with force, deposit and their propagating
forms. Not supported: foreign architectures (`vhpi_register_foreignf` accepts
only `vhpiFuncF`/`vhpiProcF`) and `vhpi_schedule_transaction` (missing), so a
plugin cannot add a driver to a VHDL signal.

The integrations, cheapest first:

1. **Importing VHDL interfaces.** A VHPI plugin walks the elaborated design's
   ports and generics at end of elaboration and prints the matching
   `extern entity` declarations. siox gets VHDL interfaces without a VHDL
   parser and without reading nvc's private library format. The VHDL top must
   elaborate on its own, so its generics need defaults or `-g` values.
2. **Co-simulation: siox inside nvc.** `nvc --load=libsiox_vhpi.so` runs the
   siox runtime beside nvc's. Because nvc has no foreign architectures, a
   siox entity appears in VHDL as an empty shell entity with its ports; the
   plugin watches the shell's inputs, runs siox's delta cycles, and deposits
   its outputs with propagation. Deposits are not drivers, so an `inout`
   cannot resolve across this boundary, and siox outputs arrive one delta
   cycle after the inputs that caused them, which is invisible to clocked
   interfaces.
3. **Exporting siox to VHDL.** The boundary rules above are what an exporter
   must preserve. It is the largest piece, and the one that lets any siox
   design run in nvc and turns today's hand-checked nvc comparisons (the
   logic tables, the X/Z corpus tests) into an automatic differential test.
4. **VHPI in the siox runtime.** Written: a simulator of a Siox entity loads
   the library with which cocotb drives nvc, unchanged. See
   [Driving a design with cocotb](#driving-a-design-with-cocotb).

nvc can also call C from VHDL (`VHPIDIRECT`, GHDL's convention: integer, enum
and real scalars and arrays, no signal parameters). siox functions could be
called that way once siox can export a C symbol, which it cannot today
(`extern "C"` only imports); there is no plan for it.

### Driving a design with cocotb

`sioxc counter.siox --emit sim --top Counter -o counter.sim` builds a
simulator of one entity, without a `#[test]`. A tool drives it through VPI, the
C interface of Verilog simulators, or VHPI, that of VHDL simulators:

```sh
./counter.sim --vpi LIB [-o waves.fst] [--stop-delta N] [+NAME[=VALUE]]
./counter.sim --vhpi LIB ...
```

How it works inside, and every difference from nvc and Icarus, is in
[co-simulation.md](co-simulation.md).

The run lasts until the tool ends it or waits for nothing more. It exits with
0, with 1 when the design failed (an `assert!`, a value out of its range), and
with 2 when it could not start.

For cocotb 2, `scripts/cocotb_siox.py` in the compiler's repository has a
runner. It takes the compiler from `SIOXC` or from `PATH`, and the standard
library from `SIOX_STD` if that is set:

```python
from cocotb_siox import Siox

runner = Siox()
runner.build(sources=["counter.siox"], hdl_toplevel="Counter")
runner.test(hdl_toplevel="Counter", test_module="test_counter", waves=True)
```

The parameters of a generic entity are `parameters={"WIDTH": 8}` of `build`; on the
command line they are in `--top "Counter<WIDTH = 8>"`.

The tests are ordinary cocotb tests. With `hdl_toplevel_lang="vhdl"` in
`runner.test` they go [through VHPI](#as-a-design-of-vhdl). Through VPI a tool
sees the design so:

| Siox | VPI | cocotb |
|---|---|---|
| instance, struct, tuple | module, generate scope | `HierarchyObject` |
| array of structs | scopes `name[0]`, `name[1]` | `HierarchyArrayObject` |
| `Logic`, `Bit`, `Bool` | `reg` | `LogicObject` |
| `[Logic; N]`, `unsigned<N>`, `signed<N>` | `reg [N-1:0]`, with the range as declared | `PackedObject` |
| `integer` | `reg signed [63:0]` | `PackedObject` |
| `integer<A..B>` that fits in 32 bits | `integer` | `IntegerObject` |
| enum | enumeration, by its number | `EnumObject` |
| `real` | `real` | `RealObject` |
| another array | array | `ArrayObject` |

`Logic` follows rule 1: `U`, `X`, `W` and `-` are read as `x`, `L` as `0` and
`H` as `1`. A write has the four values of Verilog; `x` and `z` are `0` for a
type that has neither. A write of a value that the type does not have ends
the run as failed, with a message, as an assignment out of range does. The tool
can ask for the error too; cocotb does not, and would go on.

The order within a time step is that of Icarus Verilog. `RisingEdge` returns
before the registers of that edge have changed, `ReadWrite` when the present time has
settled, and `ReadOnly` when nothing can change any more. After a `Release` a
register has what the design last assigned to it, as in VHDL; in Verilog a `reg`
keeps the forced value. A signal that a connection computes can be written, but
not forced; a `Force` on it ends the run too.

A block that has a port with a view, or parameters, cannot be the top; put it in
an entity that instantiates it.

#### As a design of VHDL

```python
runner.test(hdl_toplevel="Counter", hdl_toplevel_lang="vhdl", test_module="test_counter")
```

Through VHPI the tool sees what it sees in the same design in VHDL:

| Siox | VHPI | cocotb |
|---|---|---|
| instance | component instance | `HierarchyObject` |
| struct, tuple | record | `HierarchyObject` |
| `Logic`, `Bit` | `std_logic`, `bit` | `LogicObject` |
| `Bool` | `boolean` | `IntegerObject` |
| `[Logic; N]`, `unsigned<N>`, `signed<N>` | a vector, with the range as declared | `LogicArrayObject` |
| `integer`, `integer<A..B>` | `integer` | `IntegerObject` |
| enum | enumeration, by its position | `EnumObject` |
| `real` | `real` | `RealObject` |
| another array | array | `ArrayObject` |

- `Logic` has all nine values.
- The delta cycles are those of VHDL, and callbacks come in the order of nvc. A
  write is what a process would assign: the design and the test see it from the
  next delta cycle on.
- Names keep their case, so `d` and `D` are two signals, as in Siox.
- `integer` has 64 bits in Siox and 32 in VHPI. A C tool can ask for all 64
  (`vhpiLongIntVal`); cocotb reads only what fits in 32.
- A write out of range, and a `Force` on what a connection computes, end the run
  as failed, as through VPI. nvc writes a value out of range.

## File I/O

Testbenches can read fixtures from disk with `read<T>` and `exists` (in
`std::fs`). Paths resolve **relative to the source file**, so a test
and its data travel together:

```siox
let rom: [unsigned<16>; 256] = read<unsigned<16>>("rom.bin");
let raw: integer = read<integer>("word.bin");
let banner: String = read<String>("banner.txt");
```

In a native `--test` binary these reads happen when the generated executable
runs. `read<String>` decodes UTF-8. `read<integer>` reads raw little-endian
binary, and `read<T>` for a packed numeric type applies the ordinary
`T(integer)` construction to each value. Each numeric value consumes
`ceil(T::length / 8)` bytes. A fixed target keeps its declared length (short
files zero-fill; long files fail; `read<[Char; N]>` is fixed text), while a
`String` owns a dynamic Unicode code-point buffer. Missing files, invalid UTF-8, and capacity
failures fail the test with the operation and path. Hardware/top initializers
remain different by design: the same call is a compile-time ROM image baked
into the object.

A testbench path need not be a literal. Any text works: a `String` or `[Char; N]`
local, an element of an array of text, or text read from another fixture. It is
resolved against the source file's directory when the test runs, exactly as a
literal is when the test is compiled:

```siox
let names: [[Char; 8]; 2] = ["word.bin", "wore.bin"];
let total: integer = 0;
for fixture in names { total = total + read<integer>(fixture); }
let listed: String = read<String>("list.txt");   // holds another fixture's name
let value: integer = read<integer>(listed);
```

A hardware/top read happens at compile time, so its path stays a literal.

A testbench can also read a file of unknown length into a **runtime-sized
array**, `[T]`, for `integer` or a packed numeric of any width:

```siox
let samples: [unsigned<16>] = read<[unsigned<16>]>("stimulus.bin");
for sample in samples { din = sample; await 10ns; }
assert!(samples::length > 0, "stimulus present");
```

Each element consumes `ceil(T::length / 8)` bytes, little-endian. A trailing
partial element fails the test, as does an index past `'length`. Elements are
written in place (`samples[i] = v`, `sx_runtime_array_store`). Assigning the
array copies it (`sx_runtime_array_copy`), while a `[T]` parameter writes
through to the caller's array as any parameter does. `samples.push(v)` appends
(`sx_runtime_array_push`, doubling its allocation); an unset `[T]` is the empty
array, handle zero. A character enum element (`Logic`, `Bit`) comes from text
(`sx_runtime_read_symbols`): the runtime stores each symbol's position in the
enum's symbol list, and the compiler maps positions to the enum's values. It
lives in the runtime's
string table, so a `String` and a `[T]` are the same kind of handle.

## Editor support (`siox-lsp`)

The separate [`siox-lsp`](https://github.com/Siox-lang/siox-lsp) repository
speaks LSP over stdin/stdout and references the compiler core through Cargo Git:

```bash
git clone git@github.com:Siox-lang/siox-lsp.git
cargo build --manifest-path siox-lsp/Cargo.toml
siox-lsp/target/debug/siox-lsp --stdio --std /path/to/sioxc/std
```

Point your editor at that command for the `siox` language; `--std <dir>` locates
the standard library (default `./std`). It provides:

- Live lexer / parser / name-resolution / type-check diagnostics.
- Definition and type-definition navigation, references, highlights, safe rename.
- Hover, contextual completion, signature help, parameter hints.
- Semantic tokens, document/workspace symbols, folding and selection ranges.
- Quick fixes (suggested names, removable unused imports) and std import links.
- Canonical whole-document formatting for comment-free source.

**Limitations:** formatting returns no edit when comments are present (the
canonical printer does not yet retain comment trivia, so it declines rather than
delete them); cross-file user-module analysis follows the compiler's current
single-entry-file limitation (std modules load transitively).

### Compiler embedding API

Editors and future project tools should compile through `siox::compiler`, not
call the individual passes themselves. A frontend-only consumer can avoid the
LLVM dependency:

```toml
[dependencies]
siox = { git = "https://github.com/Siox-lang/sioxc", default-features = false }
```

Then compile a disk file or an unsaved editor buffer through the same request
boundary:

```rust
use siox::compiler::{CompileRequest, Compiler, Emit, SourceInput};

let compiler = Compiler::new("/path/to/sioxc/std");
let request = CompileRequest::new(
    SourceInput::memory("/workspace/design.siox", current_editor_text),
    Emit::Metadata,
);
let compilation = compiler.compile(request);

for diagnostic in compilation.diagnostics() {
    // Map diagnostic.primary through compilation.sources into an LSP range.
}
```

`SourceInput::Path` reads a disk file; `SourceInput::Memory` preserves the
document path while using unsaved text. A `Compilation` retains the source map,
entry tokens and modules, and each completed `Resolved`, `Typed`, `Hierarchy`,
and `Design` product. Language errors are structured diagnostics and do not
discard earlier products. Host failures such as an unreadable file, ambiguous
top selection, invalid codegen IR, or unavailable backend are represented by
`CompileFailure`. The API writes no terminal output and never executes an
artifact, so a host remains responsible for presentation, caching, process
execution, and project discovery.

`Compilation::macro_expansions` lists every macro call the compilation
expanded, in expansion order, for editor views that tell generated code from
handwritten source. Each `MacroExpansion` names the macro (`demo::twice`), the
span of the invoked form's declaration, the span of the whole `name!(..)` call,
and the expansion as source text, before any macro call it contains is itself
expanded. A call written inside a macro body is expanded too: its `parent` is
the index of the expansion it came from, and `depth` counts the expansions
around it (0 for a call in handwritten source), so a view can walk a nested
expansion back to the call the user wrote. An argument a body substitutes twice
is expanded once per copy.

Explicit dependency source modules use the same API, without copying a die's
sources next to the entry file:

```rust
use siox::compiler::ModuleSource;

let request = CompileRequest::new(
    SourceInput::path("/workspace/app.siox"),
    Emit::Metadata,
).with_module_sources([
    ModuleSource::new("vendor::fifo", SourceInput::path("/dies/fifo/src/fifo.siox")),
    ModuleSource::new(
        "vendor::helpers",
        SourceInput::memory("/dies/helpers/src/helpers.siox", unsaved_helper_text),
    ),
]);
```

The CLI equivalent is repeatable `--module NAME=PATH`. Names are complete module
paths matching their source declarations, except for a renamed dependency
(below). The caller can
locate every transitive module explicitly; otherwise the existing entry-relative
lookup remains available. Explicit inputs are authoritative and retain their
original paths for diagnostics and compile-time reads. Import discovery and
fully qualified references load only referenced modules, including the custom
operator declarations needed before parsing expressions. Duplicate names/source
aliases, invalid identifiers and `core`/`std` overrides are host input failures;
an unreadable explicit source does not silently fall back to a local file.

An explicit module is a **library root**: a module under it is found beside its
file, as rustc reads a crate root's submodules beside `lib.rs` and as `std` is
laid out. With `--module fifo=/dies/fifo/src/lib.siox`, `fifo::sync` loads from
`/dies/fifo/src/sync.siox` when that file exists (the longest explicit prefix
wins; otherwise the entry-relative lookup applies). Wafer passes each transitive
library dependency this way, under the name its dependent gives it.

A **renamed dependency** is Cargo's `serial = { package = "my-uart" }`: a
one-segment `--module serial=PATH` may name a library whose root declares
`module my_uart`. The library tree is mounted under the alias: its `module`
lines, `use` paths and qualified paths starting at its own name are read as
`serial`, so the library still names itself, its `--module-cfg` options apply,
and the dependent sees only `serial`. One source under two names is still a
host input failure. The mount is a textual rewrite of path roots, so a
diagnostic inside a renamed dependency quotes the alias.

A dependency's lints are reported by its own compilation only: warnings whose
primary span lies in an explicit module tree are dropped in a dependent (errors
are kept), as rustc never reports an upstream crate's lints, so `-D warnings`
on a dependent does not fail on a dependency's warning.

Wafer, the separate Cargo-like tool, owns packages called **dies**, manifest
discovery, version selection, fetching and execution. `sioxc` receives explicit
inputs and remains configuration-file independent. `--module` supplies a library
as source. Wafer compiles each dependency once instead, as below.

### Compiled libraries

A library can be compiled once and used by many builds, as rustc does with
`.rmeta` files:

```bash
sioxc base.siox --emit metadata -o deps/base.smeta
sioxc fifo.siox --emit metadata -o deps/fifo.smeta --extern base=deps/base.smeta
sioxc app.siox --test -o app --extern fifo=deps/fifo.smeta -L dependency=deps
```

- `--emit metadata` with an output path writes the checked library: its
  declarations, bodies, macros and source text (for messages). It holds no machine
  code and hides nothing.
- `--extern NAME=PATH` (`CompileRequest::with_libraries`) builds with one. The
  library's source is not read. `NAME` is the name of its root module, or one
  segment that the program calls it by, as with a renamed dependency above.
- `-L dependency=DIR` says where the libraries of a library are. They are found by
  identity and content, not by file name, and only the library that was compiled
  with one may use it: a program that uses it as well gives its own `--extern`.
- `--crate-name NAME` and `-C metadata=TEXT` name a library, so that two versions
  of one are told apart. The name is the root module's by default. If it is another
  one, the root module is called that too, whatever the file declares
  (`CompileRequest::with_root_name`). Two versions of a library need different crate
  names to be in one program. Programs still use the names they give with `--extern`;
  an error about a name that a library does not have can show the crate name.
- `--emit object,metadata` writes the library beside the object, in one run: `lib.o`
  and `lib.smeta`.

A program with a module of its own that has the name of a library uses its own module.

The result is that of a build from source: output, waveforms and messages. A
library's lints and tests are its own compilation's, as with `--module`. A file is
refused, with the reason, if it is damaged, was written by another build of `sioxc`
or for another target, or if a library it was compiled with has changed since.
`--dep-info` lists the library files that were read, not their sources.

A library compiled with the source of another (`--module`) holds that one too. A build
has one copy of a module: giving it as source as well, or using two libraries that
both hold it, is refused; compile the shared one as a library that both use. The file
that hardware is initialized with (`let rom: T = read<T>("rom.bin");`) is not in the
library: each build that uses the entity reads it, beside the library's source. See [the compiled libraries
proposal](https://github.com/Siox-lang/sioxc/blob/main/docs/proposals/compiled-libraries.md)
for the design and the next steps.

`core` and `std` need no option. The first build that needs them stores them, as
checked, in the user's cache directory, and later builds read them:
`$XDG_CACHE_HOME/siox` or `~/.cache/siox`, on Windows `%LOCALAPPDATA%\siox`.
`SIOX_CACHE_DIR` sets another directory, and an empty value turns this off. A stored
file belongs to one build of `sioxc` and one text of `std`; another one is made when
either changes, and the ones used longest ago are removed. Deleting the directory is
always safe. A program that embeds the compiler stores nothing unless it calls
`Compiler::with_std_cache`.

This follows the separation documented in [rustc's dependency flags](https://doc.rust-lang.org/rustc/command-line-arguments.html#--extern-specify-where-an-external-library-is-located),
not its compiled-crate format. Within the compiler, early import/operator
discovery precedes full AST name resolution, comparable to rustc's
[early and late resolution](https://rustc-dev-guide.rust-lang.org/name-resolution.html).
Siox retains its existing scopes, visibility checks and pipeline; no package
resolver is added to the language resolver.

Package tools query `Emit::TestPlan` (CLI `--emit test-plan`) for canonical
test identities without native code generation. Its text artifact contains one
qualified test name per line; a testless library returns an empty successful
plan. `Compilation::test_plan` retains the corresponding entity identities,
roots and spans for embedding callers.

`CompileRequest::with_test_sources` (repeatable CLI `--test-source PATH`)
restricts planning or native test compilation to tests owned by the selected
source modules. Ownership follows the module's source identity, including
expanded declarations, rather than package-name guesses or attribute scraping.
Unselected dependency tests are not harness roots; dependency source still
undergoes normal analysis. Without a selection, tests inside explicit
(`--module`) module trees are not roots either — as Cargo never runs a
dependency's tests in a dependent's harness — while the entry's own tests
and those of entry-relative modules are. Selection is rejected for non-test artifacts. A
crate without tests builds a harness that runs none (`running 0 tests`), as
rustc's `--test` does, since a package tool tests every target.

### Conditional compilation

`#[cfg(predicate)]` and `cfg!(predicate)` follow rustc (see
[language §3.5b](language.md#35b-conditional-compilation)). Options come from the
host facts that `--print cfg` lists plus repeatable `--cfg SPEC`
(`CompileRequest::with_cfg`), written as rustc takes them: `name` or
`name="value"`. `--print cfg` includes the `--cfg` options. A malformed option
is a host input failure.

Each crate is compiled under its own options, as rustc compiles each crate:
`--cfg` reaches the entry's module tree only; each `--module` tree gets the host
facts plus its own `--module-cfg NAME=SPEC` options
(`ModuleSource::with_cfg`); `core`/`std` get the host facts alone. Building
tests (`--test`, `--emit test-plan`) also sets `test`, as rustc's `--test` sets
`cfg(test)`, so test-only items using dev-dependencies are written
`#[cfg(test)]`. Wafer passes a package's enabled features as
`--cfg feature="name"` and each dependency's as
`--module-cfg <lib>=feature="name"`.

`--crate-type lib` (`CompileRequest::with_library`) compiles a library: its
object holds every structural root, possibly none, so a library of functions
needs no top entity. Wafer passes it for library build units.

`--emit metadata` is a check (`wafer check`, like `cargo check`): it analyses
and elaborates without generating code. Given `--out`, a successful check
writes the [compiled library](#compiled-libraries) there (`.smeta`), as rustc
writes `.rmeta`; a plain check writes nothing and a failed one writes no file.
`--print file-names --emit metadata` reports its name.

With `--error-format json` stderr holds only diagnostics, one JSON object per
line, each carrying `rendered` — the human form — as rustc's do. Wafer always
asks for JSON and, like Cargo with rustc, prints `rendered` (or its
`file:line:column: headline` short form), counts warnings and errors for its
summary lines, and wraps each diagnostic as a `compiler-message` for
`--message-format json`.

### Build-tool queries

Package tools such as Wafer (the separate Cargo-like tool) ask the compiler
for host facts and input sets instead of guessing them, in the style of
rustc's `-vV`, `--print` and `--emit dep-info`:

```bash
sioxc -vV                                # version; host triple and LLVM version
sioxc --print target-triple,cfg          # native target; one cfg fact per line
sioxc --print linker,linker-env          # link driver path; names of env vars it reads
sioxc design.siox --test --print file-names   # default artifact filename (file need not exist)
sioxc lib.siox --emit metadata --print file-names   # the compiled library's name (`lib.smeta`)
sioxc design.siox --test -o t --dep-info t.d  # build and write a Make dependency rule
```

`--print` is read-only: it reads no source and writes no artifact, and a
failing query prints nothing partial. `linker-env` lists variable *names*
only, never their values. `--dep-info` writes one Make rule, atomically and
only after a successful compile, listing every source file the compilation
loaded (entry, imported modules and std) and every compiled library, plus, for `--test`, every file the
native linker actually read, including `--link` objects. Paths are absolute;
characters Make cannot represent are rejected rather than altered.

`Emit::Metadata`, `TestPlan`, `Source`, `Tokens`, `Ast`, `Tree`, and `Ir` work in the
frontend-only build. `Emit::LlvmIr`, `Object`, and `TestExecutable` return a
backend-unavailable `CompileFailure` unless the `llvm` feature is enabled.
File artifacts require an output path when the host wants to control their
location; `CompileRequest::with_output` sets it. The compiler writes the
artifact but still never launches it.

`Emit::Source` returns comment-preserving, whitespace-formatted entry source
as `Artifact::Text`. Retained lexer spans anchor the original token text;
comments, literals, macro tokens and trailing commas are not rewritten or
discarded. Formatting is idempotent. This is separate from expanded AST
pretty-printing, and does not by itself change the LSP's comment-free-only
formatting policy described above.

`CompileRequest::with_lint_levels` takes the same levels as `sioxc -A/-W/-D/-F`,
in order (`vec![(Level::Deny, "warnings".into())]` is `-D warnings`). Lint
levels are applied as the diagnostics are produced: an allowed lint never
appears in `compilation.diagnostics()`, and a denied one arrives as an error.
Each diagnostic now also carries `notes` (rendered as `= note:` lines), which
is where a lint says what set its level.
