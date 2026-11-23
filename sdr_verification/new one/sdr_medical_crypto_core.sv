// ============================================================================
// FILE        : sdr_medical_crypto_core.sv
// MODULE      : sdr_medical_crypto_core
// PROJECT     : Hybrid AI-Chaotic Image Encryption on FPGA for IoT
// TEAM        : Chaoes FPGAers â€” SMC26-32  |  E-JUST
// BOARD       : PYNQ-Z2  (Xilinx Zynq-7000 xc7z020clg400-1)
// LANGUAGE    : SystemVerilog (IEEE 1800-2017)
//
// DESCRIPTION :
//   AXI4-Stream wrapper around henon_polymorphic_bcm.
//   Buffers 16-byte blocks, applies barrel-shift confusion then XOR diffusion,
//   and streams the resulting ciphertext out.
//
// UPDATES vs previous version:
//   E2 : Two new seed input ports (seed_logistic_r, seed_logistic_x0) wired
//        directly through to the BCM.  ARM PS writes these from SHA-256
//        digest bits [191:128] before asserting init_req.
//
//   E3 : Three status outputs promoted from the BCM to top-level ports:
//          chaos_fault    â€” Henon stagnation fault (period-1 + short-cycle)
//          logistic_fault â€” Logistic map collapse fault
//          fault_combined â€” OR of both; wire to ARM PS interrupt line
//        The always_ff block resets all fault-derived state on init_req
//        so the ARM PS can re-seed cleanly after any watchdog trigger.
//
// PORT CHANGES vs previous version:
//   ADDED inputs : seed_logistic_r [31:0], seed_logistic_x0 [31:0]
//   ADDED outputs: logistic_fault, fault_combined
//   UNCHANGED    : all existing ports
// ============================================================================

`default_nettype none

module sdr_medical_crypto_core (
    input  wire                clk,
    input  wire                rst_n,

    //  Key Exchange 
    // Assert init_req for exactly one cycle after writing all seeds.
    // ARM PS must write seeds in this order before asserting init_req:
    //   1. active_seed_x      (E4: full 32-bit from SHA-256)
    //   2. active_seed_y      (E4: full 32-bit from SHA-256)
    //   3. lfsr_seed          (E1: LFSR_INITIAL_SEED ^ TRNG_nonce)
    //   4. seed_logistic_r    (E2: r  in Q2.30, from SHA-256 bits [191:160])
    //   5. seed_logistic_x0   (E2: x0 in Q0.30, from SHA-256 bits [159:128])
    input  wire                init_req,
    input  wire signed [31:0]  active_seed_x,
    input  wire signed [31:0]  active_seed_y,
    input  wire        [15:0]  lfsr_seed,

    // E2: Logistic map seeds (Q2.30 fixed-point)
    // seed_logistic_r  : r  âˆˆ [3.57, 4.0]  â†’ int(r * 2^30)
    // seed_logistic_x0 : x0 âˆˆ (0.001, 0.999) â†’ int(x0 * 2^30)
    input  wire        [31:0]  seed_logistic_r,    // E2 â€” new
    input  wire        [31:0]  seed_logistic_x0,   // E2 â€” new

    // â”€â”€ AXI4-Stream Input 
    input  wire                valid_in,
    input  wire        [7:0]   data_in,

    // â”€â”€ AXI4-Stream Output 
    output reg                 valid_out,
    output reg         [7:0]   data_out,

    // â”€â”€ Status / Fault Outputs (E3 watchdog) 
    // All three are registered outputs from the BCM.
    // chaos_fault    : Henon map stagnation â€” fixed-point OR short-cycle.
    //                  ARM PS: assert init_req with fresh seeds on HIGH.
    // logistic_fault : Logistic map collapsed to 0 or boundary.
    //                  ARM PS: assert init_req with fresh seeds on HIGH.
    // fault_combined : chaos_fault | logistic_fault â€” wire to PS interrupt.
    //                  Use as the primary interrupt source on the ARM GIC.
    output wire                chaos_fault,        // E3 â€” Henon fault
    output wire                logistic_fault,     // E3 â€” new
    output wire                fault_combined      // E3 â€” new
);

    // =========================================================================
    // SECTION 1 €” BCM INSTANCE WIRES
    // =========================================================================
    wire [7:0] current_key;        // XOR diffusion key byte  (Henon ^ logistic)
    wire [3:0] current_shift_amt;  // Barrel shift amount for current block byte
    wire       bcm_valid_out;      // BCM AXI-Stream TVALID €” not used externally

    // =========================================================================
    // SECTION 2 €” BCM INSTANTIATION
    // =========================================================================
    // All five seed ports are connected.
    // All three E3 fault outputs are connected to top-level output ports.
    henon_polymorphic_bcm chaos_gen (
        // Clock & reset
        .clk              (clk),
        .rst_n            (rst_n),

        // Control
        .init             (init_req),
        .en               (valid_in),

        // Henon + LFSR seeds (E4, E1)
        .seed_x           (active_seed_x),
        .seed_y           (active_seed_y),
        .seed_lfsr        (lfsr_seed),

        // Logistic map seeds (E2 €” new)
        .seed_logistic_r  (seed_logistic_r),
        .seed_logistic_x0 (seed_logistic_x0),

        // Key stream outputs
        .key_byte         (current_key),
        .shift_amt        (current_shift_amt),
        .valid_out        (bcm_valid_out),

        // E3 fault outputs (all connected  none left undriven)
        .chaos_fault      (chaos_fault),
        .logistic_fault   (logistic_fault),
        .fault_combined   (fault_combined)
    );

    // =========================================================================
    // SECTION 3 â€” BLOCK BUFFERS
    // =========================================================================
    reg [7:0] rx_pt  [0:15];   // plaintext  bytes accumulating in current block
    reg [7:0] rx_key [0:15];   // key bytes  captured alongside each plaintext byte
    reg [3:0] rx_cnt;           // RX byte counter (0€“15)
    reg [3:0] rx_shift_amt;     // shift amount latched on first byte of each block

    reg [7:0] tx_ct  [0:15];   // completed ciphertext block ready for TX
    reg [3:0] tx_cnt;           // TX byte counter (015)
    reg       tx_active;        // HIGH while streaming tx_ct[]

    integer i;

    // =========================================================================
    // SECTION 4 €” SEQUENTIAL LOGIC
    // =========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_cnt       <= 4'd0;
            tx_cnt       <= 4'd0;
            tx_active    <= 1'b0;
            valid_out    <= 1'b0;
            data_out     <= 8'd0;
            rx_shift_amt <= 4'd0;

        end else if (init_req) begin
            // Re-key: clear pipeline state.
            // The BCM registers reset on the same init_req cycle so the
            // next valid_in byte will be encrypted with fresh seeds.
            rx_cnt       <= 4'd0;
            tx_cnt       <= 4'd0;
            tx_active    <= 1'b0;
            valid_out    <= 1'b0;
            // Note: rx_pt[], rx_key[], tx_ct[] are implicitly abandoned €”
            // any partially-buffered block is discarded on re-key, which is
            // correct behaviour (stale plaintext should never be transmitted).

        end else begin

            // â”€â”€ 1. TX Output Stream 
            // Stream out the completed ciphertext block byte-by-byte.
            if (tx_active) begin
                valid_out <= 1'b1;
                data_out  <= tx_ct[tx_cnt];
                if (tx_cnt == 4'd15) begin
                    tx_cnt    <= 4'd0;
                    tx_active <= 1'b0;
                end else begin
                    tx_cnt <= tx_cnt + 4'd1;
                end
            end else begin
                valid_out <= 1'b0;
            end

            // â”€â”€ 2. RX Input & Block Encryption Logic ”€
            if (valid_in) begin

                // Latch the shift amount on the first byte of each block.
                // current_shift_amt is combinational from the BCM so it
                // is stable one cycle before key_byte (which is registered).
                // Both key_byte and shift_amt are consumed in the same
                // always_ff block cycle, so the timing is consistent.
                if (rx_cnt == 4'd0) begin
                    rx_shift_amt <= current_shift_amt;
                end

                if (rx_cnt == 4'd15) begin
                    // Full block received  apply confusion then diffusion.
                    rx_cnt    <= 4'd0;
                    tx_active <= 1'b1;
                    tx_cnt    <= 4'd0;

                    for (i = 0; i < 16; i = i + 1) begin : block_transformation
                        automatic logic [3:0] orig_idx;
                        automatic logic [7:0] pt_val;
                        automatic logic [7:0] key_val;

                        // Confusion: circular-shift index
                        // Natural 4-bit wrapping performs modulo-16 automatically.
                        orig_idx = (i[3:0] - rx_shift_amt);

                        // The 15th byte arrives live on data_in this same cycle
                        // (it has not yet been stored in rx_pt[]).
                        // Its key byte arrives live on current_key.
                        pt_val  = (orig_idx == 4'd15) ? data_in     : rx_pt[orig_idx];
                        key_val = (i      == 4'd15)   ? current_key : rx_key[i];

                        // Diffusion: XOR with key byte
                        tx_ct[i] <= pt_val ^ key_val;
                    end

                end else begin
                    // Accumulate bytes and their corresponding key bytes.
                    rx_pt[rx_cnt]  <= data_in;
                    rx_key[rx_cnt] <= current_key;
                    rx_cnt         <= rx_cnt + 4'd1;
                end
            end // valid_in

        end
    end // always_ff

endmodule

`default_nettype wire
// ============================================================================
// END OF FILE : sdr_medical_crypto_core.sv
// ============================================================================
