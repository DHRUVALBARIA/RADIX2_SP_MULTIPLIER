# MSDF Radix-2 Serial-Parallel Multiplier (δ=3 Baseline)

## Overview

. This repository contains a radix-2 MSDF (Most-Significant-Digit-First) online multiplier core for the serial-parallel setting.
. x arrives as a serial signed-digit stream (digits ∈ {−1,0,+1}).
. y is a constant parallel operand (fixed-point weight).
. Online multipliers operate in two phases: initialization (δ accepted steps, no output) and recurrence (one output digit per accepted step).
. Canonical non-pipelined radix-2 serial-parallel literature reports δ=2, t=2; this project uses δ=3 as a baseline configuration choice and must be documented as such.

## Core contract

. Accepted step definition
. A recurrence step is accepted only when `ce='1'` and `in_valid='1'` on a rising clock edge.

. Output timing
. During initialization (δ accepted steps)
. `out_valid='0'`
. output digit forced to 0
. During recurrence
. each accepted step produces a one-cycle `out_valid` pulse
. output digit is legal and in {−1,0,+1}

## Numeric formats

. Signed-digit encoding
. `sd_digit_t` is 2-bit signed
. legal values represent −1, 0, +1

. Fixed-point formats
. Base precision
. `w_fixed_t` uses `W_FRAC_BITS=12` (Q12 scaling)
. Extended precision
. `w_ext_t` and `v_ext_t` keep additional fractional bits to reduce repeated truncation loss during recurrence

. Selection estimate and SELM
. Selection uses an estimate `v_hat` containing integer bits plus `t=2` fractional bits
. SELM interval form (radix-2)
. +1 for 1/2..7/4
. 0 for −1/2..1/4
. −1 for −2..−3/4

## RTL files

. `msdf_mul_pkg_r2_core.vhd`
. Numeric parameters (δ, t)
. signed-digit types
. base and extended fixed-point types
. SELM thresholds
. helper conversions and division utilities

. `msdf_mul_digit_select_r2.vhd`
. Pure combinational SELM selector mapping `v_hat` to output digit in {−1,0,+1}
. Simulation-only meta checks
. may warn at time-0 delta-settle
. fails if meta persists after reset and during accepted steps

. `msdf_mul_sp_term_gen.vhd`
. Serial-parallel term generator
. computes `E = (x_digit * y_const) * 2^(−δ)` in extended precision

. `msdf_mul_state_update_r2_sp_prec.vhd`
. Extended-precision recurrence block
. `v = 2*w + E`
. `v_hat = trunc(v)`
. `p = SELM(v_hat)`
. `w_next = v − p` in normal recurrence mode
. initialization mode forces `p=0` and `w_next=v`

. `new_msdf_core_seq_r2_dbg_clean.vhd`
. Sequential multiplier core top
. integrates `term_gen` + `state_update`
. updates state only on accepted steps
. enforces initialization warm-up for δ accepted steps
. outputs pulse-valid digit stream after init
. debug taps expose truncated base-precision views

## Testbenches

. `tb_msdf_mul_robust.vhd`
. Directed sanity suite over selected x,y cases
. reconstructs 16 output digits and checks bounded numeric error

. `tb_msdf_mul_random_10k.vhd`
. 10,000 random numeric regression cases with no stalls
. reconstructs x_q from the actually driven digits
. checks actual ≈ x_q * y_q

. `tb_msdf_mul_sp_out16_20k_stall200.vhd`
. OUT_DIGITS=16
. 20,000 random cases with heavy stall torture
. random `ce` stalls
. random `in_valid` bubbles
. long stalls up to 200 cycles
. asserts digit legality when `out_valid=1`

. `tb_msdf_mul_sp_sweep_stall.vhd`
. Precision sweep with stalls
. OUT_DIGITS ∈ {8,16,24}
. 5,000 random cases each
. reports max and mean error per sweep point
. asserts digit legality

## How to run simulations (Vivado XSim)

. Compile all RTL plus the desired testbench into a Vivado simulation set
. Run the testbench to completion using run all
. Some regressions require more than an initial fixed runtime (example logs indicate 1000 ns may be insufficient)

## Known limitations and technical debt

. The stall-focused TBs validate numeric robustness under stalls but do not explicitly assert the strict online timing law
. no `out_valid` during the first δ accepted steps
. out pulses equal accepted steps minus δ for each case
. Canonical serial-parallel references typically use δ=2; this baseline uses δ=3 by configuration choice and must be reported accurately
. Some simulation-only meta and legality checks are synthesizable unless isolated; avoid replicating them broadly in lane arrays for accelerator-scale designs
. The sweep TB uses an integer LCG PRNG that may overflow differently across tools; prefer an unsigned xorshift PRNG for portability

## Roadmap

. Add a dedicated timing contract testbench that asserts
. no `out_valid` during first δ accepted steps
. mandatory `out_valid` on every accepted step after init
. out pulses equal accepted steps minus δ per test case
. Integrate the bounded online adder to form MAC and SoP or tile-level structures