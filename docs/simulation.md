# Simulation

How siox runs a design: the delta-cycle model, native execution, simulation
time, and waveform output. For the language semantics these implement see
[language.md](language.md); for the compiler pipeline that produces the IR a
simulation consumes, [architecture.md](architecture.md).

## The model: delta-cycle, event-driven

A source `name: process { ... }` is one concurrent driver context; its body is
ordered, and its optional label is retained for IR/runtime diagnostics. Bare
continuous assignments outside a process each form a concurrent context. The
normalized design then lowers (in `ir`) to two scheduler forms, kept strictly
apart:

- **Combinational `Driver`s** — a continuous assignment (`count = value;`), a
  wire that always equals its expression.
- **Sequential `EventBlock`s** — an event-controlled statement inside a
  process (`update: process { if clk.rising() { … } }`), updated only on the
  trigger, with next-state semantics.

A **settle** evaluates one delta cycle over the signal state (`cur`, `old`, and
per-signal `event` flags):

1. Evaluate combinational drivers to a **fixpoint** (re-run until nothing
   changes).
2. Snapshot the settled values and mark `event[i]` where a value is not
   what the last settle left.
3. Fire event blocks—each computes its next state from the **pre-commit**
   values (so `x::old` and same-cycle reads see the value before the edge).
4. Commit next-state writes; a signal that changes keeps in `old` the value
   it had (it stays until the next change, as VHDL's `'last_value`). Start
   another delta if the commit or a derived connection changed anything.

**A design that never settles fails.** `q = en and not q;` changes in every
delta cycle, so time could never advance. After 10000 delta cycles without
time moving, NVC's default, the test fails and names the signals that still
change and where they are declared. `--stop-delta=N` on the test executable
sets another limit, and `0` removes it.

**A port adds no delta.** A port connected to a whole signal of the same type
is that signal, at every level of nesting, as in a VHDL port map; a waveform
declares it as an alias. A clock that passes several ports therefore reaches
a register in the same delta cycle as one that passes none. A connection to
an element or a slice, with a conversion, or to a port whose range must be
checked is still a copy, one delta later.

This is exact simulation: the value, the delta-cycle order, and every observed
event are the semantic contract. Nothing about *how* a value is stored may
change what is observed.

## Native execution

The `ir` layer emits the simulation model and the **LLVM backend** (`siox::llvm`)
compiles it ahead of time to native machine code. `sioxc <file>` emits the
sole structural root as an object; `--top` selects one when several independent
roots exist. `sioxc --test` emits the test processes into that object and links
it with the fixed scheduler, command-line, and waveform runtime. The compiler
stops after producing the executable; running and filtering it are separate
operations.

Signal values cross the runtime ABI in low-word-first 64-bit words, so values
such as `unsigned<128>` retain their per-type width. LLVM is the permanent
backend, so building `sioxc` needs LLVM 23.1. Emitting a native test executable
also needs Clang 23 and zlib: Clang links the LLVM design object with the fixed
runtime and FST objects that were precompiled and embedded with `sioxc`. If
those host objects could not be prepared when the compiler was built, native
test generation compiles the same pinned, design-independent runtime sources.

## Simulation time and the event wheel

The runtime has real **simulation time** (`time_fs`, femtoseconds internally;
`ns`/`ps`/… on the surface), not just delta cycles. An **event wheel** holds the
earliest pending event and advances to it:

- **Background clocks.** `clk = not clk after 5ns;` written outside a process
  registers a free-running clock with a `5ns` half-period — the canonical
  clock generator. It is VHDL's concurrent `clk <= not clk after 5 ns;`, a
  process sensitive to `clk`: the statement runs at time zero, wherever it is
  declared, and again each time `clk` changes. Multiple clocks interleave on
  the one wheel with real timestamps. Alone in a process the same
  statement is the same clock: a process of a test without `await` follows
  what it reads, as VHDL's `process (all)`. In a process that waits it is one
  delayed write, made once.
- **Delayed assignments.** The Process runtime recognizes the concurrent
  self-toggle above as a free-running clock and executes one-shot writes to
  static targets with exact-width captured values. One-shot writes use VHDL's
  default inertial rule: the rejection limit is the assignment delay, a later
  assignment edits the same driver/scalar-subelement projected waveform, and
  distinct drivers remain isolated. Transactions at or after the replacement
  time are removed; within the rejection window, the contiguous suffix equal
  to the replacement value is retained. Composite and overlapping whole/slice
  targets are edited per physical scalar subelement. Explicit `transport` and
  custom `reject` syntax are not part of Phase 1.
  A plain write (`x = 7;`) of a signal by a process of a test that also writes
  it with a delay is a write `after 0fs` on the same projected waveform, as
  `x <= 7;` is in VHDL: it deletes that process's pending delayed writes of
  `x`, and a delayed write of another value after it in the same delta cycle
  replaces it by the inertial rule. So `rst = '1'; rst = '0' after 12ns;` with
  no wait between gives no pulse; `rst = '1'; await 0fs; rst = '0' after 12ns;`
  does. A computed delay that is negative fails the test at the assignment.
- **`await`** is the single timing primitive in a testbench, in three forms:

  ```siox
  await 10ns;          // advance simulation time
  await clk.rising();  // wait for an edge   (also .falling(), 'event)
  await count == 7;    // wait until a condition holds
  await done == '1' for 8us;   // ... or until 8 µs have passed
  ```

  Each yields to the scheduler until its trigger fires, and may appear inside
  `for`/`if`. (`wait`/`tick` were removed — both now error and point at
  `await`.) The fixed runtime executes all three forms directly: Process IR
  separates timed suspension from a normalized trigger CFG. A condition,
  like an edge, suspends before its first check, as VHDL's `wait until`: one
  that holds already is waited for until something it reads changes and it
  holds then (`await n == 5;` with `n` already 5 waits for a change of `n`;
  with `for <time>` it ends at the timeout). False triggers wake and re-evaluate after committed state changes;
  on a true trigger the following statement runs in the same delta cycle, as
  after VHDL's `wait until`: the process reads what the processes woken with
  it read, so a register clocked by the edge it waited for still holds its
  value from before that edge, and what the process writes next is sampled
  at the edge after. An edge or condition may take a timeout, `for <time>`:
  the first suspension also arms a timer (a resume event at the timeout
  block); a met trigger disarms it, so a timer never resumes a process that
  has moved on. A timer that comes due in the same
  time step as a waking change (only a zero timeout can) ends the wait as
  timed out. A future external-simulator adapter may own time through the
  same scheduler ABI.

## A test is a VHDL testbench

The processes of a `#[test]` entity run as the processes of a VHDL testbench
do, and the scheduler treats them as it treats the hardware's. Each rule
below is checked against NVC (`tests/mirror/tests_as_vhdl.vhd` in the
compiler holds the same testbenches in VHDL).

- **They start with the hardware.** Every process, of the design and of the
  test, runs in the first delta cycle of time zero. At the first statement of
  a test an output of the design still holds what it starts with; what the
  design computes from the declared values arrives a delta cycle later. A
  test waits before it reads the design: `await 1ns;`, as `wait for 1 ns;`.
- **What the test declares is a signal.** A `let` of the test, outside its
  processes, is a signal, also where one process alone uses it. What a process writes
  to it takes effect a delta cycle later, once the process waits: until then
  the design does not see it, the other processes running at that time read
  the old value, and so does the writer (`x = 5;` then `x` still reads the
  old value, as after `x <= 5;`). Two writes without a wait between them are
  one, the last: `p = '1'; p = '0';` is no pulse, `p = '1'; await 1ns; p =
  '0';` is one. The order in which the processes of a delta cycle run
  therefore changes nothing.
- **What a process declares is its variable.** A `let` inside a process and a
  `static let` are variables: a write is read at once, as a VHDL variable's.

  ```siox
  let s: integer = 0;                 // signal s : integer := 0;
  process {
      let v: integer = 0;             // variable v : integer := 0;
      s = s + 1; v = v + 1;
      print!("{} {}", s, v);          // 0 1
      await 0ns;                      // wait for 0 ns;
      print!("{} {}", s, v);          // 1 1
  }
  ```

  A count or a sum that is read back at once is therefore declared inside the
  process. A test without a process, whose statements run in order, waits
  between a write and a read of it.
- **A list or a text is a variable wherever it stands.** A `Vec` or `String`
  of the test changes in place, and every process sees each `push` at once.
  VHDL has no signal of a type that grows; its testbenches use a shared
  variable.
- **The value a declaration gives is the value it starts with**, seen at
  once and no event, wherever the declaration stands.
- **A wait for a time** that ends where a clock edge or another update is due
  runs in the first delta cycle of that time, beside the processes that
  update wakes: it sees the clock changed, and a register clocked by that
  edge still holding its value from before it. A test reads a registered
  value away from the edge.
- **A wait for an edge or a condition** goes on in the delta cycle that met
  it (see `await` above).
- **The result of an entity method** called from a test is read once the
  design has settled at that time: the call waits for it. This has no
  statement in VHDL; it is the wait a testbench would write there.

Native time is an unsigned 64-bit femtosecond count. A `time` holds the first
half of it, up to 9223372036854775807fs. A literal written directly as the delay of
`await` or `after` may use all of it (`await 10000s;`); any other longer literal is
a build error, and `now()` stops the test once the time is past what a `time` holds. Runtime additions
saturate at `18446744073709551615fs` instead of wrapping to time zero; the
event-wheel sentinel and multi-test waveform timestamps use the same rule.

## X/Z propagation through vectors

Scalar and vector logic follow IEEE 1076-2019 `std_logic_1164` and
`numeric_std`; the tables live in `std/logic.siox` and `std/bits.siox`, not in
the compiler. `Logic` is the nine-value `std_ulogic` domain (`'U'`, `'X'`,
`'0'`, `'1'`, `'Z'`, `'W'`, `'L'`, `'H'`, `'-'`).

An array-derived Logic family such as `unsigned<N>` is carried in two planes:

```mermaid
flowchart LR
    SRC["Logic vector"] --> VALUE["value plane<br/>1 bit / element"]
    SRC --> DISC["discriminant companion<br/>4 bits / element"]
    VALUE --> OP["operators / storage / ports"]
    DISC --> OP
    OP --> READ["scalar reconstruction / waveforms"]
```

The value plane keeps ordinary numeric work efficient; a companion signal
stores each element's full discriminant and is created **only where metavalues
occur**, so a design that never uses them pays nothing. Companions are
arbitrary-width low-word-first values, so they do not stop at one ABI word.
Indexing an element reconstructs the full scalar `Logic`, and copies, ports,
muxes and driver literals propagate both planes. Every write to a value that
has a companion produces a source-ordered companion write as well; a clean
override writes zero to that plane instead of leaving an earlier metavalue
behind. Temporal reads also stay paired (`v::old` reads `v$meta::old`), including
clocked next-state updates.

The meaning of those planes comes from `std::logic::LogicEncoding`, not enum
positions. At elaboration, `to_bool` supplies each variant's numeric bit,
`is_binary` identifies the two values that need no companion entry,
`is_high_impedance` supplies waveform rendering, and VHDL-style `to_x01`
classifies definite versus unknown numeric inputs. The resulting maps live in
`Design::logic_encodings`. `ULogic` consequently follows VHDL declaration
order (`U, X, 0, 1, Z, W, L, H, -`) while retaining an explicitly declared,
stable packed ABI; reordering declarations cannot alter simulation.

Operator behaviour follows the library: logical operators use the
`std_logic_1164` truth tables per element (including forcing cases such as
`0 and X = 0`), arithmetic with any metavalue produces an all-`X` result,
relational comparisons against a metavalue are false, and parallel drivers fold
through the resolution table. VCD and FST render binary elements as `0`/`1`,
high impedance as `z`, and unknown-like metavalues as `x`, from the same
scheduler samples.

A vector used as an index is the number `integer(v)` gives, so 0 when it holds
a metavalue, as VHDL's `mem(to_integer(addr))`. `mem[addr]` and
`mem[integer(addr)]` read and write the same word: with an `addr` of `"1X"`
both name word 0. `'L'` and `'H'` count as `'0'` and `'1'`.

The per-element logical tables are also elaborated from the ordinary std
operator bodies and retained in `Design`, so neither IR nor a simulator
backend carries a second Rust/C copy of the library truth tables. Final IR
normalization interns identical tables in `Design::lookup_tables` and replaces
the expanded packed-constant shift with `Expr::TableLookup`. LLVM consequently
emits one compact constant byte array per distinct logic table rather than a
dynamic hundreds-of-bits shift at every use.

Native lowering emits dependency-ordered combinational work in bounded,
straight-line helpers. Values already computed in a helper—state reads, direct
slices, comparisons, ordinary integer operations, selects, and casts—are
reused while they still dominate the new use. Stores invalidate the affected
signal and an external call clears observable state reads. Runtime index
diagnostics are only lowered for expressions that actually contain a checked
access, avoiding otherwise dead path-tracking logic around std-generated
selection trees.

Per-element lowering does not inline a complex operand into every table lookup.
It materializes the operand once as an internal combinational signal and reads
that leaf for each element. Consequently, nesting dirty-vector operations grows
linearly with width and expression depth instead of duplicating owned trees as
`width^depth`. These internal signals participate in normal dependency-ordered
settling but are hidden from VCD and FST output.

The scalar tables are checked exhaustively against `nvc`, and the corpus covers
storage, arithmetic poisoning, relational and logical behaviour, connections,
driver-position literals, clean combinational and clocked overrides, computed
slices, wide initialization, and metavalues crossing ABI word boundaries.

## Waveforms

Waveform output supports text
[VCD](https://en.wikipedia.org/wiki/Value_change_dump) (Value Change Dump) and
compressed FST. The generated native test executable owns the files: while
running its scheduler it writes hierarchy declarations and timestamped value
changes directly. `sioxc` does not receive samples back, and the compiler
library does not retain a trace or waveform writer.

```bash
sioxc --test counter_test.siox -o counter-tests
./counter-tests -o counter.fst
./counter-tests -o counter.vcd
./counter-tests -o counter.vcd -o counter.fst
```

The path's extension selects the format: `.vcd` (any case) writes portable
text and anything else writes compressed FST, so FST is the default without
naming it. `--output=<path>` and `-o<path>` are equivalent spellings. A
test-name filter
may appear before or after either option. VCD and FST can be emitted together
to different paths and receive the exact same scheduler-side change points.
When several tests run, their traces are placed consecutively on one monotonic
timeline. siox does not ship a viewer; the resulting file is opened in an
external waveform application.

If no tests match the filter, waveform paths are left untouched. A selected
constant-only test with no observable signals may emit an empty VCD; FST is
rejected before creating or truncating its path because libfst readers require
at least one variable. No synthetic signals are added to work around this
format constraint. Zero elapsed time is not an error when signals are present.

**How siox values appear:**

- **Buses** (`unsigned<8>`, `signed<16>`) are binary vectors.
- **Nine-value `Logic`** retains the IEEE discriminant internally. Waveforms map
  high-impedance states to `z`, unknown-like metavalues to `x`, and ordinary
  binary elements to `0`/`1`; `Bit` remains two-value.
- **Named enums** — an FSM `State`, `Bool` — dump as string variables, so
  the viewer shows `Idle`/`Run`/`Done`/`true`/`false` instead of a raw
  discriminant (the de-facto VCD string extension Surfer and GTKWave both read).
- **Struct and array signals** flatten to one trace per leaf (`p.valid`,
  `regs[2]`).
- **Instances** are nested scopes. A labelled generate adds its own scopes:
  `stages: for k in 0..2` shows `stages[0]`, `stages[1]`, … each holding that
  iteration's instances, and `tap: if …` shows one `tap` scope whichever
  branch was built. Instances from an unlabelled loop sit directly in the
  parent as `s_0`, `s_1`, ….

**Viewing:** [Surfer](https://surfer-project.org/) is a modern native/browser
viewer; [GTKWave](https://gtkwave.sourceforge.net/) is the long-standing
workhorse and provides the reference FST implementation.

**Notes:** the timescale is `1fs`, so a `10ns` period shows as `#10000000`
between edges; only signals that actually change are re-emitted, keeping traces
compact. FST is written through the pinned MIT-licensed libfst runtime embedded
in `sioxc` as precompiled host objects (with a source fallback); the resulting
test executable needs ordinary zlib but does not need GTKWave, `vcd2fst`, or a
separately installed libfst.
