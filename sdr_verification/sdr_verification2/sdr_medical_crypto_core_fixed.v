module sdr_medical_crypto_core (
    input  wire                clk,
    input  wire                rst_n,

    // Key Exchange 
    input  wire                init_req,
    input  wire signed [31:0] active_seed_x,
    input  wire signed [31:0] active_seed_y,
    input  wire        [15:0] lfsr_seed,

    // AXI4-Stream Input
    input  wire                valid_in,
    input  wire [7:0]          data_in,

    // AXI4-Stream Output
    output reg                 valid_out,
    output reg  [7:0]          data_out,
    
    // Status
    output wire                chaos_fault
);

    // Internal Wires from Chaos Generator
    wire [7:0] current_key;
    wire [3:0] current_shift_amt;

    henon_polymorphic_bcm chaos_gen (
        .clk        (clk),
        .rst_n      (rst_n),
        .init       (init_req),
        .seed_x     (active_seed_x),
        .seed_y     (active_seed_y),
        .seed_lfsr  (lfsr_seed),
        .en         (valid_in),
        .key_byte   (current_key),
        .shift_amt  (current_shift_amt),
        .valid_out  (),
        .chaos_fault(chaos_fault)
    );

    // Buffers
    reg [7:0] rx_pt  [0:15];
    reg [7:0] rx_key [0:15];
    reg [3:0] rx_cnt;
    reg [3:0] rx_shift_amt;

    reg [7:0] tx_ct  [0:15];
    reg [3:0] tx_cnt;
    reg       tx_active;

    // Loop variable and temporaries (no automatic)
    integer i;
    reg [3:0] orig_idx;
    reg [7:0] pt_val;
    reg [7:0] key_val;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rx_cnt       <= 4'd0;
            tx_cnt       <= 4'd0;
            tx_active    <= 1'b0;
            valid_out    <= 1'b0;
            data_out     <= 8'd0;
            rx_shift_amt <= 4'd0;
        end else if (init_req) begin
            rx_cnt       <= 4'd0;
            tx_cnt       <= 4'd0;
            tx_active    <= 1'b0;
            valid_out    <= 1'b0;
        end else begin
            // 1. TX Output Stream Logic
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

            // 2. RX Input & Permutation Logic
            if (valid_in) begin
                // Latch shift_amt on first byte of block
                if (rx_cnt == 4'd0)
                    rx_shift_amt <= current_shift_amt;

                if (rx_cnt == 4'd15) begin
                    rx_cnt    <= 4'd0;
                    tx_active <= 1'b1;
                    tx_cnt    <= 4'd0;

                    for (i = 0; i < 16; i = i + 1) begin
                        orig_idx = (i[3:0] - rx_shift_amt);  // 4-bit wrap
                        pt_val   = (orig_idx == 4'd15) ? data_in    : rx_pt[orig_idx];
                        key_val  = (i[3:0]   == 4'd15) ? current_key : rx_key[i];
                        tx_ct[i] <= pt_val ^ key_val;
                    end
                end else begin
                    rx_pt[rx_cnt]  <= data_in;
                    rx_key[rx_cnt] <= current_key;
                    rx_cnt         <= rx_cnt + 4'd1;
                end
            end
        end
    end
endmodule
