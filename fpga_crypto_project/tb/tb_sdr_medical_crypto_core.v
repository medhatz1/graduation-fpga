`timescale 1ns/1ps

module tb_sdr_medical_crypto_core;

    parameter NUM_BLOCKS  = 4;
    parameter BLOCK_SIZE  = 16;
    parameter TOTAL_BYTES = NUM_BLOCKS * BLOCK_SIZE;  // 64

    parameter signed [31:0] SEED_X    = 32'sd16787;
    parameter signed [31:0] SEED_Y    = 32'sd6453;
    parameter        [15:0] LFSR_SEED = 16'hACE1;

    parameter CLK_PERIOD = 10;

    // DUT I/O
    reg                clk;
    reg                rst_n;
    reg                init_req;
    reg  signed [31:0] active_seed_x;
    reg  signed [31:0] active_seed_y;
    reg         [15:0] lfsr_seed;
    reg                valid_in;
    reg         [7:0]  data_in;
    wire               valid_out;
    wire        [7:0]  data_out;
    wire               chaos_fault;

    // Memory arrays
    reg [7:0] input_data    [0:TOTAL_BYTES-1];
    reg [7:0] expected_data [0:TOTAL_BYTES-1];
    reg [7:0] hw_output     [0:TOTAL_BYTES-1];

    integer out_idx;

    // DUT instantiation
    sdr_medical_crypto_core dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .init_req     (init_req),
        .active_seed_x(active_seed_x),
        .active_seed_y(active_seed_y),
        .lfsr_seed    (lfsr_seed),
        .valid_in     (valid_in),
        .data_in      (data_in),
        .valid_out    (valid_out),
        .data_out     (data_out),
        .chaos_fault  (chaos_fault)
    );

    // Clock
    initial clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    // Output capture
    always @(posedge clk) begin
        if (!rst_n) begin
            out_idx <= 0;
        end else if (valid_out) begin
            if (out_idx < TOTAL_BYTES) begin
                hw_output[out_idx] <= data_out;
                out_idx <= out_idx + 1;
            end
        end
    end

    // Chaos fault monitor
    always @(posedge clk) begin
        if (rst_n && chaos_fault)
            $display("[%0t ns] WARNING: chaos_fault asserted", $time);
    end

    // Task: send one 16-byte block
    task automatic send_block;
        input integer base_idx;
        integer j;
        begin
            for (j = 0; j < BLOCK_SIZE; j = j + 1) begin
                @(negedge clk);
                valid_in = 1'b1;
                data_in  = input_data[base_idx + j];
            end
            @(negedge clk);
            valid_in = 1'b0;
            repeat(BLOCK_SIZE) @(posedge clk);
        end
    endtask

    // Main stimulus
    integer blk;
    integer mismatch_count;
    integer k;

    initial begin
        $dumpfile("tb_sdr_medical_crypto_core.vcd");
        $dumpvars(0, tb_sdr_medical_crypto_core);

        $readmemh("input.hex",           input_data);
        $readmemh("expected_output.hex", expected_data);

        rst_n         = 1'b0;
        init_req      = 1'b0;
        valid_in      = 1'b0;
        data_in       = 8'h00;
        active_seed_x = SEED_X;
        active_seed_y = SEED_Y;
        lfsr_seed     = LFSR_SEED;

        repeat(5) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;

        @(negedge clk);
        init_req = 1'b1;
        @(negedge clk);
        init_req = 1'b0;

        @(negedge clk);

        $display("[%0t ns] Starting: %0d blocks x %0d bytes = %0d bytes",
                 $time, NUM_BLOCKS, BLOCK_SIZE, TOTAL_BYTES);

        for (blk = 0; blk < NUM_BLOCKS; blk = blk + 1) begin
            $display("[%0t ns] Sending block %0d", $time, blk);
            send_block(blk * BLOCK_SIZE);
        end

        @(posedge clk);
        if (out_idx < TOTAL_BYTES) begin
            $display("[%0t ns] Waiting for remaining %0d output bytes...",
                     $time, TOTAL_BYTES - out_idx);
            wait (out_idx >= TOTAL_BYTES);
        end
        @(posedge clk);

        $writememh("hw_output.hex", hw_output);
        $display("[%0t ns] hw_output.hex written (%0d bytes)", $time, TOTAL_BYTES);

        mismatch_count = 0;
        for (k = 0; k < TOTAL_BYTES; k = k + 1) begin
            if (hw_output[k] !== expected_data[k]) begin
                $display("[MISMATCH] byte %0d (blk %0d off %0d): hw=0x%02X exp=0x%02X",
                         k, k/BLOCK_SIZE, k%BLOCK_SIZE,
                         hw_output[k], expected_data[k]);
                mismatch_count = mismatch_count + 1;
            end
        end

        if (mismatch_count == 0)
            $display("[RESULT] ALL %0d bytes MATCH - HW matches SW golden model.", TOTAL_BYTES);
        else
            $display("[RESULT] %0d / %0d bytes MISMATCH - Check waveform.",
                     mismatch_count, TOTAL_BYTES);

        $display("[%0t ns] Simulation finished.", $time);
        $finish;
    end

    // Timeout watchdog
    initial begin
        #(CLK_PERIOD * 10000);
        $display("[%0t ns] TIMEOUT", $time);
        $finish;
    end

endmodule
