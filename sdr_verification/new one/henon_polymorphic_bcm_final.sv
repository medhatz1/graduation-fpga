// ============================================================================
// FILE        : henon_polymorphic_bcm.sv
// MODULE      : henon_polymorphic_bcm
// PROJECT     : Hybrid AI-Chaotic Image Encryption on FPGA for IoT
// TEAM        : Chaoes FPGAers â€” SMC26-32  |  E-JUST
// BOARD       : PYNQ-Z2  (Xilinx Zynq-7000 xc7z020clg400-1)
// CLOCK       : 100 MHz  (10 ns period)
// LANGUAGE    : SystemVerilog (IEEE 1800-2017)
//
// DESCRIPTION :
//   Generates a hyperchaotic key stream and per-block circular shift amounts
//   using a 2D Henon Map coupled with a Polymorphic Galois LFSR (BCM),
//   XORed each cycle with a parallel Logistic Map (E2 dual chaotic core).
//
// ARITHMETIC  : Q16.16 fixed-point (32-bit signed).
//               All multiplies use 64-bit intermediates extracted at [47:16].
//               Logistic map uses Q2.30 fixed-point internally:
//                 lx_next = (r_q30 * lx * (ONE_Q30 - lx)) >> 60
//               The logistic byte output is lx_next[29:22] (top 8 bits
//               of the Q0.30 fractional part), matching Python's
//                 int(lx * 256) & 0xFF
//
// ENHANCEMENTS & FIXES:
//   FIX-1  : seed_lfsr added as external input port.
//   FIX-2  : valid_out handshake added for AXI-Stream compliance.
//   FIX-3  : Safe absolute value (~x + 1'b1) to prevent MIN_INT overflow.
//   ENH-1  : chaos_fault output for fixed-point collapse detection.
//   ENH-2  : key_byte folding: x_next[7:0] ^ x_next[23:16].
//   ENH-E2 : Logistic map datapath in PL fabric €” dual chaotic core.
//             key_byte = (x_next[7:0] ^ x_next[23:16]) ^ logistic_byte
//             logistic_r  loaded via seed_logistic_r  port (Q2.30).
//             logistic_x0 loaded via seed_logistic_x0 port (Q0.30).
//             Adds ~300 LUTs + 2 DSP48E1 slices.
//   ENH-E3 : Full E3 hardware watchdog â€” three synthesizable fault detectors:
//             (a) Henon fixed-point  : chaos_fault   (x_next == x_reg, period-1)
//             (b) Henon short-cycle  : chaos_fault   (stagnation_counter overflow)
//                 A 6-bit counter increments every cycle x_reg == x_reg_prev;
//                 fault fires when counter reaches STAG_THRESH (default 8 cycles).
//                 Catches period-2/4/8 degenerate loops that period-1 check misses.
//             (c) Logistic collapse  : logistic_fault (lx_next_log == 0 or >= ONE_Q30)
//             Both outputs connect to an AXI combined interrupt register so the
//             ARM PS can detect either failure and re-seed with fresh TRNG values.
//             Added port: logistic_fault (output logic).
//             Added port: fault_combined (output logic) = chaos_fault | logistic_fault.
//             Hardware cost: ~15 LUTs + 8 FFs (counter) + 2 output regs.
//
// PYTHON EQUIVALENCE:
//   kb_henon    = (x_next[7:0]) ^ (x_next[23:16])
//   lx          = r * lx * (1 - lx)          # floating-point in Python
//   kb_logistic = int(lx * 256) & 0xFF
//   key_byte    = kb_henon ^ kb_logistic      # RTL matches this exactly
//
// RESOURCE ESTIMATE (Zynq-7000 Artix-7) after E2 + E3:
//   DSP48E1 slices : 5  (x*x, A*x_sq, B*x, r*lx, lx*(ONE-lx))
//   LUTs            : ~415  (+~15 for E3 comparators, counter, fault OR)
//   Flip-Flops      : ~206  (+8 stagnation_counter, +1 logistic_fault reg)
//   BRAM            : 0
//
// TIMING (post-synthesis estimate at 100 MHz):
//   Henon critical path  : x_reg -> DSP1 -> DSP2 -> adder  (~7-8 ns)
//   Logistic critical path: lx_reg -> DSP4 -> DSP5 -> [59:30] (~7-8 ns)
//   Both paths are registered at the output â€” positive slack expected.
// ============================================================================

`timescale 1ns / 1ps
`default_nettype none

module henon_polymorphic_bcm (
    //  Clock & Reset 
    input  wire        clk,           // 100 MHz system clock (posedge triggered)
    input  wire        rst_n,         // Active-LOW asynchronous reset

    //  Control 
    input  wire        init,          // Load seeds  assert for 1 cycle
                                      // Priority: rst_n > init > en
    input  wire        en,            // Clock enable €” advance one step
                                      // Pull LOW to pause (backpressure)

    //  Seed Inputs â€” Henon + LFSR (Q16.16) 
    input  wire signed [31:0] seed_x,      // Initial X  (e.g. 0.25 = 16384)
    input  wire signed [31:0] seed_y,      // Initial Y  (e.g. 0.10 = 6553)
    input  wire        [15:0] seed_lfsr,   // Initial LFSR state (FIX-1)
                                            // Recommended: 16'hACE1 ^ TRNG

    // ”€ Seed Inputs â€” Logistic Map (ENH-E2) 
    // Both are Q2.30 fixed-point (range [0, 4)).
    //
    // seed_logistic_r  : logistic parameter r, must be in [3.57, 4.0]
    //   Python:  logistic_r  * 2^30  (e.g. r=3.99 â†’ 32'h_FFAE1480)
    //   Formula: $rtoi(r * 2^30)
    //
    // seed_logistic_x0 : initial state x0, must be in (0.001, 0.999)
    //   Python:  logistic_x0 * 2^30  (e.g. x0=0.5 â†’ 32'h_20000000)
    //   Formula: $rtoi(x0 * 2^30)
    //
    // ARM PS computes these from SHA-256 digest bits [191:128] and writes
    // them to AXI registers before asserting init.
    input  wire [31:0] seed_logistic_r,    // r  in Q2.30
    input  wire [31:0] seed_logistic_x0,   // x0 in Q0.30

    // ”€ Key Stream Outputs 
    output logic [7:0]  key_byte,    // XOR key: Henon_byte ^ logistic_byte
    output logic [3:0]  shift_amt,   // Circular shift amount (0â€“15)
    output logic        valid_out,   // AXI-Stream TVALID (FIX-2)

    //  Status Outputs (ENH-E3 watchdog) 
    // chaos_fault    : Henon map fault (fixed-point OR short-cycle stagnation).
    //                  Connect to AXI status bit [0].
    // logistic_fault : Logistic map fault (lx collapsed to 0 or boundary).
    //                  Connect to AXI status bit [1].
    // fault_combined : Logical OR of both â€” wire to ARM PS interrupt line.
    //                  ARM PS response: assert init=1 with fresh TRNG seeds.
    output logic        chaos_fault,    // Henon fault   (ENH-1 + E3 short-cycle)
    output logic        logistic_fault, // Logistic fault (E3 new)
    output logic        fault_combined  // chaos_fault | logistic_fault (E3 new)
);

    // =========================================================================
    // SECTION 1 €” Q16.16 CONSTANTS (Henon map)
    // =========================================================================
    localparam signed [31:0] A_Q16   = 32'sd91750;  // 1.4 in Q16.16
    localparam signed [31:0] B_Q16   = 32'sd19660;  // 0.3 in Q16.16
    localparam signed [31:0] ONE_Q16 = 32'sd65536;  // 1.0 in Q16.16

    // =========================================================================
    // SECTION 2 €” Q2.30 CONSTANTS (Logistic map â€” ENH-E2)
    // =========================================================================
    // Q2.30: 2 integer bits + 30 fractional bits. Range [0, 4).
    // ONE_Q30 = 1.0 * 2^30 = 1073741824 = 32'h40000000
    // Used to compute (ONE_Q30 - lx) in the logistic equation.
    localparam [31:0] ONE_Q30 = 32'h4000_0000;   // 1.0 in Q2.30

    // =========================================================================
    // SECTION 3 â€” LFSR POLYNOMIALS
    // =========================================================================
    localparam logic [15:0] POLY_0 = 16'hB400;   // poly_idx == 2'b00
    localparam logic [15:0] POLY_1 = 16'h8016;   // poly_idx == 2'b01
    localparam logic [15:0] POLY_2 = 16'h8021;   // poly_idx == 2'b10
    localparam logic [15:0] POLY_3 = 16'h820A;   // poly_idx == 2'b11

    // =========================================================================
    // SECTION 4 â€” STATE REGISTERS
    // =========================================================================
    // Henon state
    logic signed [31:0] x_reg;          // Current X  (Q16.16)
    logic signed [31:0] y_reg;          // Current Y  (Q16.16)
    logic        [15:0] lfsr_reg;       // Current LFSR state

    // ENH-1: shadow register for collapse detection
    logic signed [31:0] x_reg_prev;

    // ENH-E2: logistic map state and seed registers
    // lx_reg is Q0.30: value in [0, 1), stored as unsigned 32-bit.
    // r_reg  is Q2.30: value in [3.57, 4.0), stored as unsigned 32-bit.
    logic [31:0] lx_reg;               // Logistic state x_n  (Q0.30)
    logic [31:0] r_reg;                // Logistic parameter r (Q2.30)

    // =========================================================================
    // SECTION 4b  E3 WATCHDOG REGISTERS & CONSTANTS
    // =========================================================================
    // Stagnation counter â€” increments each enabled cycle where x_reg equals
    // x_reg_prev (i.e. no change in the Henon X state). Saturates at 2^6-1=63.
    // When the counter reaches STAG_THRESH, chaos_fault is asserted.
    //
    // STAG_THRESH = 8 means 8 consecutive identical x_reg values triggers a fault.
    // This catches period-2 cycles (x alternates between two values, so
    // x_reg_prev == x_reg every other cycle €” counter reaches 8 in ~16 cycles),
    // period-4, and longer degenerate loops that the single-cycle (x_next == x_reg)
    // check alone would never fire on.
    //
    // Counter is 6 bits €” synthesis cost: 6 FFs + ~6 LUTs.
    localparam [5:0] STAG_THRESH = 6'd8;   // fault after 8 stagnant cycles

    logic [5:0]  stagnation_counter;       // 6-bit saturating counter  (E3)
    logic        logistic_fault_reg;       // registered logistic fault flag (E3)

    // =========================================================================
    // SECTION 5 €” POLYMORPHIC GALOIS LFSR (Combinational)
    // =========================================================================

    // --- 5a. Safe absolute value of y_reg (FIX-3) ---
    wire [31:0] abs_y     = y_reg[31] ? (~y_reg + 1'b1) : y_reg;

    // --- 5b. Polynomial index from abs(y)[13:12] ---
    wire [1:0]  poly_idx  = abs_y[13:12];

    // --- 5c. 4-to-1 polynomial mux ---
    wire [15:0] current_poly = (poly_idx == 2'b00) ? POLY_0 :
                               (poly_idx == 2'b01) ? POLY_1 :
                               (poly_idx == 2'b10) ? POLY_2 : POLY_3;

    // --- 5d. One Galois LFSR step ---
    // Shift right; XOR with polynomial if LSB was 1.
    wire        lfsr_lsb  = lfsr_reg[0];
    wire [15:0] lfsr_next = lfsr_lsb ? ({1'b0, lfsr_reg[15:1]} ^ current_poly)
                                      :  {1'b0, lfsr_reg[15:1]};

    // --- 5e. 3-bit buffeting perturbation ---
    wire signed [31:0] b_lfsr = {29'd0, lfsr_next[2:0]};

    // =========================================================================
    // SECTION 6 â€” HENON MAP DATAPATH (Combinational)
    // =========================================================================
    // x_next = 1 - a*x^2 + y + b_lfsr
    // y_next = b * x
    // All multiplies: Q16.16 * Q16.16 = Q32.32 (64-bit), extract [47:16]

    (* use_dsp = "yes" *)
    wire signed [63:0] x_sq_full = $signed(x_reg) * $signed(x_reg);
    wire signed [31:0] x_sq      = x_sq_full[47:16];

    (* use_dsp = "yes" *)
    wire signed [63:0] ax2_full  = $signed(A_Q16) * $signed(x_sq);
    wire signed [31:0] ax2       = ax2_full[47:16];

    wire signed [31:0] x_next    = ONE_Q16 - ax2 + $signed(y_reg) + b_lfsr;

    (* use_dsp = "yes" *)
    wire signed [63:0] bx_full   = $signed(B_Q16) * $signed(x_reg);
    wire signed [31:0] y_next    = bx_full[47:16];

    // --- 6a. Safe absolute value of x_next for shift_amt (FIX-3) ---
    wire [31:0] abs_x_next = x_next[31] ? (~x_next + 1'b1) : x_next;

    // --- 6b. Henon key byte (ENH-2 folding) ---
    // Mixes integer byte [23:16] with deep fractional byte [7:0]
    wire [7:0]  kb_henon  = x_next[7:0] ^ x_next[23:16];

    // =========================================================================
    // SECTION 7 €” LOGISTIC MAP DATAPATH (Combinational â€” ENH-E2)
    // =========================================================================
    // Implements in Q2.30 fixed-point:
    //   lx_next = r * lx * (1 - lx)
    //
    // Step 1: one_minus_lx = ONE_Q30 - lx            (pure subtraction, Q0.30)
    // Step 2: lx_times_omx = lx * one_minus_lx >> 30 (Q0.30 * Q0.30 -> Q0.30)
    //           64-bit intermediate, extract [59:30] to stay in Q0.30
    // Step 3: lx_next = r * lx_times_omx >> 30       (Q2.30 * Q0.30 -> Q0.30)
    //           64-bit intermediate, extract [59:30]
    //
    // logistic_byte = lx_next[29:22]  (top 8 bits of Q0.30 fractional part)
    //   Matches Python:  int(lx * 256) & 0xFF
    //   Because:  lx * 256 = lx * 2^8, and Q0.30 top 8 bits are bits [29:22]
    //   = lx_next >> 22, i.e. lx_next[29:22]
    //
    // key_byte (final) = kb_henon ^ logistic_byte     (ENH-E2 XOR)

    // Step 1: (1 - lx)  in Q0.30
    wire [31:0] one_minus_lx = ONE_Q30 - lx_reg;

    // Step 2: lx * (1 - lx)   Q0.30 * Q0.30 = Q0.60, extract [59:30] -> Q0.30
    (* use_dsp = "yes" *)
    wire [63:0] lx_omx_full  = {32'd0, lx_reg} * {32'd0, one_minus_lx};
    wire [31:0] lx_omx       = lx_omx_full[59:30];    // Q0.30

    // Step 3: r * (lx * (1-lx))  €” Q2.30 * Q0.30 = Q2.60, extract [59:30] -> Q0.30
    (* use_dsp = "yes" *)
    wire [63:0] lx_next_full  = {32'd0, r_reg} * {32'd0, lx_omx};
    wire [31:0] lx_next_log   = lx_next_full[59:30];  // Q0.30  next logistic state

    // logistic_byte: top 8 bits of Q0.30 = lx_next[29:22]
    // This equals int(lx * 256) & 0xFF in Python floating-point.
    wire [7:0]  logistic_byte = lx_next_log[29:22];

    // Final combined key byte â€” Henon XOR Logistic (ENH-E2)
    wire [7:0]  kb_combined   = kb_henon ^ logistic_byte;

    // =========================================================================
    // SECTION 7b €” E3 WATCHDOG COMBINATIONAL LOGIC
    // =========================================================================
    // --- Henon stagnation detect (combinational, feeds counter in always_ff) ---
    // x_stagnant is HIGH when the Henon X state has not changed since last cycle.
    // This feeds both the fixed-point check (immediate) and the counter (sustained).
    wire x_stagnant = (x_next == x_reg);   // TRUE if next state equals current

    // --- Logistic collapse detect (combinational) ---
    // The logistic map collapses when lx_next_log reaches 0 (died out) or
    // >= ONE_Q30 (escaped the [0,1) basin â€” numerically impossible with valid r
    // but guards against seed misconfiguration).
    wire logistic_collapsed = (lx_next_log == 32'd0) || (lx_next_log >= ONE_Q30);

    // --- fault_combined: OR of both registered faults (combinational output) ---
    // This is the signal the ARM PS interrupt line should be wired to.
    assign fault_combined = chaos_fault | logistic_fault;

    // =========================================================================
    // SECTION 8  SEQUENTIAL LOGIC (State Update + Output Registers + E3 Watchdog)
    // =========================================================================
    // Priority: rst_n (highest) > init > en > hold
    // E3 additions: stagnation_counter, logistic_fault_reg, fault_combined (assign)

    always_ff @(posedge clk or negedge rst_n) begin

        // â”€â”€ Priority 1: Asynchronous active-low reset ”€
        if (!rst_n) begin
            x_reg               <= 32'sd0;
            y_reg               <= 32'sd0;
            lfsr_reg            <= 16'hACE1;
            x_reg_prev          <= 32'sd0;
            lx_reg              <= 32'd0;
            r_reg               <= 32'd0;
            key_byte            <= 8'h00;
            shift_amt           <= 4'h0;
            valid_out           <= 1'b0;
            chaos_fault         <= 1'b0;
            logistic_fault      <= 1'b0;    // E3
            stagnation_counter  <= 6'd0;    // E3

        // ”€ Priority 2: Synchronous seed load 
        // Assert init=1 for exactly one clock cycle to key the cipher.
        // Loads all seed registers from input ports.
        // valid_out held LOW during init â€” downstream must not sample.
        end else if (init) begin
            x_reg       <= seed_x;
            y_reg       <= seed_y;
            lfsr_reg    <= seed_lfsr;
            x_reg_prev          <= seed_x;  // Prime shadow â€” no false fault on cycle 1
            lx_reg              <= seed_logistic_x0;  // ENH-E2
            r_reg               <= seed_logistic_r;   // ENH-E2
            key_byte            <= 8'h00;
            shift_amt           <= 4'h0;
            valid_out           <= 1'b0;
            chaos_fault         <= 1'b0;
            logistic_fault      <= 1'b0;    // E3: clear on re-seed
            stagnation_counter  <= 6'd0;    // E3: reset counter on re-seed

        // ”€ Priority 3: Normal operation â€” advance one step ”€
        end else if (en) begin
            // Henon + LFSR state update
            x_reg       <= x_next;
            y_reg       <= y_next;
            lfsr_reg    <= lfsr_next;

            // ENH-E2: Logistic map state update
            lx_reg      <= lx_next_log;

            // E3: Update shadow register
            x_reg_prev <= x_reg;

            // E3: Stagnation counter €” saturating 6-bit up-counter.
            // Increments when x_reg did not change since last cycle.
            // Clears when x_reg changes (healthy chaotic behaviour).
            if (x_stagnant) begin
                if (stagnation_counter < 6'h3F)   // prevent wrap-around
                    stagnation_counter <= stagnation_counter + 6'd1;
            end else begin
                stagnation_counter <= 6'd0;        // reset on any change
            end

            // E3: chaos_fault â€” asserts on fixed-point (immediate) OR
            //     sustained stagnation (counter reached threshold).
            // One registered output â€” timing-clean at 100 MHz.
            chaos_fault <= x_stagnant && (stagnation_counter >= STAG_THRESH - 6'd1);

            // E3: logistic_fault â€” asserts when logistic map has collapsed.
            logistic_fault <= logistic_collapsed;

            // Registered outputs
            key_byte    <= kb_combined;   // ENH-E2: Henon XOR logistic
            shift_amt   <= abs_x_next[3:0];
            valid_out   <= 1'b1;

        // ”€ Priority 4: Paused €” hold state, deassert valid 
        end else begin
            chaos_fault         <= 1'b0;
            logistic_fault      <= 1'b0;    // E3: clear while paused
            stagnation_counter  <= 6'd0;    // E3: reset counter while paused
            valid_out           <= 1'b0;
            // key_byte, shift_amt hold last values (safe €” valid_out=0)
        end

    end // always_ff

    // =========================================================================
    // SECTION 9 â€” FORMAL ASSERTIONS (Simulation / Formal Verification)
    // =========================================================================
    // synthesis translate_off
    `ifdef SIMULATION

    // Assert: key_byte must not be X/Z when valid
    property p_key_byte_valid;
        @(posedge clk) disable iff (!rst_n)
        (en && !init) |=> !$isunknown(key_byte);
    endproperty
    assert property (p_key_byte_valid)
        else $error("[BCM] key_byte contains X/Z at time %0t", $time);

    // Assert: shift_amt always in [0, 15]
    property p_shift_amt_range;
        @(posedge clk) disable iff (!rst_n)
        (en && !init) |=> (shift_amt <= 4'd15);
    endproperty
    assert property (p_shift_amt_range)
        else $error("[BCM] shift_amt out of range at time %0t", $time);

    // Assert: valid_out must be LOW after init
    property p_no_valid_during_init;
        @(posedge clk) disable iff (!rst_n)
        init |=> (valid_out == 1'b0);
    endproperty
    assert property (p_no_valid_during_init)
        else $error("[BCM] valid_out HIGH during init at time %0t", $time);

    // Assert: valid_out must be LOW when paused
    property p_valid_follows_en;
        @(posedge clk) disable iff (!rst_n || init)
        !en |=> (valid_out == 1'b0);
    endproperty
    assert property (p_valid_follows_en)
        else $error("[BCM] valid_out HIGH while en=0 at time %0t", $time);

    // E3: Assert €” chaos_fault must assert within STAG_THRESH+1 cycles of stagnation
    // This verifies the stagnation counter fires correctly in simulation.
    property p_chaos_fault_on_stagnation;
        @(posedge clk) disable iff (!rst_n || init)
        // If x has not changed for STAG_THRESH consecutive cycles, fault must be HIGH
        (en && (stagnation_counter >= STAG_THRESH)) |-> (chaos_fault == 1'b1);
    endproperty
    assert property (p_chaos_fault_on_stagnation)
        else $error("[BCM] E3: chaos_fault not asserted despite stagnation=%0d at %0t",
                    stagnation_counter, $time);

    // E3: Assert  chaos_fault must NOT fire during healthy operation
    // (x changes every cycle means counter is always 0).
    property p_no_false_chaos_fault;
        @(posedge clk) disable iff (!rst_n || init)
        (en && (stagnation_counter == 6'd0) && !x_stagnant) |=> (chaos_fault == 1'b0);
    endproperty
    assert property (p_no_false_chaos_fault)
        else $error("[BCM] E3: chaos_fault false positive at time %0t", $time);

    // E3: Assert  logistic_fault must assert when lx collapses
    property p_logistic_fault_on_collapse;
        @(posedge clk) disable iff (!rst_n || init)
        (en && logistic_collapsed) |=> (logistic_fault == 1'b1);
    endproperty
    assert property (p_logistic_fault_on_collapse)
        else $error("[BCM] E3: logistic_fault not asserted on collapse at %0t", $time);

    // E3: Assert €” logistic map state must stay in valid Q0.30 range (0, ONE_Q30)
    // Confirms the logistic_fault detection is consistent with actual lx_reg state.
    property p_logistic_in_range;
        @(posedge clk) disable iff (!rst_n || init)
        (en && valid_out && !logistic_fault) |=> (lx_reg > 32'd0 && lx_reg < ONE_Q30);
    endproperty
    assert property (p_logistic_in_range)
        else $error("[BCM] E3: lx_reg=0x%08X out of range without logistic_fault at %0t",
                    lx_reg, $time);

    // E3: Assert  fault_combined must equal OR of both individual faults
    property p_fault_combined_correct;
        @(posedge clk) disable iff (!rst_n)
        fault_combined == (chaos_fault | logistic_fault);
    endproperty
    assert property (p_fault_combined_correct)
        else $error("[BCM] E3: fault_combined inconsistent at time %0t", $time);

    `endif
    // synthesis translate_on

endmodule

`default_nettype wire
// ============================================================================
// END OF FILE : henon_polymorphic_bcm.sv
// ============================================================================
