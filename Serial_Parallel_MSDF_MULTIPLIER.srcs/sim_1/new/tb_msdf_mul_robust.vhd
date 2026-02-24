-- ============================================================================
--  File        : tb_msdf_mul_robust.vhd
--  Project     : Radix-2 MSDF Online Multiplier (Serial-Parallel Const-Operand)
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado XSim
--
--  Purpose
--  . Directed sanity/regression test for the serial-parallel multiplier core
--    new_msdf_core_seq_r2_dbg_clean (serial MSDF digit stream × parallel constant).
--  . Drives a canonical MSDF digit stream for a real-valued X using remainder-
--    doubling with thresholds ±0.5 (digits ∈ {−1,0,+1}).
--  . Programs the constant operand Y as fixed-point w_fixed_t (QW_FRAC_BITS),
--    and computes the expected product using the quantized Y (y_q).
--  . Reconstructs the product from the DUT output digits using fractional weights
--    (2^-1, 2^-2, ...) and checks |actual − expected| < ERROR_TOLERANCE.
--
--  Theory Context (uploaded references)
--  . Online multiplication recurrence uses v = 2w + E, p = SELM(v̂), w_next = v − p.
--    The output stream has an online delay δ (first δ accepted steps produce no
--    output digits), then produces one digit per accepted step thereafter.
--  . SELM intervals for radix-2 multipliers are commonly:
--      +1 for 1/2 ≤ v̂ ≤ 7/4, 0 for −1/2 ≤ v̂ ≤ 1/4, −1 for −2 ≤ v̂ ≤ −3/4.
--
--  Current Limitations (important to record honestly)
--  . No stall coverage: ce is held '1' and in_valid is held '1' during streaming.
--    This TB does not verify timing/contract robustness under stalls.
--  . Online-delay contract is not asserted explicitly (no out_valid before δ, etc.).
--  . ERROR_TOLERANCE is intentionally loose; y quantization is already included
--    in expected_res via y_q, so TOL_YQ is conservative.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use ieee.std_logic_textio.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_robust is
end entity;

architecture sim of tb_msdf_mul_robust is

  constant CLK_PERIOD : time := 10 ns;

  constant OUT_DIGITS : integer := 16;
  constant IN_DIGITS  : integer := OUT_DIGITS + ONLINE_DELAY_MUL + 2;

  -- tolerance ~= output truncation + weight quantization
  constant TOL_DIGITS : real := 4.0 * (2.0 ** (-real(OUT_DIGITS)));
  constant TOL_YQ     : real := 2.0 ** (-real(W_FRAC_BITS));
  constant ERROR_TOLERANCE : real := TOL_DIGITS + TOL_YQ;

  signal clk         : std_logic := '0';
  signal rst_n       : std_logic := '0';
  signal ce          : std_logic := '1';

  signal x_digit_in  : sd_digit_t := SD_ZERO;
  signal y_vector_in : w_fixed_t  := (others => '0');
  signal in_valid    : std_logic  := '0';

  signal p_digit_out : sd_digit_t;
  signal out_valid   : std_logic;

  signal sim_done : boolean := false;

begin

  dut : entity work.new_msdf_core_seq_r2_dbg_clean
    port map (
      clk           => clk,
      rst_n         => rst_n,
      ce            => ce,
      x_digit_in    => x_digit_in,
      y_vector_in   => y_vector_in,
      in_valid      => in_valid,
      p_digit_out   => p_digit_out,
      out_valid     => out_valid,
      dbg_w_reg     => open,
      dbg_w_next    => open,
      dbg_h1_term   => open,
      dbg_v_term    => open,
      dbg_v_hat     => open,
      dbg_p_raw     => open,
      dbg_init_mode => open
    );

  -- clock
  process
  begin
    while not sim_done loop
      clk <= '0'; wait for CLK_PERIOD/2;
      clk <= '1'; wait for CLK_PERIOD/2;
    end loop;
    wait;
  end process;

  process
    variable l : line;

    function real_to_wfixed(val : real) return w_fixed_t is
      variable scaled : integer;
    begin
      scaled := integer(val * real(2**W_FRAC_BITS)); -- trunc toward 0
      return to_signed(scaled, W_TOTAL_BITS);
    end function;

    function wf_to_real_val(x : w_fixed_t) return real is
    begin
      return real(to_integer(x)) / real(2**W_FRAC_BITS);
    end function;

    procedure reset_dut is
    begin
      rst_n <= '0';
      in_valid <= '0';
      x_digit_in <= SD_ZERO;
      y_vector_in <= (others => '0');
      wait for CLK_PERIOD*2;
      rst_n <= '1';
      wait for CLK_PERIOD*2;
    end procedure;

    procedure run_test_case(desc : string; x_val : real; y_val : real) is
      variable expected_res : real;
      variable actual_res   : real := 0.0;

      variable digit_wgt    : real := 0.5;
      variable rem_x        : real;
      variable d_int        : integer;
      variable out_int      : integer;

      variable out_cnt      : integer := 0;
      variable flush_guard  : integer := 0;

      -- IMPORTANT: compute quantized Y from a VARIABLE, not signal
      variable y_w          : w_fixed_t;
      variable y_q          : real;

      variable abs_err      : real;
    begin
      write(l, string'("------------------------------------------------")); writeline(output, l);
      write(l, string'("TEST: ") & desc); writeline(output, l);
      write(l, string'("   Inputs: X=") & real'image(x_val) & string'(" | Y=") & real'image(y_val)); writeline(output, l);

      reset_dut;

      -- set static weight (quantized) deterministically
      y_w := real_to_wfixed(y_val);
      y_vector_in <= y_w;
      wait for 0 ns;  -- allow delta update (not strictly required since y_q uses y_w)

      y_q := wf_to_real_val(y_w);
      expected_res := x_val * y_q;

      -- start streaming
      rem_x := x_val;
      actual_res := 0.0;
      digit_wgt := 0.5;
      out_cnt := 0;

      -- feed enough input digits to produce OUT_DIGITS outputs
      for i in 1 to IN_DIGITS loop

        -- drive inputs BEFORE edge
        if rem_x >= 0.5 then
          d_int := 1;
        elsif rem_x <= -0.5 then
          d_int := -1;
        else
          d_int := 0;
        end if;

        x_digit_in <= int_to_sd_digit(d_int);
        in_valid   <= '1';

        wait until rising_edge(clk);
        wait for 1 ns;

        if out_valid = '1' then
          out_int := sd_to_integer(p_digit_out);
          actual_res := actual_res + (real(out_int) * digit_wgt);
          digit_wgt := digit_wgt / 2.0;
          out_cnt := out_cnt + 1;
          exit when out_cnt = OUT_DIGITS;
        end if;

        rem_x := 2.0 * rem_x - real(d_int);
      end loop;

      -- stop feeding and flush until we have OUT_DIGITS outputs
      in_valid <= '0';
      flush_guard := 0;

      while out_cnt < OUT_DIGITS loop
        flush_guard := flush_guard + 1;
        assert flush_guard < 400
          report "TB timeout: did not receive enough output digits."
          severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;

        if out_valid = '1' then
          out_int := sd_to_integer(p_digit_out);
          actual_res := actual_res + (real(out_int) * digit_wgt);
          digit_wgt := digit_wgt / 2.0;
          out_cnt := out_cnt + 1;
        end if;
      end loop;

      abs_err := abs(actual_res - expected_res);

      write(l, string'("   Y_quant=") & real'image(y_q)); writeline(output, l);
      write(l, string'("   Result: Expected=") & real'image(expected_res) &
               string'(" | Actual=") & real'image(actual_res)); writeline(output, l);
      write(l, string'("   Error:  ") & real'image(abs_err) &
               string'(" | Tol=") & real'image(ERROR_TOLERANCE));

      if abs_err < ERROR_TOLERANCE then
        write(l, string'(" -> [PASS]"));
      else
        write(l, string'(" -> [FAIL] ***"));
      end if;
      writeline(output, l);

      assert abs_err < ERROR_TOLERANCE
        report "TB FAIL: " & desc & " abs_err=" & real'image(abs_err)
        severity failure;

    end procedure;

  begin
    wait for CLK_PERIOD;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("   MSDF SERIAL-PARALLEL VERIFICATION (PREC FIX)    ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("OUT_DIGITS=") & integer'image(OUT_DIGITS) &
             string'(" IN_DIGITS=") & integer'image(IN_DIGITS) &
             string'(" TOL=") & real'image(ERROR_TOLERANCE)); writeline(output, l);

    run_test_case("Standard Pos*Pos", 0.5, 0.5);
    run_test_case("Standard Pos*Neg", 0.75, -0.5);
    run_test_case("Double Negative", -0.5, -0.5);
    run_test_case("Zero Input (X=0)", 0.0, 0.8);
    run_test_case("Zero Weight (Y=0)", 0.5, 0.0);
    run_test_case("Small Precision", 0.125, 0.125);
    run_test_case("Max Range", 0.9, 0.9);

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("   TEST SUITE COMPLETE                            ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);

    sim_done <= true;
    wait;
  end process;

end architecture;