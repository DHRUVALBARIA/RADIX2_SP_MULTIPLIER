# MSDF Radix-2 Serial-Parallel Multiplier (δ=2)

## Overview

. This repository contains a radix-2 MSDF (Most-Significant-Digit-First) online multiplier core for the **serial-parallel** setting.
. `x` arrives as a serial signed-digit stream (digits ∈ {−1,0,+1}).
. `y` is a constant parallel operand represented in fixed-point form.
. Online multipliers operate in two phases:
. initialization / warm-up (`δ` accepted steps, no output)
. recurrence (one output digit per accepted step)
. This project now uses the **serial-parallel-aligned configuration**
. `δ = 2`
. selector truncation parameter `t = 2`
. The core is implemented with an **extended-precision residual path** to reduce repeated truncation loss in the recurrence.

## Core contract

. Accepted step definition
. A recurrence step is accepted only when `ce='1'` and `in_valid='1'` on a rising clock edge.

. Output timing
. During initialization (`δ` accepted steps)
. `out_valid='0'`
. output digit forced to 0
. During recurrence
. each accepted step produces a one-cycle `out_valid` pulse
. output digit is legal and in {−1,0,+1}

. Output style
. This core uses **pulse-valid** output semantics
. it does **not** implement ready/valid hold behavior
. wrappers must manage flow control externally

. Flush behavior
. The core has no internal flush FSM
. after the last meaningful input digit, the environment must continue accepted steps with `x_digit_in = 0` to flush remaining output digits

## Numeric formats

. Signed-digit encoding
. `sd_digit_t` is 2-bit signed
. legal values represent −1, 0, +1
. legal encodings
. `11` → −1
. `00` → 0
. `01` → +1
. illegal encoding
. `10`

. Fixed-point formats
. Base precision
. `w_fixed_t` uses `W_FRAC_BITS = 12` (Q12 scaling)
. Extended precision
. `w_ext_t` and `v_ext_t` keep additional fractional bits to reduce repeated truncation loss during recurrence

. Selection estimate and SELM
. Selection uses an estimate `v_hat` containing integer bits plus `t = 2` fractional bits
. `v_hat` is extracted from the **EXT-domain** recurrence state
. SELM interval form (radix-2)
. `+1` for `1/2 .. 7/4`
. `0` for `−1/2 .. 1/4`
. `−1` for `−2 .. −3/4`

## RTL files

. `msdf_mul_pkg_r2_core.vhd`
. Numeric parameters (`δ = 2`, `t = 2`)
. signed-digit types
. base and extended fixed-point types
. SELM thresholds
. helper conversions and division utilities
. shared package for the serial-parallel multiplier flow

. `msdf_mul_digit_select_r2.vhd`
. Pure combinational SELM selector mapping `v_hat` to output digit in {−1,0,+1}
. selection logic now synthesizes as a direct comparator network
. meta/threshold checks are simulation-only
. tolerates time-0 delta-settle
. fails if meta persists after time 0

. `msdf_mul_sp_term_gen.vhd`
. Serial-parallel term generator
. computes `E = (x_digit * y_const) * 2^(−δ)` in extended precision
. uses the project’s truncation-toward-zero divide-by-`2^δ` helper
. intended for the serial-digit × parallel-constant recurrence term

. `msdf_mul_state_update_r2_sp_prec.vhd`
. Extended-precision recurrence block
. `v = 2*w + E`
. `v_hat = trunc(v)` from EXT precision
. `p = SELM(v_hat)`
. `w_next = v − p` in normal recurrence mode
. initialization mode forces `p = 0` and `w_next = v`

. `new_msdf_core_seq_r2_dbg_clean.vhd`
. Sequential multiplier core top
. integrates `term_gen` + `state_update`
. updates state only on accepted steps
. enforces initialization warm-up for `δ` accepted steps
. outputs pulse-valid digit stream after init
. debug taps expose truncated base-precision views

## Verification status

. The multiplier core has been verified after updating the serial-parallel configuration to `δ = 2`
. timing-contract behavior, directed arithmetic cases, random regression, and stall robustness have all been exercised successfully
. the current validation status is sufficient to use this multiplier as the base arithmetic primitive for the next wrapper / MAC integration stage

## Testbenches

. `tb_msdf_mul_sp_timing_contract_stall.vhd`
. dedicated strict timing-contract proof under stalls
. verifies
. `out_valid` may assert only on an accepted step
. `out_valid = 0` during the first `δ` accepted steps
. `out_valid = 1` on every accepted step after warm-up
. `out_valid = 0` when no step is accepted
. output digit legality whenever `out_valid = 1`
. this is the strongest contract-level TB for the multiplier core

. `tb_msdf_mul_robust.vhd`
. Directed sanity suite over selected `x,y` cases
. reconstructs 16 output digits and checks bounded numeric error
. includes
. positive × positive
. positive × negative
. negative × negative
. zero-input
. zero-weight
. small-precision case
. near-range case

. `tb_msdf_mul_random_10k.vhd`
. 10,000 random numeric regression cases with no stalls
. reconstructs `x_q` from the actually driven digits
. checks `actual ≈ x_q * y_q`
. useful for broad arithmetic coverage without stall effects

. `tb_msdf_mul_sp_out16_20k_stall200.vhd`
. `OUT_DIGITS = 16`
. 20,000 random cases with heavy stall torture
. random `ce` stalls
. random `in_valid` bubbles
. long stalls up to 200 cycles
. asserts digit legality whenever `out_valid = 1`
. validates numeric robustness under realistic accepted-step disruption

. `tb_msdf_mul_sp_sweep_stall.vhd`
. Precision sweep with stalls
. `OUT_DIGITS ∈ {8,16,24}`
. 5,000 random cases per sweep point
. reports max and mean error per sweep point
. asserts digit legality
. used to confirm that observed error trends improve as more output digits are collected

## What the testbenches prove together

. Timing-law correctness under accepted-step stalls and bubbles
. directed functional sanity on representative cases
. broad random numeric correctness
. robustness under long stalls and interrupted stepping
. output-digit legality
. error trend improvement with increasing collected output precision

## How to run simulations (Vivado XSim)

. Compile all RTL plus the desired testbench into a Vivado simulation set
. Run the selected testbench to completion using `run all`
. Long regressions require full completion; a short fixed runtime may stop before enough output digits are collected
. For contract-sensitive TBs, sample after delta-settle if you add custom checks

## Design notes

. The multiplier is a **serial-parallel** online multiplier, not a serial-serial multiplier with renamed ports
. the current project configuration is
. radix-2
. MSDF signed-digit arithmetic
. serial input stream
. parallel constant operand
. `δ = 2`
. `t = 2`
. extended-precision recurrence implementation

. The selector is driven from `v_hat` derived from the EXT-domain recurrence state
. debug taps are truncated visibility aids only
. do not use truncated debug taps alone to prove exact selector-boundary behavior

. The core is suitable as a reusable primitive for
. MSDF MAC
. sum-of-products structures
. FC-layer datapaths
. accelerator wrappers

## Known limitations and technical debt

. The core has **no `in_ready`**
. upstream control must obey the accepted-step contract using `ce` and `in_valid`

. The core has **no internal flush controller**
. trailing zero-input accepted steps are required to flush remaining output digits

. Debug taps are truncated
. boundary-exact selector analysis should use `v_hat` and EXT-domain reasoning, not only truncated base views

. Overflow protection in the recurrence is simulation-only
. hardware correctness relies on bounded-residual behavior and sufficient EXT width

. Some package helper functions still use permissive digit handling policies
. these are not the dominant issue in the validated multiplier path, but they remain cleanup candidates for stricter sign-off

. `tb_msdf_mul_sp_sweep_stall.vhd` still uses an integer LCG-style PRNG
. replacing it with unsigned xorshift would improve portability

. Some older comments in legacy files or TB headers may still mention the previous `δ = 3` baseline
. repository documentation should consistently state `δ = 2`

## Roadmap

. Keep this multiplier core as the validated arithmetic primitive
. integrate the wrapper / fixed-point-to-MSDF and output conversion flow
. integrate the bounded online adder to form the serial-parallel MAC path
. build SoP / FC-layer structures on top of the validated multiplier core
. clean remaining documentation drift and PRNG portability issues
. prepare project-level README and report material for MAC and accelerator integration