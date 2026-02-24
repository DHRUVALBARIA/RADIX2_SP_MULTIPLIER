-- ============================================================================
--  File        : tb_msdf_mul_random_10k.vhd
--  Project     : Radix-2 MSDF Online Multiplier (Serial-Parallel Const-Operand)
--  Target      : Xilinx Zynq-7020 (PYNQ-Z2) / Vivado XSim
--
--  Purpose
--  . Random regression (10k cases) for new_msdf_core_seq_r2_dbg_clean.
--  . Drives a canonical MSDF digit stream for X (digits in {−1,0,+1}) generated
--    by remainder-doubling with thresholds ±0.5.
--  . Programs constant operand Y as fixed-point w_fixed_t (QW_FRAC_BITS) and
--    computes expected result using quantized y_q.
--  . Reconstructs x_q from the *actual digits driven* and compares:
--      actual_product_digits  vs  (x_q * y_q)
--    within a conservative tolerance bound.
--
--  Theory Context (uploaded references)
--  . Online arithmetic produces output digits MSDF-first after an online delay δ,
--    and thereafter can produce one digit per accepted step in the recurrence.
--  . Radix-2 multiplier digit selection uses a SELM function based on a truncated
--    estimate v_hat containing integer bits and t fractional bits; classic SELM
--    intervals for δ=3, t=2 are documented in the literature.
--
--  What this TB verifies
--  . Numeric correctness for 16 collected output digits over 10,000 random cases,
--    using the quantized Y and the reconstructed input stream x_q.
--
--  Known limitations (must be stated honestly)
--  . No stall/backpressure coverage: ce='1' and in_valid='1' continuously during
--    each case, so accepted-step contract under stalls is not verified.
--  . No explicit online-delay timing assertions (e.g., no out_valid before δ,
--    and mandatory out_valid per accepted step after init). A DUT with timing
--    defects could potentially still pass by running extra cycles.
--  . ERROR_TOL is conservative; expected uses y_q already, so TOL_YQ double-counts
--    weight quantization.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;
use ieee.std_logic_textio.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_random_10k is
end entity;

architecture sim of tb_msdf_mul_random_10k is

  constant CLK_PERIOD : time := 10 ns;

  constant OUT_DIGITS : integer := 16;

  -- Tolerance ~= output truncation + Y quantization (conservative)
  constant TOL_DIGITS : real := 4.0 * (2.0 ** (-real(OUT_DIGITS)));
  constant TOL_YQ     : real := 2.0 ** (-real(W_FRAC_BITS));
  constant ERROR_TOL  : real := TOL_DIGITS + TOL_YQ;

  constant NUM_TESTS  : integer := 10000;

  signal clk         : std_logic := '0';
  signal rst_n       : std_logic := '0';
  signal ce          : std_logic := '1';

  signal x_digit_in  : sd_digit_t := SD_ZERO;
  signal y_vector_in : w_fixed_t  := (others => '0');
  signal in_valid    : std_logic  := '0';

  signal p_digit_out : sd_digit_t;
  signal out_valid   : std_logic;

  signal sim_done    : boolean := false;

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

    -- deterministic RNG seeds
    variable seed1 : positive := 12345;
    variable seed2 : positive := 67891;

    procedure rand_u01(r : out real) is
    begin
      uniform(seed1, seed2, r); -- r in [0,1)
    end procedure;

    function clamp_real(x, lo, hi : real) return real is
    begin
      if x < lo then return lo;
      elsif x > hi then return hi;
      else return x;
      end if;
    end function;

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

    procedure run_case(case_id : integer; x_in_r : real; y_in_r : real) is
      -- input / expected
      variable x_val    : real;
      variable y_val    : real;
      variable y_w      : w_fixed_t;
      variable y_q      : real;
      variable x_q      : real := 0.0;  -- reconstructed from fed digits
      variable expected : real;

      -- digit gen / recon
      variable rem_x    : real;
      variable d_int    : integer;

      variable x_wgt    : real := 0.5;

      variable actual   : real := 0.0;
      variable p_wgt    : real := 0.5;

      variable out_cnt  : integer := 0;
      variable out_int  : integer;

      variable abs_err  : real;
      variable guard    : integer := 0;

      -- Keep x,y away from exactly +/-1
      constant EPS : real := 2.0 ** (-real(W_FRAC_BITS)); -- ~1 LSB
    begin
      reset_dut;

      x_val := clamp_real(x_in_r, -1.0 + 4.0*EPS, 1.0 - 4.0*EPS);
      y_val := clamp_real(y_in_r, -1.0 + 4.0*EPS, 1.0 - 4.0*EPS);

      y_w := real_to_wfixed(y_val);
      y_vector_in <= y_w;
      y_q := wf_to_real_val(y_w);

      rem_x   := x_val;
      x_q     := 0.0;
      x_wgt   := 0.5;

      actual  := 0.0;
      p_wgt   := 0.5;
      out_cnt := 0;

      -- Stream until we capture OUT_DIGITS output digits
      -- No stalls here: ce=1, in_valid=1 always.
      in_valid <= '1';
      ce <= '1';

      while out_cnt < OUT_DIGITS loop
        guard := guard + 1;
        assert guard < 5000
          report "TB timeout: case " & integer'image(case_id) & " did not produce enough outputs."
          severity failure;

        -- generate next x digit from remainder (MSD-first)
        if rem_x >= 0.5 then
          d_int := 1;
        elsif rem_x <= -0.5 then
          d_int := -1;
        else
          d_int := 0;
        end if;

        x_digit_in <= int_to_sd_digit(d_int);

        -- tick
        wait until rising_edge(clk);
        wait for 1 ns;

        -- accepted step (always true here)
        x_q   := x_q + real(d_int) * x_wgt;
        x_wgt := x_wgt / 2.0;
        rem_x := 2.0 * rem_x - real(d_int);

        if out_valid = '1' then
          out_int := sd_to_integer(p_digit_out);
          actual  := actual + real(out_int) * p_wgt;
          p_wgt   := p_wgt / 2.0;
          out_cnt := out_cnt + 1;
        end if;
      end loop;

      in_valid <= '0';
      x_digit_in <= SD_ZERO;

      expected := x_q * y_q;
      abs_err  := abs(actual - expected);

      if abs_err >= ERROR_TOL then
        write(l, string'("FAIL case ") & integer'image(case_id)); writeline(output, l);
        write(l, string'("  x_val=") & real'image(x_val) & string'(" y_val=") & real'image(y_val)); writeline(output, l);
        write(l, string'("  y_q=") & real'image(y_q) & string'(" x_q=") & real'image(x_q)); writeline(output, l);
        write(l, string'("  expected=") & real'image(expected) & string'(" actual=") & real'image(actual)); writeline(output, l);
        write(l, string'("  abs_err=") & real'image(abs_err) & string'(" tol=") & real'image(ERROR_TOL)); writeline(output, l);
        assert false report "TB FAIL: random regression mismatch" severity failure;
      end if;
    end procedure;

    -- stats
    variable pass_cnt : integer := 0;
    variable worst_e  : real := 0.0;

    variable r1, r2 : real;
    variable x_r, y_r : real;

    -- quick directed sanity
    procedure run_directed(desc : string; x_val : real; y_val : real) is
      variable before_worst : real;
    begin
      before_worst := worst_e;
      run_case(-1, x_val, y_val);
      -- worst tracking for directed not necessary, but keep consistent
      worst_e := before_worst;
      write(l, string'("PASS directed: ") & desc); writeline(output, l);
    end procedure;

  begin
    wait for CLK_PERIOD;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("  TB: MSDF SERIAL-PARALLEL RANDOM REGRESSION 10k   ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("OUT_DIGITS=") & integer'image(OUT_DIGITS) &
             string'(" W_FRAC_BITS=") & integer'image(W_FRAC_BITS) &
             string'(" TOL=") & real'image(ERROR_TOL)); writeline(output, l);

    -- minimal directed checks
    run_directed("0.5 * 0.5", 0.5, 0.5);
    run_directed("0.75 * -0.5", 0.75, -0.5);
    run_directed("-0.5 * -0.5", -0.5, -0.5);

    -- random regression
    for i in 1 to NUM_TESTS loop
      rand_u01(r1);
      rand_u01(r2);

      -- map to (-1,1)
      x_r := (2.0 * r1) - 1.0;
      y_r := (2.0 * r2) - 1.0;

      run_case(i, x_r, y_r);
      pass_cnt := pass_cnt + 1;

      -- lightweight progress marker every 1000
      if (i mod 1000) = 0 then
        write(l, string'("...passed ") & integer'image(i)); writeline(output, l);
      end if;
    end loop;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("TB PASSED: random regression cases=") & integer'image(pass_cnt)); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);

    sim_done <= true;
    wait;
  end process;

end architecture;