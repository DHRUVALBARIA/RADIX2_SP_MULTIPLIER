-- ============================================================================
--  File        : msdf_mul_sp_term_gen.vhd
--  Project     : Radix-2 MSDF Online Arithmetic (Serial-Parallel / Const-Operand)
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado
--
--  Purpose
--  . Generate the scaled recurrence term contributed by a serial MSDF digit
--    multiplying a constant operand available in parallel.
--  . Implements, in extended precision:
--      E_out = (x_digit_in * Y_const) * 2^(-DELTA)
--    where x_digit_in ∈ {−1,0,+1} and Y_const is provided as fixed-point.
--
--  Theoretical Context (from uploaded references)
--  . In a radix-2 serial-parallel online multiplier, one operand is received
--    serially (MSDF) and the other is a constant available in parallel. The
--    residual recurrence includes a term of the form (x ⋅ Y) r^(−δ). This block
--    generates that scaled term for the current input digit. 【Low_Latency.pdf】
--
--  Numeric Representation
--  . y_vector_in uses base fixed-point w_fixed_t (scaled by 2^W_FRAC_BITS).
--  . w_to_ext converts to extended precision w_ext_t (scaled by 2^EXT_FRAC_BITS)
--    without changing the represented real value.
--  . Division by 2^DELTA uses truncation-toward-zero (div_pow2_trunc0_any),
--    which differs from arithmetic shift-right floor for negative values.
--
--  Verification/Simulation Policy
--  . Input digit legality is checked via is_valid_sd_digit.
--  . Meta/illegal digits are tolerated at time 0 (delta settle), but cause a
--    simulation failure if observed after t=0.
--
--  FPGA Implementation Notes
--  . This is purely combinational; if used in high-fanout or replicated lane
--    arrays, consider registering E_out in the caller for timing closure.
--  . Digit legality checks are synthesizable unless isolated under translate_off;
--    for large arrays they can be removed in synthesis if upstream guarantees
--    legal digits.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_sp_term_gen is
  port (
    x_digit_in  : in  sd_digit_t;  -- serial digit
    y_vector_in : in  w_fixed_t;   -- static weight in base precision
    E_out       : out w_ext_t      -- EXT precision term
  );
end entity;

architecture rtl of msdf_mul_sp_term_gen is
  constant DELTA : natural := ONLINE_DELAY_MUL;
begin
  process(x_digit_in, y_vector_in)
    variable y_ext      : w_ext_t;
    variable term_ext   : w_ext_t;
    variable x_clean    : boolean;
    variable x_i        : integer;
  begin
    y_ext    := w_to_ext(y_vector_in);
    term_ext := W_EXT_ZERO;

    -- Avoid calling strict sd_to_integer unless digit is clean+legal
    x_clean := is_valid_sd_digit(x_digit_in);

    -- synthesis translate_off
    if (now > 0 ps) and (not x_clean) then
      assert false
        report "msdf_mul_sp_term_gen: x_digit_in is meta/illegal after t=0."
        severity failure;
    end if;
    -- synthesis translate_on

    if x_clean then
      x_i := sd_to_integer(x_digit_in);
      case x_i is
        when  1 => term_ext :=  y_ext;
        when -1 => term_ext := -y_ext;
        when others => term_ext := W_EXT_ZERO;
      end case;
    else
      term_ext := W_EXT_ZERO;
    end if;

    -- Apply r^-delta as numeric division; keep EXT scale.
    E_out <= w_ext_t(div_pow2_trunc0_any(term_ext, DELTA));
  end process;
end architecture;