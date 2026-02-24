-- ============================================================================
--  File        : msdf_mul_digit_select_r2.vhd
--  Project     : Radix-2 MSDF Online Arithmetic (Multiplier Core)
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado
--
--  Purpose
--  . Implements the radix-2 MSDF online multiplication digit-selection function
--    (SELM-style) for digit set {−1,0,+1}.
--  . Maps the truncated estimate v_hat (signed, scaled by 2^t) to the next output
--    signed digit p_digit ∈ {−1,0,+1} using package-derived contiguous thresholds.
--
--  Theory/Model Alignment (reference PDFs provided by user)
--  . Online arithmetic selects the next result digit using a selection function
--    applied to an estimate ˆv[j] formed by truncating v[j] to t fractional bits.
--  . The Low_Latency reference discusses selection based on truncated v[j] and
--    notes selection-function bit requirements (e.g., t fractional bits plus
--    integer bits). This module assumes v_hat already matches that estimate.
--
--  Functional Contract
--  Inputs:
--    . v_hat : signed estimate of v[j], truncated to TOP_V_BITS = W_INT_BITS + t.
--  Outputs:
--    . p_digit : next product digit in {−1,0,+1}.
--  . Purely combinational: p_digit is a combinational function of v_hat.
--
--  Verification/Safety Features (simulation-only)
--  . Meta/unknown detection on v_hat:
--    . Warn at time 0 (delta-settle) without aborting simulation.
--    . Fail if meta persists after time 0 (indicates upstream bug).
--  . Threshold sanity assertions ensure:
--    . ordering within NEG/ZERO/POS ranges
--    . clipping to representable v_hat range
--    . contiguity (no gaps) across the full representable range
--
--  FPGA Implementation Note
--  . The meta-clean gating (is_01_only) is conceptually simulation-only; in real
--    hardware v_hat cannot contain U/X/Z. If this module is replicated many times
--    (lane arrays), consider excluding meta-clean logic from synthesis to avoid
--    unnecessary LUT replication.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_digit_select_r2 is
  port (
    v_hat   : in  v_hat_t;     -- signed estimate (scaled by 2^t)
    p_digit : out sd_digit_t    -- {-1,0,+1}
  );
end entity;

architecture rtl of msdf_mul_digit_select_r2 is
begin
  comb : process(v_hat)
    variable vh_slv : std_logic_vector(v_hat'range);
    variable vh_s   : signed(v_hat'range);
    variable clean  : boolean;
  begin
    vh_slv := std_logic_vector(v_hat);

    -- Default deterministic output (also covers meta cases safely)
    p_digit <= SD_ZERO;

    clean := is_01_only(vh_slv);

    -- =========================
    -- Simulation-only checking
    -- =========================
    -- synthesis translate_off
    if not clean then
      -- Time-0 / first-delta comb settle is allowed; do NOT kill sim.
      if now = 0 ps then
        assert false
          report "msdf_mul_digit_select_r2: v_hat contains meta at time 0 (delta-settle). Ignoring at t=0."
          severity warning;
      else
        assert false
          report "msdf_mul_digit_select_r2: v_hat contains meta (U/X/Z) after t=0 -> REAL upstream bug."
          severity failure;
      end if;
    end if;

    -- SELM thresholds sanity (only meaningful once package constants are set)
    assert (SELM_NEG_MIN_S <= SELM_NEG_MAX_S) and
           (SELM_ZERO_MIN_S <= SELM_ZERO_MAX_S) and
           (SELM_POS_MIN_S <= SELM_POS_MAX_S)
      report "msdf_mul_digit_select_r2: bad SELM thresholds (ordering)."
      severity failure;

    assert (SELM_NEG_MIN_S = V_HAT_MIN_S) and (SELM_POS_MAX_S = V_HAT_MAX_S)
      report "msdf_mul_digit_select_r2: thresholds not clipped to representable v_hat range."
      severity failure;

    assert (SELM_NEG_MAX_S + 1 = SELM_ZERO_MIN_S) and
           (SELM_ZERO_MAX_S + 1 = SELM_POS_MIN_S)
      report "msdf_mul_digit_select_r2: SELM ranges are not contiguous."
      severity failure;
    -- synthesis translate_on

    -- =========================
    -- Functional selection
    -- =========================
    -- Only interpret numerically if clean. Otherwise p_digit stays SD_ZERO.
    if clean then
      vh_s := signed(v_hat);

      if (vh_s >= to_signed(SELM_POS_MIN_S, TOP_V_BITS)) and
         (vh_s <= to_signed(SELM_POS_MAX_S, TOP_V_BITS)) then
        p_digit <= SD_POS1;

      elsif (vh_s >= to_signed(SELM_ZERO_MIN_S, TOP_V_BITS)) and
            (vh_s <= to_signed(SELM_ZERO_MAX_S, TOP_V_BITS)) then
        p_digit <= SD_ZERO;

      elsif (vh_s >= to_signed(SELM_NEG_MIN_S, TOP_V_BITS)) and
            (vh_s <= to_signed(SELM_NEG_MAX_S, TOP_V_BITS)) then
        p_digit <= SD_NEG1;

      else
        -- Unreachable if ranges cover full representable range
        -- synthesis translate_off
        assert false
          report "msdf_mul_digit_select_r2: v_hat fell outside SELM ranges (should be impossible)."
          severity failure;
        -- synthesis translate_on
        p_digit <= SD_ZERO;
      end if;
    end if;

  end process;
end architecture;