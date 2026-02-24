-- ============================================================================
--  File        : tb_msdf_mul_sp_sweep_stall.vhd
--  Project     : Radix-2 MSDF Serial-Parallel Online Multiplier (Const-Operand)
--  Tool/Target : Vivado XSim / Xilinx Zynq-7020 (PYNQ-Z2)
--
--  DUT
--  . new_msdf_core_seq_r2_dbg_clean
--      . Accepted step: (ce='1' AND in_valid='1')
--      . Serial MSDF digit input x_digit_in ∈ {−1,0,+1}
--      . Parallel constant operand y_vector_in (QW_FRAC_BITS)
--      . Online delay configured by ONLINE_DELAY_MUL (project uses δ=3)
--
--  Purpose
--  . Combined stress + precision sweep TB:
--    A) Stall torture:
--       . Random ce stalls, random in_valid bubbles
--       . Probabilistic long stalls (LONG_STALL_LEN cycles)
--       . Per-case watchdog timeout (CASE_CYCLE_TIMEOUT)
--    B) Precision sweep:
--       . OUT_DIGITS ∈ {8,16,24}
--       . NUM_RANDOM_CASES randomized cases per OUT_DIGITS point
--
--  Scoreboard
--  . Inputs x and y are generated as Q12 dyadic rationals (integer scaled by 2^W_FRAC_BITS).
--  . Expected result: expected = x_real * y_real (both quantized).
--  . Actual result: reconstructed from the first OUT_DIGITS output digits using weights 2^-k.
--  . Numeric pass condition: |actual − expected| ≤ tol(outd),
--      tol(outd) = 4*2^(-outd) + 2^(-W_FRAC_BITS)  (conservative)
--
--  PASS Criteria (enforced by this TB)
--  . No deadlock: each case completes within CASE_CYCLE_TIMEOUT.
--  . Output legality: whenever out_valid='1', p_digit_out is a legal signed digit.
--  . Numeric bound: all directed and random cases satisfy |actual−expected| ≤ tol(outd).
--
--  Known Limitations (must be stated honestly)
--  . Does not explicitly assert the strict online-delay timing contract:
--      . no out_valid during first δ accepted steps
--      . out_valid on every accepted step after init
--      . out_pulses = accepted_steps − δ
--    It collects digits until OUT_DIGITS are observed.
--  . PRNG uses integer arithmetic that may overflow on some VHDL toolchains; using
--    xorshift on unsigned(31:0) is safer and more portable.
-- ============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_sp_sweep_stall is
end entity;

architecture sim of tb_msdf_mul_sp_sweep_stall is

  constant CLK_PERIOD : time := 10 ns;

  -- Random regression size per OUT_DIGITS point
  constant NUM_RANDOM_CASES : integer := 5000;

  -- Stall behavior knobs
  constant CE_STALL_MOD      : integer := 7;    -- ~1/7 cycles ce=0
  constant INBUBBLE_MOD      : integer := 6;    -- ~1/6 opportunities in_valid=0 (when ce=1)
  constant LONG_STALL_MOD    : integer := 233;  -- ~1/233 chance to start long stall
  constant LONG_STALL_LEN    : integer := 50;   -- 50-cycle stall

  -- Input margin beyond OUT_DIGITS + delta
  constant IN_MARGIN : integer := 2;

  -- Timeout so TB never hangs forever
  constant CASE_CYCLE_TIMEOUT : integer := 200000;

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  signal ce       : std_logic := '1';
  signal in_valid : std_logic := '0';

  signal x_digit_in  : sd_digit_t := SD_ZERO;
  signal y_vector_in : w_fixed_t  := (others => '0');

  signal p_digit_out : sd_digit_t;
  signal out_valid   : std_logic;

  signal sim_done : boolean := false;

begin

  -- DUT instance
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

  -- Clock generator
  clk_gen : process
  begin
    while not sim_done loop
      clk <= '0'; wait for CLK_PERIOD/2;
      clk <= '1'; wait for CLK_PERIOD/2;
    end loop;
    wait;
  end process;

  -- Main stimulus + checks
  stim : process
    variable l : line;

    constant ONE_I  : integer := 2**W_FRAC_BITS;
    constant HALF_I : integer := 2**(W_FRAC_BITS-1);

    -- helper: 2^n in real
    function pow2_real(n : integer) return real is
      variable r : real := 1.0;
      variable i : integer;
    begin
      if n <= 0 then
        return 1.0;
      end if;
      for i in 1 to n loop
        r := r * 2.0;
      end loop;
      return r;
    end function;

    -- deterministic PRNG
    function next_seed(s : integer) return integer is
      variable t : integer;
    begin
      t := (s * 1103515245 + 12345) mod 2147483647;
      if t < 0 then t := -t; end if;
      return t;
    end function;

    function abs_r(x : real) return real is
    begin
      if x < 0.0 then return -x; else return x; end if;
    end function;

    function clamp_unit_i(v : integer) return integer is
      constant LO_I : integer := -ONE_I + 1;
      constant HI_I : integer :=  ONE_I - 1;
    begin
      if v < LO_I then return LO_I;
      elsif v > HI_I then return HI_I;
      else return v;
      end if;
    end function;

    function i_to_real_unit(v : integer) return real is
    begin
      return real(v) / real(ONE_I);
    end function;

    function tol_for_outdigits(outd : integer) return real is
      -- Conservative tolerance:
      --   output truncation ~ 4*2^-outd
      --   plus fixed-point fractional LSB ~ 2^-W_FRAC_BITS
      variable t_digits : real;
      variable t_fp     : real;
    begin
      t_digits := 4.0 / pow2_real(outd);
      t_fp     := 1.0 / pow2_real(W_FRAC_BITS);
      return t_digits + t_fp;
    end function;

    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns;
    end procedure;

    procedure reset_dut is
    begin
      rst_n <= '0';
      ce <= '1';
      in_valid <= '0';
      x_digit_in <= SD_ZERO;
      y_vector_in <= (others => '0');
      tick; tick;
      rst_n <= '1';
      tick; tick;
    end procedure;

    -- Runs ONE case for a chosen OUT_DIGITS.
    procedure run_case(
      constant out_digits_c : integer;
      constant x_i_in       : integer;
      constant y_i_in       : integer;
      constant label_s      : in string;
      variable seed_stall   : inout integer;
      variable abs_err_o    : out real
    ) is
      constant in_digits_c : integer := out_digits_c + ONLINE_DELAY_MUL + IN_MARGIN;
      constant tol_c       : real := tol_for_outdigits(out_digits_c);

      variable x_i  : integer;
      variable y_i  : integer;

      -- input stream generation state
      variable rem_i  : integer;
      variable rem2_i : integer;
      variable d_i    : integer;

      -- bookkeeping
      variable accepted_in : integer := 0;
      variable out_cnt     : integer := 0;
      variable cycles      : integer := 0;

      -- stall control
      variable long_stall_left : integer := 0;

      -- reconstruction
      variable expected_res : real;
      variable actual_res   : real := 0.0;
      variable out_wgt      : real := 0.5;

      variable p_int : integer;

      variable x_real : real;
      variable y_real : real;

      variable ce_n : std_logic;
      variable iv_n : std_logic;

      variable step_happens : boolean;

      -- IMPORTANT: local var so we don't READ abs_err_o (mode OUT)
      variable abs_err_v : real := 0.0;
    begin
      reset_dut;

      x_i := clamp_unit_i(x_i_in);
      y_i := clamp_unit_i(y_i_in);

      -- apply static Y (quantized)
      y_vector_in <= to_signed(y_i, W_TOTAL_BITS);

      x_real := i_to_real_unit(x_i);
      y_real := i_to_real_unit(y_i);
      expected_res := x_real * y_real;

      rem_i := x_i;

      accepted_in := 0;
      out_cnt := 0;
      actual_res := 0.0;
      out_wgt := 0.5;
      cycles := 0;
      long_stall_left := 0;

      -- run until accepted enough input steps
      while (accepted_in < in_digits_c) loop
        cycles := cycles + 1;
        assert cycles < CASE_CYCLE_TIMEOUT
          report "TB TIMEOUT: case hung (too many cycles) in " & label_s
          severity failure;

        -- decide stall/bubble for NEXT edge
        if long_stall_left > 0 then
          ce_n := '0';
          iv_n := '0';
          long_stall_left := long_stall_left - 1;
        else
          seed_stall := next_seed(seed_stall);

          if (seed_stall mod LONG_STALL_MOD) = 0 then
            long_stall_left := LONG_STALL_LEN;
            ce_n := '0';
            iv_n := '0';
          else
            if (seed_stall mod CE_STALL_MOD) = 0 then
              ce_n := '0';
            else
              ce_n := '1';
            end if;

            if (ce_n = '1') then
              seed_stall := next_seed(seed_stall);
              if (seed_stall mod INBUBBLE_MOD) = 0 then
                iv_n := '0';
              else
                iv_n := '1';
              end if;
            else
              iv_n := '0';
            end if;
          end if;
        end if;

        step_happens := (ce_n = '1') and (iv_n = '1') and (accepted_in < in_digits_c);

        -- drive BEFORE edge
        ce <= ce_n;
        in_valid <= iv_n;

        if step_happens then
          rem2_i := 2 * rem_i;

          if rem2_i >= HALF_I then
            d_i :=  1;
            rem_i := rem2_i - ONE_I;
          elsif rem2_i <= -HALF_I then
            d_i := -1;
            rem_i := rem2_i + ONE_I;
          else
            d_i :=  0;
            rem_i := rem2_i;
          end if;

          x_digit_in <= int_to_sd_digit(d_i);
        else
          x_digit_in <= SD_ZERO;
        end if;

        tick;

        if step_happens then
          accepted_in := accepted_in + 1;
        end if;

        if out_valid = '1' then
          assert is_valid_sd_digit(p_digit_out)
            report "TB FAIL: illegal SD digit on output when out_valid=1 in " & label_s
            severity failure;

          if out_cnt < out_digits_c then
            p_int := sd_to_integer(p_digit_out);
            actual_res := actual_res + (real(p_int) * out_wgt);
            out_wgt := out_wgt / 2.0;
            out_cnt := out_cnt + 1;
          end if;
        end if;
      end loop;

      -- flush if needed
      if out_cnt < out_digits_c then
        ce <= '1';
        in_valid <= '1';
        x_digit_in <= SD_ZERO;

        while out_cnt < out_digits_c loop
          cycles := cycles + 1;
          assert cycles < CASE_CYCLE_TIMEOUT
            report "TB TIMEOUT: could not collect OUT_DIGITS outputs in " & label_s
            severity failure;

          tick;

          if out_valid = '1' then
            assert is_valid_sd_digit(p_digit_out)
              report "TB FAIL: illegal SD digit on output during flush in " & label_s
              severity failure;

            p_int := sd_to_integer(p_digit_out);
            actual_res := actual_res + (real(p_int) * out_wgt);
            out_wgt := out_wgt / 2.0;
            out_cnt := out_cnt + 1;
          end if;
        end loop;
      end if;

      abs_err_v := abs_r(actual_res - expected_res);
      abs_err_o := abs_err_v;

      -- print only for directed (label non-empty)
      if label_s'length > 0 then
        write(l, string'("CASE "));
        write(l, label_s);
        write(l, string'(" OUT="));
        write(l, integer'image(out_digits_c));
        write(l, string'(" abs_err="));
        write(l, abs_err_v, right, 0, 12);
        write(l, string'(" tol="));
        write(l, tol_c, right, 0, 12);
        writeline(output, l);
      end if;

      assert abs_err_v <= tol_c
        report "TB FAIL: abs_err > tol in " & label_s &
               " OUT=" & integer'image(out_digits_c)
        severity failure;
    end procedure;

    -- sweep bookkeeping
    type real3_t is array(0 to 2) of real;
    type int3_t  is array(0 to 2) of integer;

    constant OUT_SWEEP : int3_t := (8, 16, 24);

    variable max_err : real3_t := (0.0, 0.0, 0.0);
    variable sum_err : real3_t := (0.0, 0.0, 0.0);

    variable err_r : real;

    -- seeds
    variable seed_xy_base    : integer := 1357911;
    variable seed_stall_base : integer := 2468024;

    variable seed_xy : integer;
    variable seed_st : integer;

    -- random inputs in integer fixed units
    variable x_i : integer;
    variable y_i : integer;

    -- range helper (maps to [-ONE_I+1, +ONE_I-1])
    constant RANGE_I : integer := (2 * ONE_I) - 1;

  begin
    tick;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'(" TB: MSDF SP MULTIPLIER - SWEEP + STALL TORTURE ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("W_FRAC_BITS=") & integer'image(W_FRAC_BITS) &
             string'(" ONLINE_DELAY_MUL=") & integer'image(ONLINE_DELAY_MUL) &
             string'(" RANDOM_CASES/OUT=") & integer'image(NUM_RANDOM_CASES));
    writeline(output, l);

    -- Directed sanity for each OUT setting
    for s in 0 to 2 loop
      seed_st := seed_stall_base + 1000*s;

      run_case(OUT_SWEEP(s),  (ONE_I/2),  (ONE_I/2),  "DIR 0.5*0.5", seed_st, err_r);
      run_case(OUT_SWEEP(s),  (3*ONE_I/4), -(ONE_I/2), "DIR 0.75*-0.5", seed_st, err_r);
      run_case(OUT_SWEEP(s), -(ONE_I/2), -(ONE_I/2),  "DIR -0.5*-0.5", seed_st, err_r);
      run_case(OUT_SWEEP(s),  0,          integer(0.8000 * real(ONE_I)), "DIR 0*0.8", seed_st, err_r);
      run_case(OUT_SWEEP(s),  integer(0.9000 * real(ONE_I)), integer(0.9000 * real(ONE_I)), "DIR 0.9*0.9", seed_st, err_r);

      write(l, string'("---- Directed passed for OUT=") & integer'image(OUT_SWEEP(s)) & string'(" tol="));
      write(l, tol_for_outdigits(OUT_SWEEP(s)), right, 0, 12);
      writeline(output, l);
    end loop;

    -- Random regression sweep
    for s in 0 to 2 loop
      write(l, string'("==================================================")); writeline(output, l);
      write(l, string'(" RANDOM REGRESSION START OUT_DIGITS=") & integer'image(OUT_SWEEP(s))); writeline(output, l);
      write(l, string'(" tol="));
      write(l, tol_for_outdigits(OUT_SWEEP(s)), right, 0, 12);
      writeline(output, l);

      seed_xy := seed_xy_base; -- keep same cases across sweep points
      max_err(s) := 0.0;
      sum_err(s) := 0.0;

      for k in 1 to NUM_RANDOM_CASES loop
        seed_xy := next_seed(seed_xy);
        x_i := (seed_xy mod RANGE_I) - (ONE_I - 1);

        seed_xy := next_seed(seed_xy);
        y_i := (seed_xy mod RANGE_I) - (ONE_I - 1);

        seed_st := seed_stall_base + (k * 101) + (s * 100000);

        run_case(OUT_SWEEP(s), x_i, y_i, "", seed_st, err_r);

        if err_r > max_err(s) then
          max_err(s) := err_r;
        end if;
        sum_err(s) := sum_err(s) + err_r;

        if (k mod 1000) = 0 then
          write(l, string'("...passed ") & integer'image(k));
          writeline(output, l);
        end if;
      end loop;

      write(l, string'(" RANDOM DONE OUT=") & integer'image(OUT_SWEEP(s)) & string'(" max_err="));
      write(l, max_err(s), right, 0, 12);
      write(l, string'(" mean_err="));
      write(l, (sum_err(s)/real(NUM_RANDOM_CASES)), right, 0, 12);
      writeline(output, l);
    end loop;

    -- Summary
    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'(" SWEEP SUMMARY (errors should drop as OUT_DIGITS increases) ")); writeline(output, l);

    for s in 0 to 2 loop
      write(l, string'(" OUT=") & integer'image(OUT_SWEEP(s)) & string'(" max_err="));
      write(l, max_err(s), right, 0, 12);
      write(l, string'(" mean_err="));
      write(l, (sum_err(s)/real(NUM_RANDOM_CASES)), right, 0, 12);
      write(l, string'(" tol="));
      write(l, tol_for_outdigits(OUT_SWEEP(s)), right, 0, 12);
      writeline(output, l);
    end loop;

    -- Optional trend warning (not a failure)
    assert max_err(2) <= max_err(0) + 1.0E-12
      report "TB WARNING: max_err(OUT=24) > max_err(OUT=8). Trend looks wrong."
      severity warning;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'(" TB PASSED: sweep + stall torture + legality checks OK ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);

    sim_done <= true;
    wait;
  end process;

end architecture;
