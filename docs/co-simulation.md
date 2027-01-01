# Co-simulation, and the simulator interfaces

How a Siox block runs inside a VHDL or Verilog simulator, and how a tool such as cocotb
drives a Siox design. How to use both is in
[interoperability.md](interoperability.md).

Both go through the same two IEEE interfaces, in opposite directions: **VPI** (IEEE 1364 /
IEEE 1800 §36–38) of Verilog and **VHPI** (IEEE 1076-2019 §17–23) of VHDL. In a host, the
block is a plugin that calls the simulator's interface. For a tool, the Siox executable
implements the interface itself.

The [boundary rules](interoperability.md#foreign-hdls)
govern every value that crosses: rule 1 for logic values, rule 11 for names.

## The runtime in steps

The test runner, a host and a tool all drive the same calls of `runtime/process.c`:
`sx_sim_start`, `sx_sim_step` (one delta cycle; `sx_sim_publish` and `sx_sim_run` are its
halves), `sx_sim_settle`, `sx_sim_next_due`, `sx_sim_advance` and `sx_sim_finish`. What is
written from outside goes in through `sx_deposit`, as a change like any other.

[Groups of assignments](https://github.com/Siox-lang/sioxc/blob/main/docs/proposals/assignment-grouping.md) are proved safe for the processes of
the design. An outside tool that reads or writes between delta cycles is not one of them, so a
build for a host or a tool has none (`with_groups(false)`).

## Hosts

| Host | Interface | What it offers (checked) | Consequence |
| --- | --- | --- | --- |
| nvc 1.23 | VHPI | value-change, end-of-processes, next-time-step, after-delay and end-of-elaboration callbacks; `vhpi_put_value` deposit/force with propagate; port/signal iteration. **No** foreign architectures, **no** `vhpi_schedule_transaction` (source, `src/vhpi/vhpi-model.c`) | the siox block is an empty VHDL shell whose outputs the plugin deposits: no `inout` resolution, outputs one host delta after inputs |
| nvc 1.23 | VPI | system tasks only: no `vpi_register_cb`, `vpi_get_time` or `vpi_control`, `vpi_handle_by_name` missing (`src/vpi/vpi-model.c`) | not a Verilog host |
| Icarus Verilog | VPI | the standard callbacks and `vpi_put_value` cocotb relies on | the Verilog host |
| Questa, Riviera-PRO, Xcelium, VCS | VHPI/VPI | full standards, VHPI foreign architectures (Questa, likely Riviera) | later; with a foreign architecture siox outputs become real drivers |
| Verilator | VPI (limited) | cycle-based, own eval loop, VPI on `public` signals | separate integration, later |

## A Siox block inside a host

**Build.** `sioxc block.siox --emit cosim --top Top -o top.so` writes:

- `top.so`: the design object, the runtime and the bridge, which exports
  `vhpi_startup_routines` for VHPI and `vlog_startup_routines` for VPI;
- `top.vhd`: `entity Top is port (..); end;` and an architecture `siox` that is
  empty but for one signal, which the plugin fills;
- `top.v`: `module Top(..);`, which calls the library and assigns the outputs.

A generic entity has its arguments in `--top "Fifo<8, DEPTH = 16>"`, by position or by
name. They are fixed in the library, so each choice is a block of its own with
the arguments in its name, `Fifo_8_16`, and one simulation can have several.
The entity in VHDL and the module in Verilog have no generics or parameters.

The compiler puts the block in a generated test whose signals are its ports
(`src/cosim.rs`). The host writes and reads those, so nothing after parsing
knows of a host. `src/ir/outside.rs` lists the ports, `runtime/outside.c` turns
their values into characters and back for any host, and `runtime/host_vhpi.c` is
the bridge for VHDL,
`runtime/host_vpi.c` the one for Verilog.

**Wrapper ports.** Flattened by rule 11 (`bus.valid` → `bus_valid`,
`down[2].ready` → `down_2_ready`, tuples by position: `pair_0`), with types:

| siox | VHDL | Verilog |
| --- | --- | --- |
| `Logic` / `Bit` | `std_logic` / `bit` | `wire` / `reg` 1 bit |
| `[Logic; N]`, `unsigned<N>`, `signed<N>` | `std_logic_vector`, `unsigned`, `signed` `(N-1 downto 0)` | `[N-1:0]` (`signed` for `signed`) |
| enum | a type of the package `Top_types` in `top.vhd` | `[n:0]`, the number of the value (`signed` if one is negative) |
| `integer` | `integer` when its range fits, else `signed(63 downto 0)` | `[63:0]` signed |
| `real` | `real` | `real` |

A testbench in VHDL uses the enum with `use work.top_types.all;`. Its literals are
the variants in the order of their numbers. One that VHDL could not tell from another or from a type is an
extended identifier (`\high\` beside `High`). The module in Verilog has a constant
for each value, `dut.State_Run`. The numbers are those that the source gives
(`High = 5`), not what the compiler stores. An unknown value is what an
unset value of the type is, and a number that no value has ends the simulation as failed.

**The bridge for VHDL** shares the host's delta cycles, one for one. If the block settled
within one cycle of the host, a register on a clock that the block makes would
read an input before it had changed.

1. At the start of the simulation find the instances of the shell and their
   ports, and have a change of an input call back.
2. A change asks for a call at the end of the processes of that delta cycle
   (`vhpiCbEndOfProcesses`), once however many inputs change.
3. There, give the block all inputs and run one delta cycle of it
   (`sx_sim_step`). What it wrote to an output is deposited
   (`vhpiDepositPropagate`), so the host has it in its next delta cycle.
4. If the block has more to do in the next delta cycle, the bridge changes a
   signal of the shell. That makes the host have one, and calls back in it. (A
   callback after a delay of zero does not: nvc has none before the next delta
   cycle.)

The values the inputs have at the first call are what the block starts with, as
in VHDL's initialization: no event. A block has no delays of its own (E-P003),
so there are no timers.

**The bridge for Verilog** makes the block one that assigns with `<=`. Reading
the inputs once the simulator has settled (`cbReadWriteSynch`) would be too late:
by then the registers of Verilog have changed, and a register of the block would
read what the same edge has written. So the module does it in Verilog:

```verilog
always begin
  $siox_Top(clk, d, siox_next_q, siox_next_again);
  q <= siox_next_q;
  siox_again <= siox_next_again;
  @(siox_again or clk or d);
end
```

The process wakes with the edge, as a register does, and the call reads the
inputs and runs one delta cycle. Its outputs change with every other `<=`. If
the block has more to do, `siox_again` wakes the process after that.

`U`, `X`, `W` and `-` are `x` in Verilog, `L` is `0` and `H` is `1`. The other
way each has its own. A type without an unknown value takes `0` for `x` and
`z`. Two things stay as they are between the two languages: a race of `=` in
the Verilog code is one for the block too, and a clock that the block makes
reaches Verilog later than the clock it is made from, as one assigned with `<=`
does.

**Not yet:** arrays of vectors or enums, `inout` ports (a deposit is not a driver, and
nvc rejects `inout` across its own mixed-language boundary too), and VHDL foreign
architectures (not in nvc).

**Several instances.** The state of a design is global data of its library. So the
first instance uses the library the host loaded, and each further one a copy of
it, which the bridge loads from memory (`sx_outside_another` in
`runtime/outside.c`). The copies share nothing and have their own callbacks; one costs
about 0.2 MB for a small block, and an open file. A message names the instance:
`Top (tb.dut): the block failed`.

## A tool that drives a Siox design

`sioxc file.siox --emit sim --top Top -o top.sim` builds a simulator of one
entity without a test. `./top.sim --vpi LIB` loads the tool's library before the
run, which lasts until the tool ends it or has nothing left to wait for. The exit
code is 0, 1 when the design failed, or 2 when the run could not start.
`runtime/serve.c` has the objects, their values and the loop, and nothing of VPI,
so both interfaces use it; `runtime/serve_vpi.c` is VPI and `runtime/serve_vhpi.c`
VHPI, with `--vhpi LIB`. The tests are `tests/vpi.rs` and `tests/vhpi.rs`.

- **Objects** come from tables of their own (`src/llvm/process/objects.rs`), only in such
  a build. The waveform tables have a `[Logic; N]` as one
  signal per element, and no ranges. A name in the tables is the last part only; the
  whole name is put together from the scopes when a tool asks.

  | Siox | VPI | VHPI |
  | --- | --- | --- |
  | instance | `vpiModule` | `vhpiCompInstStmtK`, the top `vhpiRootInstK` |
  | struct, tuple, element of an array of them | `vpiGenScope` | a value of a `vhpiRecordTypeDeclK` |
  | `Logic`, `Bit`, `Bool`, vectors of them, `unsigned`, `signed` | `vpiReg` | `std_logic`, `bit`, `boolean`, vectors of them |
  | `integer`, and a range that does not fit in 32 bits | signed `vpiReg` of 64 bits | `integer`; `vhpiLongIntVal` has all 64 bits |
  | another range | `vpiIntegerVar` | `integer` with that range |
  | enum | `vpiEnumVar`; the value is the number in the source, `vpiStringVal` the variant's name | `vhpiEnumTypeDeclK`; the value is the position |
  | `real` | `vpiRealVar` | `real` |
  | array | `vpiRegArray` | `vhpiArrayTypeDeclK` |
  | port | as any other | `vhpiPortDeclK` with its mode; none for one with a view |

- **Values** are those of the ports above. A put out of the range of its type is refused with an
  error; the signal keeps its value, and the run ends as failed. cocotb does not look at the
  error of a write, so a test went on, and passed, with a value that was never written. NVC
  1.23.1 writes such a value (12 into a `range 0 to 9`); an assignment in VHDL stops there.
- **Writes** are deposits (`sx_deposit`). A put without delay can be read back at once, and the
  design sees it in the next delta cycle. A force replaces what processes write when the delta
  cycle publishes it; only this executable has that, by the linker's `--wrap`. A signal that a
  connection computes can be deposited to but not forced; a force of one ends the run too.
  Through VHPI a write is of the next delta cycle, together with what the processes of this
  one assign, and is read as before until then. That is what a process of VHDL does, and NVC.
- **Callbacks**, compared with Icarus Verilog and with NVC:

  | Callback | VPI | VHPI | Where |
  | --- | --- | --- | --- |
  | start / end of simulation | `cbStartOfSimulation`, `cbEndOfSimulation` | `vhpiCbStartOfSimulation`, `vhpiCbEndOfSimulation` | after the initial values, before a process runs; after the run |
  | value change | `cbValueChange` | `vhpiCbValueChange` | after a publish, before the processes it wakes |
  | end of processes | | `vhpiCbEndOfProcesses` | in each delta cycle, before what the processes assigned is published |
  | read/write sync | `cbReadWriteSynch` | `vhpiCbLastKnownDeltaCycle` | once the present time has settled; what it puts runs in the same time, and may ask for another |
  | read-only sync | `cbReadOnlySynch` | `vhpiCbEndOfTimeStep` | after the last of those; puts are refused |
  | next time step | `cbNextSimTime` | `vhpiCbNextTimeStep` | when time has advanced, before the timers |
  | timer | `cbAfterDelay` | `vhpiCbAfterDelay` | a list of the server, not events of the design |

  `cbReadWriteSynch` does not come before the commit of each delta cycle: cocotb relies on
  reading settled values there, as in Icarus.
- **cocotb** 2.1 loads as it is. Its libraries for the simulators all export
  `vlog_startup_routines` and need nothing of the simulator but the VPI calls;
  they differ in what they work around. The one for Icarus works around nothing that
  matters here. The list of runners in `cocotb_tools.runner` is fixed, so
  `scripts/cocotb_siox.py` has one for Siox, until cocotb takes it. Its libraries for VHPI
  need sixteen functions of the standard and nothing of a simulator. All that the one for NVC
  expects of NVC is that names have no case: it asks for `:TOP:D`. A name in another case is
  therefore found where only one matches. Of `d` and `D` in one entity it reaches only `D`,
  and a write to `d` goes nowhere; so the runner takes the library for Active-HDL, which keeps
  the case. Both are tested.

**Differences from Icarus**, for the same design:

- An input that nobody has written is `x` (`U`), not `z`.
- After a release a register has what the design last assigned to it, as in VHDL. A `reg`
  of Verilog keeps the forced value until its next assignment.
- A register changes one delta cycle after its clock, and what is connected to it
  with it. In Icarus the connected value follows later in the same time.
- An array `[T; N]` goes from 0 up, `memory [N-1:0]` of Verilog down.
- Instances of a generate loop are `name_0`, `name_1`, as in the rest of Siox.

- Of several callbacks on one signal the oldest is called first, in Icarus the newest.

**Differences from NVC 1.23.1**, for the same design in VHDL. `tests/vhpi/probe.c` prints the
same on both, with the number of each delta cycle. These are left out of it:

- A deposit of the value a signal has already is an event in NVC: `'1'` on a clock that is
  `'1'` calls for a change, and clocks the registers. In VHDL an event is a change of value.
- NVC writes a value out of range, such as 12 into a `range 0 to 9`. An assignment in VHDL
  stops there, and here the run ends as failed.
- NVC runs one more delta cycle where a process assigned the value a signal already had.
  Siox does not. What a tool reads is the same; only the number of delta cycles is not.
- A concurrent `y <= x` took no delta cycle in NVC in one case, where VHDL has one, as Siox.
- A `bit` written with the numbers of `std_ulogic`, 2 and 3 for `'0'` and `'1'`, is `'0'` and
  `'1'` here. NVC keeps the 2 and the 3 in a `bit_vector`.
- A callback that was removed still makes NVC stop at its time.
- `vhpiNameP` has the case of the source, as NVC with `--preserve-case`. Two names can differ
  in that only, so capitals would not tell them apart.
- `integer` has 64 bits. Read as `vhpiIntVal`, a value that does not fit in 32 is an error.

**Not yet:** ports of the top with a view, a tool's own `$` tasks
(`vpi_register_systf`), and strengths. In VHPI: `vhpi_schedule_transaction`, generics and
constants, whole arrays of numbers or enums as one value, the names of struct and array types,
and the callbacks at the start of a delta cycle or of its processes.

## Headers

Plugins and hosts use the standard headers, so every constant (object types,
properties, value formats, callback reasons) must have the standard's value.
`runtime/vhpi.h` and `runtime/vpi.h` declare the part the bridges call, written
for this project with the standards' names and numbers.
