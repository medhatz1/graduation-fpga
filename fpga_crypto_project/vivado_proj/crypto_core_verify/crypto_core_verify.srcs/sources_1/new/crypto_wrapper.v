`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 05/10/2026 11:53:38 PM
// Design Name: 
// Module Name: crypto_wrapper
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


module crypto_wrapper (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        valid_in,
    input  wire [7:0]  data_in,
    output wire        valid_out,
    output wire [7:0]  data_out
);

    // Fixed seeds for synthesis
    localparam signed [31:0] SEED_X = 32'sd16787;
    localparam signed [31:0] SEED_Y = 32'sd6453;
    localparam [15:0] LFSR_SEED = 16'hACE1;

    reg init_req;
    initial init_req = 1'b0;  // Auto-init on FPGA power-up

    sdr_medical_crypto_core dut (
        .clk(clk),
        .rst_n(rst_n),
        .init_req(init_req),
        .active_seed_x(SEED_X),
        .active_seed_y(SEED_Y),
        .lfsr_seed(LFSR_SEED),
        .valid_in(valid_in),
        .data_in(data_in),
        .valid_out(valid_out),
        .data_out(data_out),
        .chaos_fault()  // Not used
    );

endmodule