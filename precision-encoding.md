# Spec: Precision Adjustment via Instruction Bits [19:18] (MSB-aligned)

## Objective

Add a variable operation width (precision) to the bit-serial SIMD array
processor. Instruction bits [19:18] select a 4-, 8-, 12-, or 16-bit
operation width w. Precision is MSB-aligned: the machine operates on the
top w bits of every 16-bit word — register bits [15:16-w], memory word
bits [15:16-w] — and ignores the low 16-w bits. Because the window always
contains bit 15, sign-dependent operations (MSBTST, SRA) need no special
casing, and every bit-serial state completes in w cycles instead of 16.
Full-width (16-bit) behaviour remains the default and is bit-identical to
the current design.

## Requirements

- **R1 — Encoding field.** The precision field is `i_instruction[19:18]`.
  Mapping (defines `PREC_16/4/8/12` in `rtl/Definitions.sv`):

  | instruction[19:18] | width w | bit_offset (16-w) |
  |---|---|---|
  | `2'b00` | 16 | 0 |
  | `2'b01` | 4 | 12 |
  | `2'b10` | 8 | 8 |
  | `2'b11` | 12 | 4 |

- **R2 — precision_cycles.** In `rtl/Control_FSM.sv`, an internal 5-bit
  signal `precision_cycles` = w (16/4/8/12) is decoded combinationally
  from `i_instruction[19:18]`. No new ports on `Control_FSM`; the
  previous `effective_cycles` MSBTST/SRA exemption is REMOVED.

- **R3 — FSM cycle count.** All four serial states — `DATA_LOAD`,
  `R_EXECUTE`, `NEWS_EXECUTE`, `STORE_DATA` — terminate on
  `counter < precision_cycles - 1`, i.e. each lasts exactly w cycles.
  The counter-increment block is unchanged.

- **R4 — bit_offset decode and distribution.** `rtl/Control_Decode.sv`
  gains an output `o_bit_offset[3:0]` = 16-w per the R1 table (0 for
  `PREC_16`), decoded from `i_instruction[19:18]`, valid in all states.
  It is routed: `Control_Decode.o_bit_offset` → `Control_Unit.o_bit_offset`
  (new output) → `Top` → `Array_Main.i_bit_offset` (new input) →
  every `PE_Main.i_bit_offset` → `Register_File.i_bit_offset`.

- **R5 — Register file MSB-aligned indexing.** In `rtl/Register_File.sv`
  (new input `i_bit_offset[3:0]`), all bit indices are offset:
  - write bit: `i_counter[BITW-1:0] + i_bit_offset`
  - rs1 read bit: `i_counter[BITW-1:0] + i_bit_offset` normally; for SRA,
    `min(i_counter + i_shift_amount + i_bit_offset, WIDTH-1)` (clamp to
    bit 15 replicates the sign, as before)
  - rs2 read bit: `i_bittst ? WIDTH-1 : i_counter[BITW-1:0] + i_bit_offset`
  With w cycles per op, indices span exactly [16-w, 15] and cannot exceed
  15 (counter ≤ w-1, so counter + offset ≤ 15).

- **R6 — PISO alignment on LOAD.** In `rtl/Array_main.sv` (new input
  `i_bit_offset[3:0]`), the PISO load pre-shifts the memory word down so
  serial bit 0 is word bit 16-w:
  `piso_reg <= i_array_data >> i_bit_offset`. The subsequent w
  `piso_shift` cycles deliver word bits [15:16-w] to register bits
  [15:16-w]. The `DATA_LOAD` PE-gating and write path are otherwise
  unchanged.

- **R7 — SIPO alignment and masking on STORE.** `STORE_DATA` runs w SIPO
  shifts; the shifted-in bits naturally land in `parallel_out[15:16-w]`
  (register bit 16-w+k is read at cycle k and ends at position 16-w+k).
  The low 16-w bits of `parallel_out` hold stale data, so the output is
  masked: `o_array_data = parallel_out & (16'hFFFF << i_bit_offset)`.
  Memory therefore receives the value with the low 16-w bits zeroed.

- **R8 — Backward compatibility.** With `instruction[19:18] == 2'b00`,
  `bit_offset` = 0 and `precision_cycles` = 16: the whole design is
  cycle-by-cycle identical to the current full-width behaviour (mask is
  all-ones, PISO shift-by-0, indices unchanged).

- **R9 — Modules touched.** Exactly: `rtl/Definitions.sv` (defines),
  `rtl/Control_FSM.sv`, `rtl/Control_Decode.sv`, `rtl/Control_unit.sv`,
  `rtl/Top.sv`, `rtl/Array_main.sv`, `rtl/PE_main.sv`,
  `rtl/Register_File.sv`. `rtl/ALU_bitserial.sv` is NOT modified.

## Edge cases

- **E1 — 4-bit precision.** A 4-bit op runs exactly 4 cycles and touches
  only bits [15:12] of rd; bits [11:0] are untouched.
- **E2 — Carry across operations.** No new carry logic; the IDLE cycle
  between instructions clears `r_carry` (default opcode drives
  `l_carry = 0`). Verification must confirm no carry leak between
  back-to-back reduced-precision ADDs.
- **E3 — counter == 0 / no wrap.** Full 5-bit compare against
  `precision_cycles - 1`; `precision_cycles` is never 0, so no underflow
  and a 4-cycle op cannot terminate prematurely.
- **E4 — Signed values at reduced precision.** The sign bit is always
  bit 15, so MSBTST returns the correct all-window mask and SRA
  sign-extends correctly at any precision with no special handling. A
  reduced-precision negative SUB result followed by the
  MSBTST/XOR/SUB magnitude idiom and an SRA must give the correct
  MSB-aligned results.
- **E5 — LOAD/STORE round trip.** At precision w, storing a register
  previously loaded from memory word V yields `V & (0xFFFF << (16-w))`
  (top w bits preserved in place, low bits zeroed).

## Definition of done

1. RTL compiles with the existing simulation flow (no new warnings beyond
   the pre-existing iverilog elaboration notices).
2. Unit simulation (`tb/tb_precision.sv`) shows, for each w in
   {16, 4, 8, 12}: an R-type ADD on MSB-aligned operands produces the
   correct sum in rd[15:16-w], leaves rd[15-w:0] untouched, takes exactly
   w `R_EXECUTE` cycles, and `o_FSM_ready` reasserts (R3/E1).
3. Back-to-back reduced-precision ADDs show no carry leak (E2).
4. At a reduced precision: `DATA_LOAD` and `STORE_DATA` last exactly w
   cycles; a LOAD→STORE round trip returns the masked word (E5/R6/R7);
   MSBTST and SRA on a negative MSB-aligned value give the correct mask
   and sign-extended shift (E4).
5. With instruction[19:18] = 2'b00 everything is unchanged (R8).
6. System simulation: the user's Sobel kernel testbench (KernelTest_tb,
   32x32 image through `Top`) produces the known-good edge map at
   prec = 2'b00, and at prec = 2'b11 produces the same edge map quantized
   (values agree with a software model that drops the low 4 bits of each
   pixel, computes Sobel, and zeroes the low 4 result bits).
7. Only the modules listed in R9 are modified.
