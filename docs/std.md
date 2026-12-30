# The siox standard library

The standard library lives in `std/` as ordinary siox source, loaded
transitively from `--std <dir>` (default `./std`): `use std::logic::{...}`
parses `<dir>/logic.siox`, and imports bind to real `pub` declarations (a
bad import is a hard error, `E-P011`).

Beneath it sits **`core`**: the part of the compiler reachable through the
language, laid out like rustc's `core`. Its sources
are in the repository's `core/` directory, compiled into `sioxc`, so
`core::…` never reads `--std`. It holds what the compiler gives meaning to:
`Bool` and `integer`'s methods (`core::primitive`), the hook traits
(`core::ops`), the comparison traits `Eq`/`Ord` and `Ordering` (`core::cmp`), `From` (`core::convert`), `Default` (`core::default`),
the built-in macros and `Severity` (`core::macros`), and the attributes the
compiler reads, `precedence` and `lang` (`core::attrs`). Each declaration
tells the compiler its role with a lang item, `attr lang for Add =
"add";`, and the compiler finds its hooks by role, never by path; only
`core` and `std` may bind `lang`. `core::prelude` reaches every module, and
`std` re-exports `core`'s modules as rustc's does (`std::cmp::Ordering` is
`core::cmp::Ordering`).

Directives — `#[test]`, `#[allow(..)]`, `#[warn(..)]`, `#[deny(..)]`,
`#[forbid(..)]` — are not declared anywhere: like rustc's, they are built into
the compiler.

Every standard operator is a named `core::ops` trait (`impl Add<Rhs, Out>
for T` with `fn add`; `Sub`, `Mul`, `Div`, `Rem` (`%`), `Shl`, `Shr`, `And`,
`Or`, `Not`, `Neg`),
and a user operator is `BinaryOperator<"symbol", Rhs, Out>` (infix) or
`UnaryOperator<"symbol", Out>` (prefix) with `fn apply`, binding its
precedence inside its impl (`attr precedence = N;`), discovered before
expression parsing.

Design stance (see the spec's "type kernel"): the compiler provides exactly
three base types — `integer`, `real`, and `Char` (a non-numeric character
*symbol*: numbers exist only through an encoding table in std, and UTF-8 is
only a source/IO encoding) — plus the type machinery; everything else is
declared here, the way VHDL declares `bit`, `boolean` and `std_ulogic` in
`std.standard` / `std_logic_1164` rather than in the compiler. Fixed text is
`[Char; N]` with elaboration-inferred length; growable text is `String`
(`std::alloc`).
Where the compiler still special-cases a name for operator semantics, that
is a documented shim, and the declaration here is canonical.

## Module map

| siox module   | VHDL analogue                    | Contents |
| ------------- | -------------------------------- | -------- |
| `core::prelude` | (implicit `std.standard`)        | always loaded, built in: `Bool`, `Boolean`, `Range`, indexing, `Resolve`, `Eq`, `Ord`, `Ordering`, `Default`, `From`, `precedence`, the built-in macros |
| `core::primitive` | std.standard `boolean`            | `Bool` |
| `core::ops`   | (operators are VHDL functions)     | `Add`, `Sub`, `Mul`, `Div`, `Rem`, `Shl`, `Shr`, `And`, `Or`, `Not`, `Neg`, `BinaryOperator`, `UnaryOperator`, `Prefix`, `Suffix`, `Index`, `IndexAssign`, `Assign`, `Range`, `Boolean`, `Resolve`, `LogicEncoding` |
| `core::cmp`   |                                    | `Eq`, `Ord` (the comparisons, returning `Bool`), `Ordering` |
| `core::convert` |                                  | `From`, `TryFrom`, `TryInto` |
| `core::option`, `core::result` |                   | `Option`, `Result` |
| `core::default` |                                  | `Default` |
| `core::macros` | `assert ... severity`             | `assert!`, `assert_eq!`, `assert_ne!`, `warn!`, `print!`, `eprint!`, `format!`, `write!`, `matches!`, `error!`, `unreachable!`, `todo!`, `Severity` |
| `core::fmt`   | `'image`, `to_string`              | `Display`, `Formatter`: how a type prints (re-exported by `std::fmt` and both preludes) |
| `core::attrs` | (attributes; VHDL has none)        | `precedence`, `lang`: the attributes the compiler reads |
| `std::prelude`| (implicit `std.standard`)          | auto-loaded `Bit`/`Logic`, `unsigned`/`signed`/`sext`, `time`/`frequency`, `String`, `Vec` |
| `std::alloc`  | `line`, access types (textio)      | growable testbench storage, as Rust's `alloc` crate: `vec`, `string`, `collections` |
| `std::vec`, `std::string`, `std::collections` | | re-export `std::alloc`'s modules, as Rust's std does |
| `std::primitive`, `std::cmp`, `std::convert`, `std::default` | | re-export the `core` modules of the same name |
| `std::logic`  | std.standard + ieee.std_logic_1164 | `Bit`, `ULogic`, `Logic` and their operators; resolution and logic tables |
| `std::bits`   | ieee.numeric_std                 | `unsigned<N>` / `signed<N>` operators as `Add`/`Sub`/… impls, `Eq`/`Ord` (signed compares signed) |
| `std::ops`    | (operators are functions in VHDL packages) | re-exports `core::ops` |
| `std::math`   | ieee.math_real, ieee.math_complex | the real functions, `PI`, `E`; `Complex` over `real`, `+`/`-` impls, the `i` suffix |
| `std::mem`    | (VHDL procedures with `inout`)     | `swap`, `replace`, `take`: move values between a testbench's places |
| `std::numeric`| natural/positive subtypes        | ranged integers: `Byte`, `Short`, `Int`, `Long`, `Positive` |
| `std::text`   | `'pos`/`'val`                    | encoding tables `Unicode`/`Ascii` |
| `std::sim`    | std.standard `time`              | `time`, `frequency` + unit suffixes; `now()`; FS..MS constants |
| `std::sync`   | (vendor CDC macros)              | `Sync2`, `ResetSync`, `EdgeDetect`, `PulseSync` |
| `std::fixed`  | ieee.fixed_pkg                   | `ufixed<W, F>`, `sfixed<W, F>` (W bits, F of them fraction), constructors from `real`/`integer` (`ufixed<8, 4>(2.5)`), `real(x)` |
| `std::float`  | ieee.float_pkg                   | `float<W, M>` (`float<32, 23>` is binary32), constructors from `real`/`integer` (`float<32, 23>(1.5)`), `real(x)`, `+ - * /`, `std::math::sqrt`, comparisons, fixed-point conversions, `is_nan` … |
| `std::linalg` | (none; VHDL-2008 has no package)  | `Vector<T, N>`, `Matrix<T, R, C>`, `Tensor<T, P, R, C>` over any number type: array conversions, `[]`, `+`, `-`, `scale`, `dot`, `cross` (N = 3, 7, also as the `cross` operator), `transpose`, `apply`, `*` (matrix, matrix-vector, dot, scalar) |
| `std::ffi`    | (foreign interfaces)             | C scalar types for `extern "C"` signatures: `c_int`, `c_uint`, `c_long`, `c_float`, … |
| `std::fs`     | textio / impure host I/O         | typed `read<T>` construction, `exists` fixture probes, `write` and `append` |
| `std::env`    | generics given at run time (`$plusargs`) | `arg`: arguments of the test executable |
| `std::attrs`  | (attributes; VHDL has none)      | base metadata: `keep`, `top`, `clock`, `library`, `name` |

## `std::logic`

```siox
pub enum Bit   { '0', '1' }
pub enum ULogic { 'U', 'X', '0', '1', 'Z', 'W', 'L', 'H', '-' }
pub enum Logic(ULogic);  // resolved nominal type over the same values
pub enum Bool  { false, true }

pub const LOW: Bit = '0';
pub const HIGH: Bit = '1';
```

- `Bit` — two-valued scalar (VHDL `bit`). Keeps the built-in two-value
  operators; a valid condition via `Boolean`. `Bit(b)` turns a `Bool` into
  a bit (`ready = Bit(count < DEPTH);`), via `impl From<Bool> for Bit`.
- `Logic` — nine-valued scalar (VHDL `std_ulogic`, IEEE 1076-2019): `'U'`
  uninitialized, `'X'` strong unknown, `'0'/'1'` forcing, `'Z'` high-impedance,
  `'W'` weak unknown, `'L'/'H'` weak, `'-'` don't-care. Core `and`/`or`/`not`
  and custom `xor`/`nand`/`nor`/`xnor` are the full `std_logic_1164` truth
  tables (implemented here as impls; verified cell-for-cell against a reference
  simulator), and `impl Resolve` is the `resolved` resolution function. Not a
  condition — compare explicitly (`if rst == '1'`), because unknown truth is
  ambiguous.
- `Bool` — condition results (VHDL `boolean`), an ordinary enum.

`LogicEncoding` is a visible semantic contract, not an empty representation
marker. Its `to_bool`, `is_binary`, `is_high_impedance`, and `to_x01` methods
are the VHDL-directed source of packed value/metavalue classification.
Elaboration evaluates them for every variant and evaluates the ordinary
operator bodies into per-element truth tables stored in `Design`. Backends
therefore know neither ULogic symbols nor their discriminants. The declaration
uses IEEE order while explicit discriminants keep the packed ABI stable.

There is no dedicated clock type: any `Logic`/`Bit` signal is a clock when edge
detection is applied to it — `clk.rising()` / `clk.falling()` (the
`rising_edge(clk)` analogue), built-in syntax over `'event`/`'old`.

## `std::bits`

`unsigned<N>` (VHDL `unsigned`) and `signed<N>` (`signed`) are *derived* Logic
vectors with numeric interpretation, and accept `integer` on assignment
(`let x: unsigned<8> = 42;`). Only the kernel types (`integer`/`real`) have
built-in operators; unsigned/signed get theirs **here** as `Add`/`Sub`/… impls:
`"+"`/`"-"`/`"*"`/`"/"`/`"<<"`/`">>"` over the kernel word operators (wrap at
the stored width), and `signed` gets a **sign-aware `impl Ord<signed> for signed`** — signed
comparison is library source, not compiler code (`-1 < 1` on signed<8>, while
unsigned compares unsigned); `std::math`'s `abs`/`rem`/`mod` work on both. Inside an operator impl, operands read as kernel
words and `self::length` gives the operand's bit width. Remaining kernel
territory: slices (`x[7..4]`), concatenation (`{hi, lo}`), widths, and
literal typing; signed `Div` and arithmetic `Shr` are library source too (magnitude divide + sign restore; top-bit mask fill), built on `resize` and `self::length`.
Radix bit-string literals `x"AB"` / `o"17"` are sized `unsigned` constants,
declared by `impl Prefix<"x", _> for unsigned` in `std::bits` (spec 3.24); a plain string
`"0101"` covers the binary case with no prefix. A file that never imports
`std::bits` falls back to kernel word semantics.
`unsigned(v)` / `signed(v)` (or `unsigned<N>(v)`) of a `[Logic; N]` is VHDL's
`unsigned(slv)`: `impl From<[Logic]> for unsigned` copies the elements in
order, the leftmost most significant whatever the range direction, and keeps
metavalues.

`signed<N>(integer_value)` uses `From<integer> for signed`; widening a signed
vector uses `From<signed> for signed`, and widening an unsigned vector uses
`From<unsigned> for signed`. These std bodies retain bits past one kernel
word instead of round-tripping through `integer`. Signed resizing copies the
sign element, including individual `X`, `Z` and weak logic values; narrowing
keeps the low bits. `integer(s)` is the number `s` holds, as is `sext(s)`; a number
past 64 bits stops the test. The conversion's declared width and range
also apply when its argument is a field of a returned struct.

**Bit methods**, after Rust's integer methods. They work in hardware and in
testbenches, at any width:

| method | on | result |
| --- | --- | --- |
| `count_ones()`, `count_zeros()` | both | `integer`: bits that are `'1'` / `'0'` |
| `leading_zeros()`, `trailing_zeros()` | both | `integer`: `'0'`s above the highest / below the lowest `'1'` |
| `leading_ones()`, `trailing_ones()` | both | `integer`: `'1'`s from the MSB / LSB to the first non-`'1'` |
| `reverse_bits()` | both | the bits in the opposite order |
| `pow(exp)` | both | `self` to the power `exp`, wrapping like `*` |
| `saturating_add(rhs)`, `saturating_sub(rhs)` | both | the sum / difference, held at the type's bounds instead of wrapping |
| `saturating_mul(rhs)` | `unsigned`, `signed` | the product, held at the type's bounds |
| `checked_add`, `checked_sub`, `checked_mul`, `checked_div`, `checked_rem`, `checked_neg`, `checked_shl`, `checked_shr`, `checked_pow` | `unsigned`, `signed` | the result as `Some(..)`, or `None` where it would wrap or has none; `signed` also `checked_abs` |
| `overflowing_add(rhs)`, `overflowing_sub(rhs)`, `overflowing_mul(rhs)` | `unsigned`, `signed` | the wrapped result and whether it wrapped |
| `unsigned<8>::from_str_radix(text, radix)` | `unsigned`, `signed` | a `Result`; a radix outside 2..36 stops the test |
| `rotate_left(n)`, `rotate_right(n)` | `unsigned` | shifted, with the bits off one end coming in at the other; only the elements move, so a metavalue and a weak `'L'`/`'H'` stay what they are, as numeric_std's |
| `is_power_of_two()` | `unsigned` | `Bool`: exactly one bit set |
| `next_power_of_two()` | `unsigned` | the smallest power of two not below `self`; 1 for zero, zero when it does not fit |
| `abs_diff(rhs)` | `unsigned` | the distance, which cannot overflow |

The left index is the MSB and the right the LSB, whichever way the range runs
(as VHDL; bit `k` above the LSB is `right - k` on an ascending vector,
`right + k` on a descending one). A metavalue is neither `'0'` nor `'1'`: `count_ones`
skips an `'X'`, and `leading_zeros` stops at one. `checked_*` returns an
`Option`, as Rust's does.

## `core::ops` (re-exported by `std::ops`)

```siox
pub trait Boolean { fn as_bool() -> Bool; }
pub trait Default { static fn default() -> Self; }
pub trait Assign<Source> { static fn assign(value: Source) -> Self; }    // implicit where stored
pub trait From<Source> { static fn from(v: Source) -> Self; }            // `T(x)`
pub trait Resolve { fn resolve(rhs: Self) -> Self; }
```

**Comparisons** are `core::cmp`'s `Eq<Rhs>` (`eq`, and `ne` by default) and
`Ord<Rhs>` (`lt`, `le`, and `gt`/`ge` by default), each returning `Bool`
(spec 3.25). `Ordering` is an ordinary enum beside them. `Match<Pattern>`
(`matches`, `unknown`) is matching equality for bit patterns, VHDL's `?=`:
`Logic` implements it as `std_match` in `std::logic`.

**`Boolean`** — a type usable as a condition provides `as_bool` returning the
system `Bool` type (`true`/`false`), applied only in condition position.
`Bit`/`Bool` opt in; `Logic` deliberately does not.

`Resolve` and the core `and`/`or`/`not` operators have constrained blanket
implementations for `[T]`. `#[vector]` families forward them when their
element type implements the scalar contract. Consequently `unsigned` and
`signed` reuse `Logic` resolution and truth tables without duplicate forwarding
impls; their arithmetic and signed interpretation remain nominal impls in
`std::bits`.

The operator traits, `Suffix`, and `Prefix` are compiler bootstraps. A custom
operator's symbol and precedence, and every impl's input and output, are
std/user declarations. Impls are inlined
at lowering as shared value graphs; mixed operand types overload by the
`Input` parameter type, and `impl Add<Complex, _> for integer`
catches literal left operands (`10 + 5i`). An `impl Suffix<"ns", _> for T` defines the literal suffix named
by its symbol argument, its `suffix` method inlined at the use site (`10ns` →
a `time`); two loaded types defining one suffix is an ambiguity error. See
spec 3.24/3.25.

## `core::option` and `core::result`

`Option<T>` and `Result<T, E>`, in the prelude, with Rust's methods as far as
they take no closure (siox has none, so no `map` or `and_then`):

| type | methods |
| --- | --- |
| `Option` | `is_some`, `is_none`, `unwrap`, `expect`, `unwrap_or`, `unwrap_or_default`, `and`, `or`, `xor`, `ok_or`, `zip`, `take`, `replace`, `flatten` |
| `Result` | `is_ok`, `is_err`, `unwrap`, `unwrap_err`, `expect`, `expect_err`, `unwrap_or`, `unwrap_or_default`, `ok`, `err`, `and`, `or`, `flatten` |

Both compare with `==` where their contents do.

**Conversions that can fail.** `T::try_from(v)` and `v.try_into()` give a `Result`:
between `integer` and `natural`, between `integer` and the packed numbers, among
the packed numbers, and from `integer` to `Char`. The errors are
`TryFromIntError` (`std::num`) and `CharTryFromError` (`std::char`). The type
sought comes from where the result is stored:

```siox
let r: Result<unsigned<8>, TryFromIntError> = n.try_into();
```

## Methods of fixed arrays

`[T; N]` has `contains`, `position`, `count`, `reverse`, `fill`, `swap`, `sum`,
`min`, `max`, `sort` and `binary_search`, each where its elements allow it
(`core::array`). They return their result at once: there are no iterator
adapters. All but `sort` and `binary_search` work in hardware. `sum` has the
elements' type and wraps where its `+` does. `min` and `max` give an `Option`;
hardware reads it with `unwrap_or`, since `unwrap` asserts. `count(value)` counts
the elements equal to `value`.

## `std::math`

```siox
pub struct Complex { re: real, im: real }
```

Complex over the **reals** (f64 in simulation): `+`/`-` component-wise,
`integer` promotion both ways, and the `i` suffix, so `10 + 5i` works as
written. Real arithmetic uses the float operators in the IR; integer
literals coerce (`.re = 10` stores 10.0).

The math functions and constants. The `real` ones are compiler built-ins,
declared in `core::intrinsics` (`extern "intrinsic"`, reserved to `core`) and
emitted as LLVM's own intrinsics, as nvc builds in `ieee.math_real`:

| function | meaning |
| --- | --- |
| `abs(x)` | magnitude |
| `min(a, b)`, `max(a, b)` | the smaller / larger |
| `rem(a, m)` | remainder with the dividend's sign, as `a % m` (VHDL `rem`) |
| `mod(a, m)` | remainder with the divisor's sign (VHDL `mod`) |
| `clamp(v, lo, hi)` | `v` held to `lo..hi` (Rust's `Ord::clamp`) |
| `cmp(a, b)` | an `Ordering`: `Less`, `Equal` or `Greater` (Rust's `Ord::cmp`); unordered values, such as a NaN, compare `Equal` |
| `sqrt(x)` | the square root of a `real`, `float`, `ufixed` or `sfixed` (trait `Sqrt`) |
| `sin`, `cos`, `exp`, `log`, `pow`, `floor`, `ceil`, `round` | on `real`, built in; `log` is the natural logarithm |
| `tan`, `asin`, `acos`, `atan`, `atan2(y, x)`, `sinh`, `cosh`, `tanh` | on `real` |
| `ln`, `log10`, `log2`, `hypot`, `cbrt` | on `real` |
| `trunc`, `fract`, `signum`, `to_degrees`, `to_radians` | on `real` |
| `core::intrinsics::to_bits(x)` | a `real`'s IEEE-754 bit pattern as a `natural` (rustc's `f64::to_bits`); `unsigned<64>(x)` converts the number instead |
| `PI`, `E` | `real` constants |

`abs`, `min`, `max`, `clamp`, `cmp`, `rem` and `mod` are generic over the numeric types —
`integer`, `real`, `signed`, `unsigned`, the fixed formats and `float`
(`abs`, `min`, `max`) — and inline with the argument type's own operators.
`abs` of a `float` is `-x` below zero, so `abs(-0.0)` stays `-0.0` (equal to
`+0.0`) and a NaN keeps its sign.

A function LLVM has no intrinsic for comes from the C library, so its last bit
may differ between systems. None of the built-in functions can be used in a `const`.

`sqrt` dispatches through the trait `Sqrt` (`fn sqrt() -> Self`), which
each number type implements beside its declaration, as it implements its
operators: `real` built in, `float` as IEEE `squareRoot`,
`ufixed`/`sfixed` to the nearest step. `x.sqrt()` is the same call.

```siox
use std::math::sqrt;
let r: float<32, 23> = sqrt(x);    // binary32 sqrt(2) is 0x3FB504F3
let q: ufixed<8, 4> = sqrt(u);     // sqrt(2) is 1.4375, the nearest sixteenth
```

## `std::mem`

```siox
pub fn swap<T>(a: T, b: T);                // exchange the two values
pub fn replace<T>(dest: T, value: T) -> T; // store `value`, return the old one
pub fn take<T>(dest: T) -> T;              // the same, storing `T::default()`
```

As Rust's `core::mem`. A testbench function's parameters are its caller's
places, so `swap(a, b)` exchanges two variables, struct values or testbench
signals. In hardware a function cannot write its arguments, so none has a
hardware form.

## `std::sim`

```siox
pub struct time(integer);     // nominal integer, stored in femtoseconds
pub struct frequency(real);   // nominal real, stored in hertz
```

Unit suffixes `fs ps ns us ms` construct `time`; `Hz kHz MHz GHz` construct
`frequency`, including fractional values such as `2.5MHz`. The simulator uses
the 1 fs base tick (also the waveform timescale), and both nominal types implement
`Eq` and `Ord` so all six comparisons are available without discarding their
unit identity. `FS..MS` remain raw integer multipliers.
Timing is the built-in `await`: `await 10ns;` advances time, `await
clk.rising();` waits for an edge, and `await cond;` waits for a condition.
`await 10ns` also works in bare files through a fixed fallback table typed as
`integer`. `stop()` and `finish()` are runtime-provided.

`now() -> time` is the time of the current simulation cycle, as VHDL's `now`: it
advances with an `await` and stays the same over the delta cycles at one time.
It starts at `0ns` in each test. Testbench only.

## `std::fs`

| function | meaning |
| --- | --- |
| `read<T>(path)` | a file's contents as a `T` ("Current boundaries" below) |
| `exists(path)` | whether there is such a file |
| `write(path, text)` | make the file, or replace what it held |
| `append(path, text)` | add to its end; makes it when there is none |

`write` and `append` take two `String`s and are testbench only. The path is
relative to the source file, as `read`'s is. The text is written as UTF-8,
without a newline of its own. A file that cannot be written stops the test and
names the path and the line of the call. An argument that fails (`v[9]` past
the end) stops the test before the file is touched.

```siox
use std::fs;
fs::write("result.csv", "cycle,value\n");
fs::append("result.csv", format!("{},{}\n", cycle, value));
```

## `std::env`

`arg(name: String) -> Option<String>` is the value of an argument given to the
test executable as `--arg name=value`. `--arg name` gives `""`, one not given is
`None`, and of one given twice the last counts. Testbench only.

## `std::rand`

Native testbenches provide deterministic `rand()`, `uniform()`, `seed(value)`,
and inclusive `randint(left, right)`. `randint` accepts ascending or descending
bounds. Its full unsigned 64-bit domain is valid and consumes exactly one raw
draw, without forming a wrapping zero modulo. Every test starts with the same
seed, so it draws the same numbers alone and after other tests; `seed` counts
for the test that calls it.

## `std::text`

```siox
pub struct Unicode {}   // Unicode::code(c) -> integer, Unicode::char(n) -> Char
pub struct Ascii {}     // Ascii::code(c) -> integer, -1 outside 7-bit ASCII
pub fn unicode(c: Char) -> integer;   // shorthand for Unicode::code
pub fn char_of(n: integer) -> Char;   // shorthand for Unicode::char
pub fn ascii(c: Char) -> integer;     // shorthand for Ascii::code
```

`Char` has no number of its own: a number exists only relative to an encoding
table, so conversion names the table (VHDL's `'pos`/`'val`, made explicit).
`Char` stores Unicode code points, so `Unicode` is the identity and `Ascii` is
its 7-bit prefix. The tables are structs with associated functions, so other
encodings can be added the same way. Fixed text, `[Char; N]`, takes its length
from an explicit size (`[Char; 5]`) or from the literal that initializes it
(`let s: [Char] = "hello";` is a `[Char; 5]`).

**Methods of `Char`**, as Rust's, also in hardware: `is_digit(radix)`,
`to_digit(radix)`, `Char::from_digit(n, radix)`, `is_alphabetic`,
`is_alphanumeric`, `is_whitespace`, `is_uppercase`, `is_lowercase`,
`to_uppercase`, `to_lowercase`. Letters are those of ASCII and Latin-1. A case
method returns one `Char`, so `'ß'` stays.

## `std::numeric`

Ranged integers (spec 3.26): each stores in the smallest width covering its
range. Constants outside it are compile errors, and a value that leaves the
range while simulating is reported at run time with the signal's path.

```siox
pub type Byte = integer<0..255>;
pub type Short = integer<-32768..32767>;
pub type Int = integer<-2147483648..2147483647>;
pub type Long = integer<-9223372036854775808..9223372036854775807>;
pub type Positive = integer<1..9223372036854775807>;
```

The resize styles of `std::fixed` and `std::float`, after VHDL's
`fixed_float_types`:

```siox
pub enum Overflow { Saturate, Wrap }
pub enum Rounding { Nearest, Truncate, Ceil, Floor, NearestAway }
```

`Nearest` is ties to even for a float and ties away from zero for fixed
point; `Truncate` is toward zero for a float and toward minus infinity for
fixed point; `Ceil` and `Floor` go toward plus and minus infinity, and
`NearestAway` is to nearest with ties away from zero (IEEE's five).

## `std::ffi`

C scalar types for `extern "C"` signatures, after Rust's `core::ffi`. Each is
an ordinary type alias whose range is the C type's, so values check as usual;
in a foreign signature the compiler passes it at the C width and extends a C
result back to the 64-bit word (sign-extending the signed types).

```siox
pub type c_schar = integer<-128..127>;
pub type c_uchar = integer<0..255>;
pub type c_short = integer<-32768..32767>;
pub type c_ushort = integer<0..65535>;
pub type c_int = integer<-2147483648..2147483647>;
pub type c_uint = integer<0..4294967295>;
pub type c_long = integer;       // the host's `long`: 32 bits on Windows
pub type c_ulong = natural;       // the host's `unsigned long`
pub type c_longlong = integer;
pub type c_ulonglong = natural;
pub type c_float = real;         // crosses as a C `float`
pub type c_double = real;
```

The compiler knows them by lang item (`attr lang for c_int = "c_int";`), so a
user alias of one (`type Status = c_int;`) keeps its C width. `c_char`, whose
signedness differs between platforms, is not provided: use `c_schar` or
`c_uchar`.

`Handle` is an opaque C pointer (`FILE *`, a C model's context), passed to and
from C by value. C creates and frees what it points at; siox stores it,
compares it (`==`), and has `Handle::null()` and `h.is_null()`.

## `std::attrs` and `core::attrs`

The base metadata (spec 3.5) nearly every flow needs, each with a default so
a read (`probe::keep`) always answers. The compiler preserves it without
giving it semantics; `precedence`, which the parser does read, lives in
`core::attrs` with `lang`:

```siox
pub attr keep: Bool for let, port = false;  // keep through optimization
pub attr top: Bool for entity = false;      // the design's top entity, for tools
pub attr clock: Bool for port = false;      // this port is a clock input
pub attr library: [Char] for entity = "";   // a foreign entity's library
pub attr name: [Char] for entity = "";      // a foreign entity's name there
```

Bind them with `attr keep for probe = true;`. `top` tells tools such as
Vivado or a cocotb flow which entity is the design's top; it does not select
`sioxc`'s root, which stays structural or explicit through `--top`.

Vendor settings — RAM and ROM styles, FSM encodings, fan-out limits, debug
marks, I/O standards, pin assignments — are not std: they belong in vendor
packages, in each vendor's own spelling (`attr vivado::ram_style for …`).

The directives — `#[test]` and the lint levels `#[allow]`, `#[warn]`,
`#[deny]`, `#[forbid]` — are not attributes and are declared nowhere: like
rustc's, they are built into the compiler, which also owns the lint names
(spec §3.5a). A module's own `attr test` is metadata and never makes a test.

## `std::fixed`

Fixed-point numbers after VHDL-2008's `fixed_pkg`. The parameters are the
format: `ufixed<W, F>` has `W` bits, `F` of them fraction, so `ufixed<8, 4>` is
4.4 and `sfixed<16, 8>` is 8.8 two's complement. Inside, the word is indexed
as VHDL's is (`ufixed<8, 4>` runs 3..-4), so an impl reads `self::high + 1`
integer and `-self::low` fraction bits. Both are `#[vector]` families over
`[Logic]`, like `unsigned`, `signed` and `std::float`'s `float`.

```siox
use std::fixed::{ufixed, sfixed};

let gain: ufixed<8, 4> = ufixed<8, 4>(2.5);         // the word 40
let error: sfixed<16, 8> = sfixed<16, 8>(0.0 - 0.75);
let scaled: ufixed<8, 4>;
scaled = (gain + gain) * gain;                      // formats carry through
let r: real = real(gain);                           // 2.5
```

- `+`, `-`, `*` between operands of one format give that format. A sum wraps
  on overflow, as `unsigned` does; a product drops its extra fraction bits
  rounding toward minus infinity (VHDL's truncate).
- `<`, `<=`, `>`, `>=`, `==`, `!=` come from each type's `Eq`/`Ord`;
  `sfixed` compares signed; `std::math::abs` gives the magnitude in the same
  format.
- The constructor `ufixed<W, F>(x)` / `sfixed<W, F>(x)` takes a `real` or an
  `integer` to that format, rounding to nearest (ties away from zero) and
  saturating; it works in hardware too. `real(x)` goes back.
- `std::math::sqrt(x)` rounds to the nearest step (ties away from zero) and
  saturates; a negative `sfixed` gives zero, since fixed point has no NaN.
  The radicand needs `W + F + 2` bits of the 64-bit kernel word.
- `x::integers` and `x::fractions`, type attributes, give the format: 4 and 4
  for `ufixed<8, 4>`; an `sfixed`'s integer bits include the sign.
- `/` keeps the format, rounding toward minus infinity as `*` does; a
  division by zero stops the test, as for `unsigned`.
- A format is part of the type: a `ufixed<8, 4>` does not assign to a
  `ufixed<8, 2>` (its bits would read at other weights) without one of the
  conversions below.
- Between formats the constructor resizes: `ufixed<12, 6>(x)` from another
  `ufixed`, `sfixed<8, 4>(y)` from a `ufixed` or `sfixed`, `sfixed<13, 4>(u)`
  from an `unsigned` or `signed`, and `ufixed<8, 4>(3)` from an integer,
  rounding to the nearest step (ties away from zero) and saturating, VHDL's
  `resize` defaults. Into a format that holds every source value it only
  aligns, which is the conversion numeric promotion uses (language §3.17).
- `ufixed<6, 2>::resize(x, overflow, rounding)` (and `sfixed`) chooses the
  styles, VHDL's `fixed_overflow_style` and `fixed_round_style`, from
  `std::numeric`: `Overflow::Saturate` or `Overflow::Wrap` (drop the bits
  above the format), and any `Rounding`: `Truncate` and `Floor` drop the bits
  below (toward minus infinity), `Ceil` rounds up, `Nearest` and
  `NearestAway` to the nearest step with ties away. Wrap with truncate is a
  plain bit selection, no logic at all.

```siox
use std::numeric::{Overflow, Rounding};
let y: ufixed<5, 2> = ufixed<5, 2>::resize(x, Overflow::Wrap, Rounding::Truncate);
```

## `std::float`

IEEE-754 floating point after VHDL-2008's `float_pkg`. The parameters are the
format: `float<W, M>` has `W` bits, `M` of them mantissa, so the exponent has
`W - M - 1`. Inside, the word is indexed as VHDL's is — the sign at the top
index, then `x::high` exponent bits, then `-x::low` mantissa bits.

```siox
use std::float::float;

type binary16 = float<16, 10>;    // an alias names a format, and builds it
let x: float<32, 23>;             // binary32
let y: float<32, 23>;
x = float<32, 23>(1.5);           // the word 0x3FC00000
y = float<32, 23>(0.0 - 2.25);
r = x * y + x;                    // rounds to nearest, ties to even
let v: real = real(r);
```

- `+`, `-`, `*`, `/` and the six comparisons (`-0` equals `+0`). Zero, infinity
  and NaN follow IEEE-754: `0 * inf` and `inf - inf` are NaN, overflow is
  infinite, and a NaN is unordered — every comparison with one is false
  except `!=`, so `x != x` holds exactly for a NaN.
- `-x` (`Neg`, the IEEE sign flip), `x.is_nan()`, `x.is_infinite()`,
  `x.is_zero()`, `real(x)`; `std::math`'s `abs`, `min`, `max`. The type
  attributes `x'exponent`, `x'mantissa` and `x'bias` give the format (8, 23
  and 127 for `float<32, 23>`). The
  constructor `float<W, M>(x)` takes a `real` or an `integer` to the format,
  rounding to nearest even.
- Subnormals follow IEEE-754 (gradual underflow), as Rust's `f32`/`f64` and
  VHDL-2008's `denormalize => true`: below the smallest normal a result is
  subnormal, not zero, and every operation reads one at its value. `is_zero`
  is true for `±0` only.
- Everything is siox source over the packed word: no compiler intrinsic.
- Operators execute in both test processes and ordinary hardware entities.
  Source-defined function locals retain shared Process value IDs; the old
  hardware tree-inlining size restriction is gone. The hardware and procedural
  binary32 conformance tests check the same 44 operand pairs for `*`, `+`, `-`.
- Between formats: the constructor `float<16, 10>(x)` from another `float`
  rounds to nearest even; `float<16, 10>::resize(x, rounding)` takes any
  `std::numeric::Rounding` (`Truncate` toward zero, `Ceil`, `Floor`,
  `NearestAway`). Overflow follows IEEE-754 for the rounding: infinite where
  it rounds away from zero, else the largest finite number. NaN, infinity
  and zero carry over.
- `/` rounds to nearest even: `x / 0` is infinite, `0 / 0` and `inf / inf`
  are NaN, `x / inf` is zero.
- Fixed point converts both ways: `float<32, 23>(x)` from a `ufixed`/`sfixed`
  rounds to nearest even; `ufixed<8, 4>(f)`/`sfixed<8, 4>(f)` from a float
  rounds to the nearest step (ties away from zero) and saturates, as fixed
  point's other constructors do; a NaN is zero and an infinity saturates.
- `std::math::sqrt(x)` is IEEE `squareRoot`, rounded to nearest even: a NaN or a
  negative number gives NaN, and `0`, `-0` and infinity are their own roots.
- `*`, `/` and `sqrt` work in the 64-bit kernel word, so they hold for formats
  with up to 28 mantissa bits (binary16, bfloat16, binary32); binary64 needs
  wider kernel arithmetic.

## `std::linalg`

Vectors, matrices and 3-D tensors over any number type `T` with `+`, `-`
and `*` (`integer`, `real`, `unsigned`, `sfixed`, `float`, ...). Each is a
newtype over an array; the sizes are value parameters.

```siox
use std::linalg::{Vector, Matrix, Tensor};

let a: Vector<integer, 3> = [1, 2, 3];                   // implicit
let b: Vector<integer, 3> = Vector<integer, 3>([4, 5, 6]); // From
let m: Matrix<integer, 2, 3> = [[1, 2, 3], [4, 5, 6]];
a + a              // [2, 4, 6]; also `-`
a.dot(b)           // 32
a.scale(2)         // [2, 4, 6]
a.cross(b)         // [-3, 6, -3]; 3- and 7-vectors only
a[2]               // 3, through `Index`
m[1]               // [4, 5, 6], a row; m[1][2] is 6
m.transpose()      // a Matrix<integer, 3, 2>
m.apply(a)         // a Vector<integer, 2>: [14, 32]
m * m.transpose()  // a Matrix<integer, 2, 2>: [[14, 32], [32, 77]]
m * a              // m.apply(a): [14, 32]
a * b              // a.dot(b): 32
a * 2, m * 2       // a.scale(2), m.scale(2)
a cross b          // a.cross(b): [-3, 6, -3]
a.0[0] = 9;        // `.0` is the array itself
```

- `struct Vector<T, N: integer>([T; N])`; `struct Matrix<T, R: integer, C:
  integer>([[T; C]; R])`, `R` rows of `C` numbers; `struct Tensor<T, P: integer,
  R: integer, C: integer>([[[T; C]; R]; P])`, `P` planes of `R x C`, read
  `t[p][r][c]`, with `+`, `-` and `scale`.
- An array converts into its type implicitly where the type is known (a
  `let`, an assignment, an argument), or explicitly through `From`.
- `[]` reads through `Index` (`m[r]` is a row, `t[p]` a plane); writes go
  through the array, `m.0[r][c] = x`.
- `*` is chosen by its right operand: matrix times matrix is the matrix
  product (`R x K` times `K x C` is `R x C`); matrix times vector is `apply`,
  the matrix-vector product; vector times vector is `dot`; matrix or vector
  times a `T` is `scale`, which multiplies every element. A shape mismatch is
  a compile error.
- `cross` is a user operator (`BinaryOperator<"cross", ..>`) binding as
  tightly as `*`, defined for 3- and 7-vectors only like the method; importing
  `std::linalg` reserves the word `cross`.
- Results are exact in `T`'s arithmetic: an `unsigned` wraps, an `integer`
  errors on overflow, a `float` rounds per operation.
- They work in testbenches and hardware alike: a generic impl's methods and
  operators inline with its parameters written in, read off the receiver's
  and arguments' written types (`T` as `unsigned<8>`, `N` as 2). In
  hardware an entity-body constant (`let m: Matrix<..> = [[..]];`) is folded
  like any other.

## `std::sync`

Clock-domain crossing and reset helpers, all `Bit`-typed. Synchronizer flops
are bound `keep`.

| entity | ports | behaviour |
| --- | --- | --- |
| `Sync2` | `clk`, `d` in; `q` out | two-flop synchronizer: `d` appears on `q` two `clk` edges later |
| `ResetSync` | `clk`, `rst_in` in; `rst_out` out | active-high reset: asserts at once, releases two `clk` edges after `rst_in` falls |
| `EdgeDetect` | `clk`, `d` in; `rise`, `fall` out | one-cycle pulses when `d`, already in `clk`'s domain, changes |
| `PulseSync` | `src_clk`, `pulse_in`, `dst_clk` in; `pulse_out` out | single-cycle pulses across domains, through a toggle and `Sync2`; pulses at least three destination cycles apart |

```siox
use std::sync::Sync2;
let ready_sync: Sync2 = { .clk = clk, .d = ready_from_other_domain, .q = ready };
```

A multi-bit value must not cross bit by bit through `Sync2`: its bits can
land in different cycles. Use a handshake or a Gray-coded FIFO.

## `core::macros`

`assert!(cond, "msg")` fails a test, `warn!(cond, "msg")` reports and counts
without failing, `print!` formats a line, and `error!("msg")` fails
unconditionally. All four are macros declared in `core::macros` over the
compiler primitive `builtin # …`, so a failure names the line of the call.
The module also carries the severity ladder (VHDL `severity_level`) for when
assertions grow a severity argument:

```siox
pub enum Severity { Note, Warning, Error, Failure }
```

| macro | meaning |
| --- | --- |
| `assert_eq!(a, b, "fmt", args..)` | fail unless `a == b`; the message is optional |
| `assert_ne!(a, b, "fmt", args..)` | fail unless `a != b` |
| `matches!(x, pattern)` | whether `x` has the pattern, as a `Bool`; also in hardware |
| `unreachable!("fmt", args..)` | fail: `internal error: entered unreachable code: ..` |
| `todo!("fmt", args..)` | fail: `not yet implemented: ..` |
| `eprint!("fmt", args..)` | the line `print!` would write, to standard error |
| `write!(s, "fmt", args..)` | append to a `String` `s`, or to the output in `Display::fmt` |

`assert_eq!` reports `assertion failed: left: 3, right: 4`, or with a message
`message (left: 3, right: 4)`. The values print as `{:?}`; a type without that
form is a compile error. Each operand is evaluated once, and the arguments of the
message only on failure. An operand that is a literal takes the type of the other.
`matches!` takes no `if` guard: siox patterns have none.

## `core::fmt` (re-exported by `std::fmt`)

`Display` says how a type prints; `write!(f, "fmt", args)` appends to its
output inside `fn fmt(f: Formatter)`. Format strings take Rust's specs
(`{:.3}`, `{:e}`, `{:#x}`, `{:>8}`; language §3 "Format strings"), and `{:?}`
prints the built-in form below even for a type with a `Display` impl. Types
without an impl print in a built-in form: structs and views as
`Name { field: value }`, arrays as `[a, b]`, logic vectors as `01XZ`.

`std::float::float`, `std::fixed::ufixed`/`sfixed` and `std::math::Complex`
implement it: the formats print their value, `Complex` prints `re + imi`, and
a precision applies to the numbers inside.

## `std::alloc`: growable storage

Rust's `alloc` crate, minus everything that exists for pointers. Its storage
lives in the simulator, so every type here is **testbench storage with no
hardware form** (`E-P003` outside a `#[test]` entity); a bounded hardware FIFO
is a different, future type. siox values are copied, so assigning a vector, a
string or a struct holding one copies its elements. std re-exports the modules
as `std::vec`, `std::string` and `std::collections`, as Rust's std does.

| type | Rust | SystemVerilog | methods |
| ---- | ---- | ------------- | ------- |
| `Vec<T>` | `alloc::vec::Vec` | dynamic array `T d[]` | `push`, `pop`, `insert`, `remove`, `swap_remove`, `truncate`, `extend`, `first`, `last`, `len`, `is_empty`, `clear`, `reverse`, `fill`, `swap`, `join`, `to_vec`; with `T: Eq<T>` `contains`, `position`, `count`, `dedup`, `==`; with `T: Ord<T>` `sort` (stable), `binary_search`, `min`, `max`; with `T: Add` `sum`; `v[i]`, `v::length`, `for x in v` |
| `String` | `alloc::string::String` | `string` | `push`, `push_str`, `len`, `is_empty`, `clear`, `contains`, `starts_with`, `ends_with`, `find`, `trim`, `trim_start`, `trim_end`, `strip_prefix`, `strip_suffix`, `to_uppercase`/`to_lowercase` (ASCII), `replace`, `split`, `lines`, `split_whitespace` (each a `Vec<String>`), `repeat`, `parse`; `s[i]` (a `Char`), `s[a..b]` (a `String`), `==` with `String` or `[Char; N]`, `{}`, `for c in s` |
| `VecDeque<T>` | `collections::VecDeque` | queue `T q[$]` | `push_back`, `push_front`, `pop_front`, `pop_back`, `front`, `back`, `get`, `len`, `is_empty`, `clear` |
| `BTreeMap<K, V>` | `collections::BTreeMap` | associative array | `insert`, `get`, `contains_key`, `remove`, `keys`, `values`, `len`, `is_empty`, `clear` |
| `BTreeSet<T>` | `collections::BTreeSet` | | `insert`, `remove` (both report a change), `contains`, `first`, `last`, `to_vec`, `len`, `is_empty`, `clear` |
| `BinaryHeap<T>` | `collections::BinaryHeap` | | a max-heap: `push`, `pop`, `peek`, `len`, `is_empty`, `clear` |
| `LinkedList<T>` | `collections::LinkedList` | | over a `VecDeque`: Rust's list API |

```siox
use std::collections::{BTreeMap, VecDeque};   // `Vec` and `String` are in the prelude

let names: Vec<String> = ["alu"];
let sizes: Vec<integer> = [8, 16, 32];
let seen: BTreeMap<integer, String>;
seen.insert(3, format!("{}-{}", names[0], 3));
let queue: VecDeque<integer>;
queue.push_back(1);
let next: Option<integer> = queue.pop_front();   // Some(1)
let first: integer = queue.front().unwrap_or(-1);  // -1: now empty
```

- **An array literal** starts a `Vec` where one is expected (`let v:
  Vec<integer> = [1, 2, 3];`), `[]` the empty one; elsewhere
  `Vec<integer>([1, 2, 3])` builds one. There is no `vec!`.
- **Text.** A `[Char; N]` or literal assigns into a `String`, never the reverse;
  `String::from("abc")` and `String("abc")` build one in an expression.
  `format!("..", args)` is the text `print!` would write, as a `String`, and
  so is `x.to_string()` (std's `ToString`, a blanket impl: every value has
  it, a `Display` impl decides how a struct reads). Positions in a text count
  characters, not bytes.
- **Numbers from text.** `s.parse()` gives a `Result` of any type with `FromStr`:
  `integer`, `natural`, `unsigned`, `signed`, `Bool` and `real` (rounded to the
  nearest). Which one comes from where the result is stored: `let n:
  Result<integer, ParseIntError> = s.parse();`.
- **Ordered maps.** `BTreeMap` and `BTreeSet` keep their keys in order, so
  iteration reproduces run to run. Keys need `Ord`. `String` has one: by
  character, a prefix first, as Rust's (`"" < "a" < "ab" < "b"`), so it keys
  the ordered collections, fills a `BinaryHeap` and `sort`s. A literal
  passed where the collection holds `String`s (`m.insert("b", 2)`) is stored
  as one.
- **Iteration.** `for x in c` works on every collection through
  `IntoIterator` (core, in the prelude with `Iterator`): `VecDeque` and
  `LinkedList` front to back, `BTreeSet` ascending, `BinaryHeap` in heap
  order, `BTreeMap` as `(key, value)` pairs in key order. `to_vec()` copies a
  collection's elements into a `Vec`. An iterator's `next()` returns
  `Option<T>`; `q.into_iter()` gives one to step through by hand.
- **Values.** A vector is a value wherever it is: in a variable, a field, a
  tuple, an enum's payload, or an element of another collection. A copy has its
  own elements, however deep. A `for` goes over the elements there were when it
  started, also when its body takes some out.
- **Lookups that can find nothing return `Option`**, as Rust's do: `Vec`'s
  `pop`, `first`, `last`; `VecDeque`'s and `LinkedList`'s `pop_front`,
  `pop_back`, `front`, `back` (and `VecDeque::get`); `BinaryHeap`'s `pop`,
  `peek`; `BTreeSet`'s `first`, `last`; `BTreeMap`'s `get`, `remove`. An index
  out of range in `Vec::insert`/`remove` still stops the test, as Rust
  panics.
- **Written in std.** `Vec<T>` is std's type over the runtime array `[T]`. The
  array's own operations are the language's, as a slice's are in Rust: `v[i]`,
  `v[a..b]`, `v::length`, `for x in v`, and a copy on assignment. What changes
  its length is in std, over two intrinsics of `core::intrinsics`: `array_push`
  (one more element) and `array_resize` (the first `n` elements). `pop`,
  `truncate` and `clear` shorten the vector where it is. Every other collection
  is ordinary siox over `Vec` (`std/alloc/`). Simplifications with a
  known cost are marked `ponytail:` in the source: the maps and sets search
  linearly, `VecDeque::push_front` with no room in front shifts the elements, and
  `String::push` copies the text.
- **Not taken:** `Box`, `Rc`, `Arc`, `Weak`, `Cow`, the allocator interface
  (`Allocator`, `GlobalAlloc`, `Layout`) and raw-part methods (`as_ptr`,
  `from_raw_parts`): siox has no pointers or references.

## Current boundaries

- **File services execute at the owning phase.** Hardware/top initializers bake
  ROM images during compilation; native `#[test]` locals open fixtures at run
  time and own fixed binary arrays or `String`s. The surface is one typed
  construct: `read<String>` decodes UTF-8 in a test (`read<[Char; N]>` bakes fixed
  text into hardware),
  `read<integer>` reads raw binary, and packed numeric `read<T>` constructs `T`
  from that integer representation.
- **Real math is built in**: `std::math`'s `real` functions are compiler
  intrinsics (`core::intrinsics`, LLVM's `llvm.sqrt.f64` and so on), as a VHDL
  simulator builds in `ieee.math_real`; no C declaration is involved. `real`
  remains IEEE binary64; quad precision is a future LLVM/runtime capability,
  not an advertised compiler feature.
- **Conversions and resize exist** for the numeric families used by the
  corpus.
- **Vector metavalues propagate** through storage, logical operations,
  arithmetic poisoning, comparisons, port connections, and wide values. The
  companion representation scales beyond one ABI word.
- **Std is the vendor-independent base.** Memories, FIFOs, streams, bus
  protocols, scoreboards and vendor primitives belong to IP/project
  libraries; vendor-specific metadata to vendor packages. A source-defined
  helper is not thereby synthesizable: the target query that will reject
  runtime-only operations at elaboration is separate work.
- **Reusable hardware models remain intentionally small.** Counters,
  synchronizers, memories, FIFOs, and stream adapters are the next library
  build-out, tracked on [the project board](https://github.com/orgs/Siox-lang/projects/1) (Area: std).

Examples exercising the library through real imports: `std_test.siox`
(every module), `logic_test.siox` (X-propagation), `complex_test.siox`
(`10 + 5i`), plus the counter/register/mux/FSM/struct/array tests.
