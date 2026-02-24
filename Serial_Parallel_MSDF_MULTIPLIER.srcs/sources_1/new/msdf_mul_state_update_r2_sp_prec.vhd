-- ============================================================================
--  File        : msdf_mul_state_update_r2_sp_prec.vhd
--  Project     : Radix-2 MSDF Online Multiplier (Extended-Precision Recurrence)
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado
--
--  Purpose
--  . Implements the core online-multiplier recurrence step in extended precision:
--      v[j]      = 2*w[j] + E[j]
--      p_{j+1}   = SELM( v̂[j] )     (selection on truncated estimate)
--      w[j+1]    = v[j] − p_{j+1]
--  . Uses EXT fixed-point (w_ext_t/v_ext_t) to reduce repeated truncation loss
--    compared to base precision recurrence.
--
--  Theoretical Reference (uploaded PDFs)
--  . Ercegovac/Lang radix-2 online multiplication algorithm shows:
--      v[j] = 2w[j] + H1*2^{-δ},  p_{j+1}=SELM( v̂[j] ),  w[j+1]=v[j]-p_{j+1}.
--    (Figure 9.13, Digital Arithmetic Ch.9 slides.)
--  . Low_Latency.pdf provides the SELM interval form for radix-2 multipliers and
--    states selection is based on integer bits plus t fractional bits of v̂.
--
--  Interface/Contract
--  Inputs:
--    . W_in_ext  : current residual w[j] in EXT scale (2^EXT_FRAC_BITS)
--    . E_in_ext  : recurrence excitation term E[j] in EXT scale
--    . init_mode : when '1' => initialization behavior (force p=0, w_next=v)
--  Outputs:
--    . W_out_ext : updated residual w[j+1] in EXT scale
--    . V_out_ext : debug visibility of v[j] in EXT scale
--    . v_hat     : debug visibility of v̂[j] used by SELM (TOP_V_BITS)
--    . p_digit   : selected digit p_{j+1} in {−1,0,+1} (forced 0 in init_mode)
--
--  Verification/Simulation Policy
--  . Simulation-only asserts check:
--    . overflow in v=2*w+E and w_next=v−p when truncating wide sums
--    . meta/illegal init_mode after time 0
--    . meta/illegal p_raw after time 0 (should not occur if selector is correct)
--
--  FPGA Implementation Notes (important for lane arrays / accelerators)
--  . This architecture uses signal v_hat_s feeding a combinational digit-select
--    entity and re-enters the same combinational process via p_raw. This settles
--    in delta cycles in simulation; TBs must sample after delta-settle.
--  . Legality/meta gating (is_valid_sd_digit) is synthesizable unless isolated;
--    for multi-lane arrays it should be excluded from synthesis if upstream
--    guarantees legal digits.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.msdf_mul_pkg_r2_core.all;

entity msdf_mul_state_update_r2_sp_prec is
  port (
    W_in_ext  : in  w_ext_t;
    E_in_ext  : in  w_ext_t;
    init_mode : in  std_logic;

    W_out_ext : out w_ext_t;

    V_out_ext : out v_ext_t;  -- for debug
    v_hat     : out v_hat_t;
    p_digit   : out sd_digit_t
  );
end entity;

architecture rtl of msdf_mul_state_update_r2_sp_prec is
  signal v_ext   : v_ext_t   := W_EXT_ZERO;
  signal v_hat_s : v_hat_t   := (others => '0');
  signal p_raw   : sd_digit_t := SD_ZERO;
begin

  -- v_hat drives existing SELM digit select
  v_hat <= v_hat_s;

  u_digit_select : entity work.msdf_mul_digit_select_r2
    port map (
      v_hat   => v_hat_s,
      p_digit => p_raw
    );

  comb : process(W_in_ext, E_in_ext, init_mode, p_raw)
    variable v_wide   : signed(EXT_TOTAL_BITS downto 0);
    variable v_calc   : v_ext_t;
    variable p_use    : sd_digit_t;
    variable p_ext    : w_ext_t;
    variable w_wide   : signed(EXT_TOTAL_BITS downto 0);
    variable w_next   : w_ext_t;

    variable init_clean : boolean;
    variable init_zero  : boolean;
    variable p_clean    : boolean;
  begin
    -- compute v = 2*w + E in EXT
    v_wide := shift_left(resize(W_in_ext, EXT_TOTAL_BITS+1), 1) +
              resize(E_in_ext, EXT_TOTAL_BITS+1);
    v_calc := resize(v_wide, EXT_TOTAL_BITS);

    -- synthesis translate_off
    assert v_wide(EXT_TOTAL_BITS) = v_calc(EXT_TOTAL_BITS-1)
      report "msdf_mul_state_update_r2_sp_prec: OVERFLOW in v=2*w+E (EXT)."
      severity failure;
    -- synthesis translate_on

    v_ext   <= v_calc;
    V_out_ext <= v_calc;
    v_hat_s <= vext_to_vhat(v_calc);

    -- defaults: init behavior (p=0, w_next=v)
    p_use  := SD_ZERO;
    w_next := v_calc;

    init_clean := (init_mode = '0') or (init_mode = '1');
    init_zero  := (init_mode = '0');

    p_clean := is_valid_sd_digit(p_raw); -- includes meta check

    -- synthesis translate_off
    if (now > 0 ps) and (not init_clean) then
      assert false
        report "msdf_mul_state_update_r2_sp_prec: init_mode meta after t=0."
        severity failure;
    end if;

    if (now > 0 ps) and init_zero and (not p_clean) then
      assert false
        report "msdf_mul_state_update_r2_sp_prec: p_raw meta/illegal after t=0."
        severity failure;
    end if;
    -- synthesis translate_on

    if init_zero then
      if p_clean then
        p_use := p_raw;
      else
        p_use := SD_ZERO;
      end if;

      p_ext := sd_to_ext_fixed(p_use);

      w_wide := resize(v_calc, EXT_TOTAL_BITS+1) - resize(p_ext, EXT_TOTAL_BITS+1);
      w_next := resize(w_wide, EXT_TOTAL_BITS);

      -- synthesis translate_off
      assert w_wide(EXT_TOTAL_BITS) = w_next(EXT_TOTAL_BITS-1)
        report "msdf_mul_state_update_r2_sp_prec: OVERFLOW in w_next=v-p (EXT)."
        severity failure;
      -- synthesis translate_on
    end if;

    p_digit   <= p_use;
    W_out_ext <= w_next;
  end process;

end architecture;