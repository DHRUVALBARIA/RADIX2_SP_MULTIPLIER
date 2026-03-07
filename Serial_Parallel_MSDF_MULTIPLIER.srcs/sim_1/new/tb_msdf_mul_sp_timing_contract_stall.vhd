-- ============================================================================
--  File        : tb_msdf_mul_sp_timing_contract_stall.vhd
--  Project     : Radix-2 MSDF Serial-Parallel Online Multiplier (Const-Operand)
--  Tool/Target : Vivado XSim / Xilinx Zynq-7020 (PYNQ-Z2)
--
--  DUT
--  . new_msdf_core_seq_r2_dbg_clean
--      . Accepted step when: (ce='1' AND in_valid='1')
--      . Online delay: ONLINE_DELAY_MUL (δ), from msdf_mul_pkg_r2_core
--
--  Purpose
--  . PROVE STRICT ONLINE-DELAY TIMING CONTRACT under stalls:
--      1) out_valid may only assert on an accepted step
--      2) out_valid must be 0 during first δ accepted steps (warm-up)
--      3) out_valid must be 1 on every accepted step after warm-up
--      4) out_valid must be 0 when no accepted step occurs
--      5) whenever out_valid=1, p_digit_out must be a legal SD digit
--
--  Notes
--  . This TB intentionally does NOT verify numeric accuracy; use your existing
--    random/stall regression TBs for that.
--  . This TB is DELTA-generic: changing ONLINE_DELAY_MUL automatically changes
--    the proven timing behavior.
--
--  Expected outcomes
--  . If δ is wrong (off-by-one warm-up, missing/extra pulses), TB FAILS fast.
--  . Works under aggressive ce stalls, in_valid bubbles, and long stalls.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

use work.msdf_mul_pkg_r2_core.all;

entity tb_msdf_mul_sp_timing_contract_stall is
end entity;

architecture sim of tb_msdf_mul_sp_timing_contract_stall is

  constant CLK_PERIOD : time := 10 ns;

  -- How hard to stress
  constant N_CASES            : integer := 2000;   -- increase if you want
  constant ACCEPT_STEPS_PER_CASE : integer := 200; -- accepted steps to prove contract

  -- Stall knobs
  constant CE_STALL_MOD      : integer := 5;    -- ~1/5 cycles ce=0 (when not in long stall)
  constant INBUBBLE_MOD      : integer := 4;    -- ~1/4 opportunities in_valid=0 (when ce=1)
  constant LONG_STALL_MOD    : integer := 97;   -- ~1/97 chance to start a long stall
  constant LONG_STALL_LEN    : integer := 200;  -- length of long stall in cycles

  -- Timeout so we never hang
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

  -- clock
  clk_gen : process
  begin
    while not sim_done loop
      clk <= '0'; wait for CLK_PERIOD/2;
      clk <= '1'; wait for CLK_PERIOD/2;
    end loop;
    wait;
  end process;

  stim : process
    variable l : line;

    -- deterministic xorshift32 PRNG (portable)
    function xorshift32(x : unsigned(31 downto 0)) return unsigned is
      variable y : unsigned(31 downto 0) := x;
    begin
      y := y xor shift_left(y, 13);
      y := y xor shift_right(y, 17);
      y := y xor shift_left(y, 5);
      return y;
    end function;

    procedure tick is
    begin
      wait until rising_edge(clk);
      wait for 1 ns; -- sample after delta settle
    end procedure;

    procedure reset_dut is
    begin
      rst_n <= '0';
      ce <= '1';
      in_valid <= '0';
      x_digit_in <= SD_ZERO;
      -- keep Y nonzero to exercise datapath, but timing contract is independent
      y_vector_in <= to_signed(1234, W_TOTAL_BITS);
      tick; tick;
      rst_n <= '1';
      tick; tick;
    end procedure;

    procedure run_one_case(
      constant case_id : integer;
      variable seed    : inout unsigned(31 downto 0)
    ) is
      variable cycles            : integer := 0;
      variable long_stall_left   : integer := 0;

      -- timing bookkeeping
      variable accepted_before   : integer := 0;  -- accepted steps completed before current edge
      variable accepted_after    : integer := 0;  -- accepted steps completed after current edge

      variable ce_n : std_logic;
      variable iv_n : std_logic;
      variable step_happens : boolean;

      variable rint : integer;

      -- Track pulses to catch “extra pulses” (optional but useful)
      variable out_pulses : integer := 0;
    begin
      reset_dut;

      accepted_after := 0;
      out_pulses := 0;

      while accepted_after < ACCEPT_STEPS_PER_CASE loop
        cycles := cycles + 1;
        assert cycles < CASE_CYCLE_TIMEOUT
          report "TB TIMEOUT: case " & integer'image(case_id) & " hung"
          severity failure;

        -- stall decisions for NEXT edge
        if long_stall_left > 0 then
          ce_n := '0';
          iv_n := '0';
          long_stall_left := long_stall_left - 1;
        else
          seed := xorshift32(seed);
          rint := to_integer(seed(30 downto 0));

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
              seed := xorshift32(seed);
              rint := to_integer(seed(30 downto 0));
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

        step_happens := (ce_n = '1') and (iv_n = '1');

        -- drive before edge
        ce <= ce_n;
        in_valid <= iv_n;

        -- drive any legal digit; timing contract independent of value
        if step_happens then
          -- alternate +1,0,-1 pattern to exercise decode/logic
          case (accepted_after mod 3) is
            when 0 => x_digit_in <= SD_POS1;
            when 1 => x_digit_in <= SD_ZERO;
            when others => x_digit_in <= SD_NEG1;
          end case;
        else
          x_digit_in <= SD_ZERO;
        end if;

        -- count accepted steps BEFORE the edge
        accepted_before := accepted_after;

        tick;

        -- update accepted step count AFTER the edge
        if step_happens then
          accepted_after := accepted_after + 1;
        end if;

        -- ============================================================
        -- STRICT ONLINE-DELAY TIMING CONTRACT ASSERTIONS
        -- ============================================================

        -- 1) out_valid may only assert on an accepted step
        if out_valid = '1' then
          assert step_happens
            report "TB FAIL: out_valid=1 without accepted step (case=" &
                   integer'image(case_id) & ")"
            severity failure;
        end if;

        -- 2) if no accepted step, DUT must not emit a digit
        if not step_happens then
          assert out_valid = '0'
            report "TB FAIL: out_valid asserted when no step accepted (case=" &
                   integer'image(case_id) & ")"
            severity failure;
        end if;

        -- 3) warm-up: first δ accepted steps must have out_valid=0
        if step_happens and (accepted_before < ONLINE_DELAY_MUL) then
          assert out_valid = '0'
            report "TB FAIL: out_valid during init (acc_before=" &
                   integer'image(accepted_before) & " delta=" &
                   integer'image(ONLINE_DELAY_MUL) & " case=" &
                   integer'image(case_id) & ")"
            severity failure;
        end if;

        -- 4) post-init: every accepted step must produce exactly one out_valid pulse
        if step_happens and (accepted_before >= ONLINE_DELAY_MUL) then
          assert out_valid = '1'
            report "TB FAIL: missing out_valid after init (acc_before=" &
                   integer'image(accepted_before) & " delta=" &
                   integer'image(ONLINE_DELAY_MUL) & " case=" &
                   integer'image(case_id) & ")"
            severity failure;
        end if;

        -- 5) digit legality when out_valid=1
        if out_valid = '1' then
          assert is_valid_sd_digit(p_digit_out)
            report "TB FAIL: illegal SD digit when out_valid=1 (case=" &
                   integer'image(case_id) & ")"
            severity failure;
          out_pulses := out_pulses + 1;
        end if;

      end loop;

      -- Optional end-of-case pulse-count check:
      -- pulses must equal accepted_after - δ, but only for accepted_after >= δ
      if ACCEPT_STEPS_PER_CASE > ONLINE_DELAY_MUL then
        assert out_pulses = (ACCEPT_STEPS_PER_CASE - ONLINE_DELAY_MUL)
          report "TB FAIL: pulse count mismatch. pulses=" & integer'image(out_pulses) &
                 " expected=" & integer'image(ACCEPT_STEPS_PER_CASE - ONLINE_DELAY_MUL) &
                 " (case=" & integer'image(case_id) & ")"
          severity failure;
      end if;
    end procedure;

    variable seed : unsigned(31 downto 0) := x"5A17C0DE";
  begin
    tick;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'(" TB: MSDF SP MULTIPLIER TIMING CONTRACT (STALL) ")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("ONLINE_DELAY_MUL=") & integer'image(ONLINE_DELAY_MUL) &
             string'(" N_CASES=") & integer'image(N_CASES) &
             string'(" ACCEPT_STEPS/CASE=") & integer'image(ACCEPT_STEPS_PER_CASE));
    writeline(output, l);
    write(l, string'("STALL: CE_STALL_MOD=") & integer'image(CE_STALL_MOD) &
             string'(" INBUBBLE_MOD=") & integer'image(INBUBBLE_MOD) &
             string'(" LONG_STALL_LEN=") & integer'image(LONG_STALL_LEN));
    writeline(output, l);

    for k in 1 to N_CASES loop
      run_one_case(k, seed);

      if (k mod 200) = 0 then
        write(l, string'("...passed cases=") & integer'image(k));
        writeline(output, l);
      end if;
    end loop;

    write(l, string'("==================================================")); writeline(output, l);
    write(l, string'("TB PASSED: timing contract holds under stalls")); writeline(output, l);
    write(l, string'("==================================================")); writeline(output, l);

    sim_done <= true;
    wait;
  end process;

end architecture;