-- ============================================================================
--  File        : tb_msdf_mul_sp_out16_20k_stall200.vhd
--  Project     : Radix-2 MSDF Serial-Parallel Online Multiplier (Const-Operand)
--  Tool/Target : Vivado XSim / Xilinx Zynq-7020 (PYNQ-Z2)
--
--  DUT
--  . new_msdf_core_seq_r2_dbg_clean
--      . Accepted step when: (ce='1' AND in_valid='1')
--      . Serial MSDF input digit x_digit_in ∈ {−1,0,+1}
--      . Parallel constant operand y_vector_in in Q(W_FRAC_BITS)
--      . Online delay configured by ONLINE_DELAY_MUL (current project uses δ=3)
--
--  Purpose
--  . Stress regression for the multiplier core under realistic accelerator hazards:
--    . Random clock-enable stalls (ce=0)
--    . Random input bubbles (in_valid=0)
--    . Long stalls of 200 cycles
--  . Validates numerical correctness for OUT_DIGITS=16 output digits across:
--    . Directed corner/ugly cases
--    . 20,000 randomized cases
--
--  Theory Context
--  . Online arithmetic has an online delay δ: output digits are suppressed for the
--    first δ accepted cycles, then produced digit-by-digit in subsequent cycles.
--  . Radix-2 digit selection (SELM) is based on a truncated residual estimate v̂
--    (integer bits + t fractional bits), with standard selection intervals.
--
--  PASS Criteria (what this TB enforces)
--  . No deadlock: each case completes within CASE_CYCLE_TIMEOUT.
--  . Output legality: whenever out_valid='1', p_digit_out is a legal signed digit.
--  . Numeric bound: |actual − expected| ≤ TOL, where expected uses Q12 x and y.
--  . Robustness under stalls/bubbles/long-stalls: 20k random cases must pass.
--
--  Known Limitations (must be stated honestly in the report)
--  . This TB does not explicitly assert the strict online timing law
--    (e.g., no out_valid in first δ accepted steps; out_pulses=accepted−δ).
--    It collects output digits until OUT_DIGITS are observed.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_sp_out16_20k_stall200 is
end entity;

architecture sim of tb_msdf_mul_sp_out16_20k_stall200 is

  constant CLK_PERIOD : time := 10 ns;

  -- Fixed test setting per your request
  constant OUT_DIGITS        : integer := 16;
  constant IN_MARGIN         : integer := 2;
  constant IN_DIGITS         : integer := OUT_DIGITS + ONLINE_DELAY_MUL + IN_MARGIN;

  -- Random regression size
  constant NUM_RANDOM_CASES  : integer := 20000;

  -- Stall knobs (stress)
  constant CE_STALL_MOD      : integer := 7;    -- ~1/7 cycles ce=0 (when not long-stall)
  constant INBUBBLE_MOD      : integer := 6;    -- ~1/6 opportunities in_valid=0 (when ce=1)
  constant LONG_STALL_MOD    : integer := 233;  -- ~1/233 chance to start long stall
  constant LONG_STALL_LEN    : integer := 200;  -- per request

  -- Timeout so TB never hangs forever
  constant CASE_CYCLE_TIMEOUT : integer := 400000;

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

    -- deterministic xorshift32 PRNG (no integer overflow nonsense)
    function xorshift32(x : unsigned(31 downto 0)) return unsigned is
      variable y : unsigned(31 downto 0) := x;
    begin
      y := y xor shift_left(y, 13);
      y := y xor shift_right(y, 17);
      y := y xor shift_left(y, 5);
      return y;
    end function;

    function pow2_real(n : integer) return real is
      variable r : real := 1.0;
      variable k : integer;
    begin
      if n <= 0 then
        return 1.0;
      end if;
      for k in 1 to n loop
        r := r * 2.0;
      end loop;
      return r;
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
      variable t_digits : real;
      variable t_fp     : real;
    begin
      -- Conservative tolerance:
      --   output truncation ~ 4*2^-outd
      --   plus fixed-point LSB ~ 2^-W_FRAC_BITS
      t_digits := 4.0 / pow2_real(outd);
      t_fp     := 1.0 / pow2_real(W_FRAC_BITS);
      return t_digits + t_fp;
    end function;

    constant TOL : real := tol_for_outdigits(OUT_DIGITS);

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

    -- Runs ONE case (OUT_DIGITS fixed = 16).
    procedure run_case(
      constant x_i_in      : integer;
      constant y_i_in      : integer;
      constant label_s     : in string;
      variable seed_stall  : inout unsigned(31 downto 0);
      variable abs_err_o   : out real
    ) is
      variable x_i  : integer;
      variable y_i  : integer;

      -- input stream generation state (integer, exact)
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

      variable p_int     : integer;
      variable x_real    : real;
      variable y_real    : real;

      variable ce_n : std_logic;
      variable iv_n : std_logic;

      variable step_happens : boolean;

      -- local print-safe copy (do NOT print OUT parameter directly)
      variable abs_err_v : real;
      variable rint      : integer;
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
      while (accepted_in < IN_DIGITS) loop
        cycles := cycles + 1;
        assert cycles < CASE_CYCLE_TIMEOUT
          report "TB TIMEOUT: case hung (too many cycles)"
          severity failure;

        -- decide stall/bubble for NEXT edge
        if long_stall_left > 0 then
          ce_n := '0';
          iv_n := '0';
          long_stall_left := long_stall_left - 1;
        else
          seed_stall := xorshift32(seed_stall);
          rint := to_integer(seed_stall(30 downto 0));

          if (rint mod LONG_STALL_MOD) = 0 then
            long_stall_left := LONG_STALL_LEN;
            ce_n := '0';
            iv_n := '0';
          else
            if (rint mod CE_STALL_MOD) = 0 then
              ce_n := '0';
            else
              ce_n := '1';
            end if;

            if (ce_n = '1') then
              seed_stall := xorshift32(seed_stall);
              rint := to_integer(seed_stall(30 downto 0));
              if (rint mod INBUBBLE_MOD) = 0 then
                iv_n := '0';
              else
                iv_n := '1';
              end if;
            else
              iv_n := '0';
            end if;
          end if;
        end if;

        step_happens := (ce_n = '1') and (iv_n = '1') and (accepted_in < IN_DIGITS);

        -- drive BEFORE edge
        ce <= ce_n;
        in_valid <= iv_n;

        if step_happens then
          -- generate next MSD digit from integer recurrence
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
            report "TB FAIL: illegal SD digit on output when out_valid=1"
            severity failure;

          if out_cnt < OUT_DIGITS then
            p_int := sd_to_integer(p_digit_out);
            actual_res := actual_res + (real(p_int) * out_wgt);
            out_wgt := out_wgt / 2.0;
            out_cnt := out_cnt + 1;
          end if;
        end if;
      end loop;

      -- flush: keep stepping with x=0 so the core advances
      if out_cnt < OUT_DIGITS then
        ce <= '1';
        in_valid <= '1';
        x_digit_in <= SD_ZERO;

        while out_cnt < OUT_DIGITS loop
          cycles := cycles + 1;
          assert cycles < CASE_CYCLE_TIMEOUT
            report "TB TIMEOUT: could not collect enough output digits"
            severity failure;

          tick;

          if out_valid = '1' then
            assert is_valid_sd_digit(p_digit_out)
              report "TB FAIL: illegal SD digit on output during flush"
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

      -- Print only for directed (label non-empty)
      if label_s'length > 0 then
        write(l, string'("CASE "));
        write(l, label_s);
        write(l, string'(" abs_err="));
        write(l, abs_err_v, right, 0, 12);
        write(l, string'(" tol="));
        write(l, TOL, right, 0, 12);
        writeline(output, l);
      end if;

      assert abs_err_v <= TOL
        report "TB FAIL: abs_err > tol"
        severity failure;
    end procedure;

    -- Seeds
    variable seed_xy    : unsigned(31 downto 0) := x"1875ABCD";
    variable seed_stall : unsigned(31 downto 0) := x"98EF0123";

    -- Random generation
    variable rint : integer;

    -- random inputs in integer fixed units
    variable x_i : integer;
    variable y_i : integer;

    -- span (maps to [-ONE_I+1, +ONE_I-1])
    constant RAND_SPAN_I : integer := (2 * ONE_I) - 1;

    variable err_r   : real;
    variable max_err : real := 0.0;
    variable sum_err : real := 0.0;

    -- Ugly directed cases in integer fixed units (trunc toward 0 at W_FRAC_BITS=12)
    -- X = 0.876221  -> int(0.876221*4096) = 3589
    -- Y = 0.123291  -> int(0.123291*4096) = 504
    constant X_UGLY1_I : integer := 3589;
    constant Y_UGLY1_I : integer := 504;

    -- X = -0.999023 -> int(-0.999023*4096) = -4091
    -- Y = 0.777100  -> int(0.777100*4096)  = 3183
    constant X_UGLY2_I : integer := -4091;
    constant Y_UGLY2_I : integer := 3183;

  begin
    tick;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'(" TB: MSDF SP MULTIPLIER OUT=16 20k RANDOM + STALL ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);

    write(l, string'("W_FRAC_BITS="));
    write(l, integer'image(W_FRAC_BITS));
    write(l, string'(" ONLINE_DELAY_MUL="));
    write(l, integer'image(ONLINE_DELAY_MUL));
    write(l, string'(" OUT_DIGITS="));
    write(l, integer'image(OUT_DIGITS));
    write(l, string'(" IN_DIGITS="));
    write(l, integer'image(IN_DIGITS));
    writeline(output, l);

    write(l, string'("NUM_RANDOM_CASES="));
    write(l, integer'image(NUM_RANDOM_CASES));
    write(l, string'(" LONG_STALL_LEN="));
    write(l, integer'image(LONG_STALL_LEN));
    write(l, string'(" TOL="));
    write(l, TOL, right, 0, 12);
    writeline(output, l);

    -- Directed sanity
    run_case( (ONE_I/2),   (ONE_I/2),  "DIR 0.5*0.5",      seed_stall, err_r );
    run_case( (3*ONE_I/4), -(ONE_I/2), "DIR 0.75*-0.5",    seed_stall, err_r );
    run_case( -(ONE_I/2),  -(ONE_I/2), "DIR -0.5*-0.5",    seed_stall, err_r );
    run_case( 0,           0,         "DIR 0.0*0.0",       seed_stall, err_r );
    run_case( X_UGLY1_I,   Y_UGLY1_I, "UGLY 0.876221*0.123291", seed_stall, err_r );
    run_case( X_UGLY2_I,   Y_UGLY2_I, "UGLY -0.999023*0.777100", seed_stall, err_r );

    write(l, string'("---- Directed passed. Starting random regression...")); writeline(output, l);

    -- Random regression (20k), quiet except progress
    max_err := 0.0;
    sum_err := 0.0;

    for k in 1 to NUM_RANDOM_CASES loop
      seed_xy := xorshift32(seed_xy);
      rint := to_integer(seed_xy(30 downto 0));
      x_i := (rint mod RAND_SPAN_I) - (ONE_I - 1);

      seed_xy := xorshift32(seed_xy);
      rint := to_integer(seed_xy(30 downto 0));
      y_i := (rint mod RAND_SPAN_I) - (ONE_I - 1);

      run_case(x_i, y_i, "", seed_stall, err_r);

      if err_r > max_err then
        max_err := err_r;
      end if;
      sum_err := sum_err + err_r;

      if (k mod 2000) = 0 then
        write(l, string'("...passed "));
        write(l, integer'image(k));
        writeline(output, l);
      end if;
    end loop;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("RANDOM DONE OUT=16 max_err="));
    write(l, max_err, right, 0, 12);
    write(l, string'(" mean_err="));
    write(l, (sum_err / real(NUM_RANDOM_CASES)), right, 0, 12);
    writeline(output, l);

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("TB PASSED: OUT=16, 20k random, long-stall=200 OK")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);

    sim_done <= true;
    wait;
  end process;

end architecture;
