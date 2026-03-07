-- ============================================================================
--  File        : msdf_mul_sp_term_gen.vhd
--  Project     : Radix-2 MSDF Online Arithmetic - Serial-Parallel Multiplier
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado
--
--  Purpose
--  . Generates the constant-operand recurrence term used by the radix-2
--    serial-parallel online multiplier.
--  . Implements, in extended precision:
--        E_out = (x_digit_in * Y_const) * 2^(-DELTA)
--    where x_digit_in ∈ {-1,0,+1} and Y_const is provided in fixed-point form.
--
--  Theory / Architectural Alignment
--  . In the serial-parallel online multiplier, one operand is received serially
--    in MSDF form and the other operand is a constant available in parallel.
--  . The residual recurrence includes a term of the form:
--        (x * Y) * r^(-delta)
--    which this block generates for the current input digit.
--  . DELTA is tied to ONLINE_DELAY_MUL from the shared package. For the current
--    serial-parallel implementation, this is expected to be delta = 2.
--
--  Numeric Representation
--  . y_vector_in uses base fixed-point format w_fixed_t, scaled by 2^W_FRAC_BITS.
--  . w_to_ext converts the operand to extended precision w_ext_t, scaled by
--    2^EXT_FRAC_BITS, without changing the represented real value.
--  . Division by 2^DELTA is performed by div_pow2_trunc0_any(...), i.e. with
--    truncation toward zero rather than arithmetic-floor rounding for negatives.
--
--  Functional Contract
--  Inputs:
--    . x_digit_in  : current serial signed digit in {-1,0,+1}
--    . y_vector_in : constant operand / weight in base fixed-point format
--  Outputs:
--    . E_out       : scaled EXT-domain recurrence contribution
--  . Purely combinational implementation.
--
--  Simulation / Verification Policy
--  . Illegal or meta-valued signed digits are tolerated only during time-0
--    settle. If they persist after t=0, simulation fails immediately.
--  . For legal digits, the block produces:
--      +w_to_ext(Y)/2^DELTA, -w_to_ext(Y)/2^DELTA, or 0.
--
--  FPGA Implementation Notes
--  . The synthesized functional datapath decodes the input digit directly and
--    does not require synthesized meta/legality logic.
--  . If this block is replicated in lane arrays or used on a critical path,
--    registering E_out in the caller may improve timing closure.
--
--  Integration Note
--  . The divide-by-2^DELTA rounding policy used here must remain consistent with
--    the rest of the multiplier recurrence path to avoid systematic residual
--    bias from mixed rounding modes.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_sp_term_gen is
  port (
    x_digit_in  : in  sd_digit_t;  -- serial signed digit {-1,0,+1}
    y_vector_in : in  w_fixed_t;   -- constant operand / weight in base precision
    E_out       : out w_ext_t      -- EXT precision recurrence term
  );
end entity;

architecture rtl of msdf_mul_sp_term_gen is
  constant DELTA : natural := ONLINE_DELAY_MUL;
begin
  comb : process(x_digit_in, y_vector_in)
    variable x_slv    : std_logic_vector(1 downto 0);
    variable x_clean  : boolean;
    variable y_ext    : w_ext_t;
    variable term_ext : w_ext_t;
  begin
    x_slv    := std_logic_vector(x_digit_in);
    x_clean  := true;
    y_ext    := w_to_ext(y_vector_in);
    term_ext := W_EXT_ZERO;

    -- =========================
    -- Simulation-only checking
    -- =========================
    -- synthesis translate_off
    x_clean := is_valid_sd_digit(x_digit_in);

    if (now > 0 ps) and (not x_clean) then
      assert false
        report "msdf_mul_sp_term_gen: x_digit_in is meta/illegal after t=0."
        severity failure;
    end if;
    -- synthesis translate_on

    -- =========================
    -- Functional selection
    -- Synthesized hardware decodes the digit directly.
    -- =========================
    case x_slv is
      when "01" =>   -- +1
        term_ext := y_ext;

      when "11" =>   -- -1
        term_ext := -y_ext;

      when others => -- 0, illegal, or meta
        term_ext := W_EXT_ZERO;
    end case;

    -- Apply r^(-delta) numerically while keeping EXT scaling.
    E_out <= w_ext_t(div_pow2_trunc0_any(term_ext, DELTA));
  end process;
end architecture;