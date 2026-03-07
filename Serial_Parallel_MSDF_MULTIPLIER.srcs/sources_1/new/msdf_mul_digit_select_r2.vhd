-- ============================================================================
--  File        : msdf_mul_digit_select_r2.vhd
--  Project     : Radix-2 MSDF Online Arithmetic - Serial-Parallel Multiplier
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado
--
--  Purpose
--  . Implements the radix-2 MSDF digit-selection function (SELM-style) for the
--    serial-parallel online multiplier.
--  . Maps the truncated residual estimate v_hat to the next output digit
--    p_digit ∈ {-1,0,+1}.
--
--  Theory / Architectural Alignment
--  . In the radix-2 serial-parallel online multiplier, the next output digit is
--    selected from a truncated estimate of the recurrence residual.
--  . The selection function uses t = 2 fractional bits and the same radix-2
--    SELM decision regions as the serial-serial multiplier.
--  . With the package configuration used in this project, the representable
--    v_hat format provides 2 integer bits and 2 fractional bits, which matches
--    the intended selector model for the serial-parallel multiplier flow.
--
--  Functional Contract
--  Inputs:
--    . v_hat   : signed truncated residual estimate
--  Outputs:
--    . p_digit : next signed-digit product output in {-1,0,+1}
--  . Purely combinational implementation.
--
--  Selection Policy
--  . Thresholds are derived in the shared package, not hard-coded locally.
--  . The three output regions are:
--      - positive region  -> +1
--      - central overlap  ->  0
--      - negative region  -> -1
--  . Simulation-only assertions verify:
--      - threshold ordering
--      - clipping to representable v_hat range
--      - full contiguity of NEG/ZERO/POS regions
--
--  Simulation / Verification Policy
--  . Meta/unknown values on v_hat are tolerated only during time-0 settle.
--  . If meta values persist after time 0, simulation fails immediately because
--    this indicates a real upstream bug in residual or estimate generation.
--  . During meta startup, the output defaults deterministically to SD_ZERO to
--    avoid uncontrolled X propagation.
--
--  FPGA Implementation Note
--  . Meta detection and threshold assertions are excluded from synthesis.
--    Therefore, the synthesized hardware consists only of signed comparisons
--    and output selection logic, with no unnecessary LUT overhead for meta
--    filtering.
--
--  Integration Note
--  . Correctness of this module depends on v_hat being formed consistently with
--    the multiplier recurrence and scaling model. If the multiplier core uses
--    extended-precision residuals, v_hat should be extracted from that same
--    domain to preserve selector correctness.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_digit_select_r2 is
  port (
    v_hat   : in  v_hat_t;      -- signed estimate (scaled by 2^t)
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
    vh_s   := v_hat;
    clean  := true;

    -- Default deterministic output
    p_digit <= SD_ZERO;

    -- =========================
    -- Simulation-only checking
    -- =========================
    -- synthesis translate_off
    clean := is_01_only(vh_slv);

    if not clean then
      -- Ignore time-0 / first-delta settle silently.
      -- Fail only if meta persists into active simulation.
      if now > 0 ps then
        assert false
          report "msdf_mul_digit_select_r2: v_hat contains meta (U/X/Z) after t=0 -> REAL upstream bug."
          severity failure;
      end if;
    end if;

    -- SELM thresholds sanity
    assert (SELM_NEG_MIN_S <= SELM_NEG_MAX_S) and
           (SELM_ZERO_MIN_S <= SELM_ZERO_MAX_S) and
           (SELM_POS_MIN_S <= SELM_POS_MAX_S)
      report "msdf_mul_digit_select_r2: bad SELM thresholds (ordering)."
      severity failure;

    assert (SELM_NEG_MIN_S = V_HAT_MIN_S) and
           (SELM_POS_MAX_S = V_HAT_MAX_S)
      report "msdf_mul_digit_select_r2: thresholds not clipped to representable v_hat range."
      severity failure;

    assert (SELM_NEG_MAX_S + 1 = SELM_ZERO_MIN_S) and
           (SELM_ZERO_MAX_S + 1 = SELM_POS_MIN_S)
      report "msdf_mul_digit_select_r2: SELM ranges are not contiguous."
      severity failure;
    -- synthesis translate_on

    -- =========================
    -- Functional selection
    -- Synthesized hardware is only the comparator network.
    -- =========================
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
      -- synthesis translate_off
      -- This path should be unreachable for a clean, representable v_hat.
      if clean then
        assert false
          report "msdf_mul_digit_select_r2: v_hat fell outside SELM ranges (impossible)."
          severity failure;
      end if;
      -- synthesis translate_on

      p_digit <= SD_ZERO;
    end if;

  end process;
end architecture;