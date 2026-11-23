// ==========================================================================
//  henon_polymorphic_bcm — Behavioural Simulation Model
//  For use in the sdr_medical_crypto_core verification testbench only.
//  NOT for synthesis.
// ==========================================================================
//
//  Timing contract (matches sdr_medical_crypto_core RTL assumptions)
//  ----------------------------------------------------------------
//  key_byte  and  shift_amt  are COMBINATORIAL outputs derived from the
//  CURRENT stored state.  On every posedge clk where en==1 (and init==0),
//  the state advances: (x,y,lfsr) ← (x_next, y_next, lfsr_next).
//
//  Henon fixed-point arithmetic (Q16 integers, same as Python model)
//  -----------------------------------------------------------------
//    x_sq    = (x × x)      >> 16          -- Q32 product, drop lower word
//    ax2     = (A_Q16 × x_sq) >> 16
//    x_next  = ONE_Q16 − ax2 + y + b_lfsr
//    y_next  = (B_Q16 × x)  >> 16
//    key_byte  = x_next[7:0] ^ x_next[23:16]
//    shift_amt = |x_next|[3:0]
//
//  LFSR (16-bit, Galois form, poly selected by |y|[13:12])
//  --------------------------------------------------------
//    lfsr_next = (lfsr >> 1) ^ (POLY[|y|[13:12]] & {16{lfsr[0]}})
//    b_lfsr    = lfsr_next[2:0]      -- feeds into x_next
// ==========================================================================

`timescale 1ns/1ps

module henon_polymorphic_bcm (
    input  wire                clk,
    input  wire                rst_n,
    input  wire                init,
    input  wire signed [31:0]  seed_x,
    input  wire signed [31:0]  seed_y,
    input  wire        [15:0]  seed_lfsr,
    input  wire                en,
    output wire        [7:0]   key_byte,
    output wire        [3:0]   shift_amt,
    output wire                valid_out,   // unused — tied low
    output wire                chaos_fault  // simplified — tied low
);

    // ── Constants ────────────────────────────────────────────────────────
    localparam signed [31:0] A_Q16   = 32'sd91750;
    localparam signed [31:0] B_Q16   = 32'sd19660;
    localparam signed [31:0] ONE_Q16 = 32'sd65536;

    // LFSR polynomials (Galois, as used in Python reference)
    reg [15:0] LFSR_POLY [0:3];
    initial begin
        LFSR_POLY[0] = 16'hB400;
        LFSR_POLY[1] = 16'h8016;
        LFSR_POLY[2] = 16'h8021;
        LFSR_POLY[3] = 16'h820A;
    end

    // ── State registers ──────────────────────────────────────────────────
    reg signed [31:0] x;
    reg signed [31:0] y;
    reg        [15:0] lfsr_state;

    // ── Absolute value helpers ───────────────────────────────────────────
    wire signed [31:0] abs_y;
    assign abs_y = y[31] ? -y : y;   // |y|  (safe: Henon values stay far from -2^31)

    // ── LFSR next-state (combinatorial from current state) ───────────────
    wire [1:0]  poly_idx;
    assign poly_idx = abs_y[13:12];               // bits [13:12] of |y|

    wire        lsb_lfsr;
    assign lsb_lfsr = lfsr_state[0];

    wire [15:0] lfsr_shifted;
    assign lfsr_shifted = {1'b0, lfsr_state[15:1]};   // logical right shift

    wire [15:0] lfsr_next;
    assign lfsr_next = lsb_lfsr ? (lfsr_shifted ^ LFSR_POLY[poly_idx])
                                 : lfsr_shifted;

    // ── b_lfsr: lower 3 bits of lfsr_next, zero-extended to signed 32-bit ──
    wire signed [31:0] b_lfsr;
    assign b_lfsr = {{29{1'b0}}, lfsr_next[2:0]};

    // ── Henon map: combinatorial x_next, y_next ──────────────────────────
    //  x_sq = (x * x) >> 16  (both operands signed → 64-bit signed product)
    wire signed [63:0] x_sq_wide;
    assign x_sq_wide = x * x;
    wire signed [31:0] x_sq;
    assign x_sq = x_sq_wide[47:16];   // arithmetic right-shift by 16

    //  ax2 = (A_Q16 * x_sq) >> 16
    wire signed [63:0] ax2_wide;
    assign ax2_wide = A_Q16 * x_sq;
    wire signed [31:0] ax2;
    assign ax2 = ax2_wide[47:16];

    //  x_next = ONE_Q16 − ax2 + y + b_lfsr
    wire signed [31:0] x_next;
    assign x_next = ONE_Q16 - ax2 + y + b_lfsr;

    //  y_next = (B_Q16 * x) >> 16
    wire signed [63:0] y_next_wide;
    assign y_next_wide = B_Q16 * x;
    wire signed [31:0] y_next;
    assign y_next = y_next_wide[47:16];

    // ── Output derivation (from x_next) ──────────────────────────────────
    assign key_byte  = x_next[7:0] ^ x_next[23:16];  // XOR byte-0 with byte-2

    wire signed [31:0] abs_x_next;
    assign abs_x_next = x_next[31] ? -x_next : x_next;
    assign shift_amt  = abs_x_next[3:0];               // lower 4 bits of |x_next|

    assign valid_out  = 1'b0;
    assign chaos_fault = 1'b0;

    // ── Sequential state update ───────────────────────────────────────────
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            x          <= 32'sd0;
            y          <= 32'sd0;
            lfsr_state <= 16'h0000;
        end else if (init) begin
            // Load seeds (priority over en)
            x          <= seed_x;
            y          <= seed_y;
            lfsr_state <= seed_lfsr;
        end else if (en) begin
            // Advance state
            x          <= x_next;
            y          <= y_next;
            lfsr_state <= lfsr_next;
        end
    end

endmodule
