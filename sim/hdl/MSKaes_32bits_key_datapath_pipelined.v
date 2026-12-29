// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-S-2.0
// Copyright SIMPLE-Crypto Contributors.
// This source describes Open Hardware and is licensed under the CERN-OHL-S v2.
//
// Pipelined word-based AES key datapath
// Processes one 32-bit word per cycle
// Maintains full 128-bit key state across pipeline stages
//
// Input timing:
// - Accepts one 32-bit key word per cycle
// - 4 cycles needed to load full 128-bit key
// - Outputs one 32-bit key word per cycle for AddRoundKey
//
// Masking: Maintains share structure throughout (MSK-style)

module MSKaes_32bits_key_datapath_pipelined
#(
    parameter d = 2
)
(
    // Global
    clk,
    rst,
    
    // Control
    enable,           // Enable word processing this cycle
    init,             // Initialize: load new key (start of block)
    word_phase,       // Which word (0-3) is being processed
    add_from_sb,      // Add S-box output to key column
    rcon_update,      // Update RCON value
    rcon_inverse,     // Inverse mode for key schedule
    
    // Data input
    sh_key_word_in,   // One 32-bit key word per cycle
    sh_4bytes_from_SB, // Output from S-box (32 bits)
    
    // Data output
    sh_4bytes_to_rot_SB, // Key word to S-box (with rotation)
    sh_4bytes_to_AK,     // Key word for AddRoundKey (4 bytes)
    
    // Randomness
    rnd_rcon                    // Randomness for RCON masking
);

input clk;
input rst;
input enable;
input init;
input [1:0] word_phase;
input add_from_sb;
input rcon_update;
input rcon_inverse;

input [32*d-1:0] sh_key_word_in;
input [32*d-1:0] sh_4bytes_from_SB;

output [32*d-1:0] sh_4bytes_to_rot_SB;
output [32*d-1:0] sh_4bytes_to_AK;

input rnd_rcon;

// =========================================================================
// RCON Unit
// =========================================================================
// Generates masked RCON values for key schedule

wire [8*d-1:0] sh_rcon_b0;
MSKaes_rcon #(.d(d))
u_rcon (
    .clk(clk),
    .rst(rst),
    .mode_256(1'b0),
    .mode_192(1'b0),
    .update(rcon_update),
    .mask_rcon(1'b1),
    .sh_rcon(sh_rcon_b0),
    .inverse(rcon_inverse)
);

// =========================================================================
// Key Storage: Four 32-bit columns (128-bit total)
// =========================================================================
// col[0] = W[0], W[1], W[2], W[3]   (first column)
// col[1] = W[4], W[5], W[6], W[7]   (second column)
// col[2] = W[8], W[9], W[10], W[11] (third column)
// col[3] = W[12], W[13], W[14], W[15] (last column)

reg [32*d-1:0] key_col [3:0];   // Four 32-bit columns

genvar i;
generate
for (i = 0; i < 4; i = i + 1) begin : key_col_regs
    wire [32*d-1:0] key_col_in;
    wire [32*d-1:0] key_col_out = key_col[i];
    
    // Input mux: new word from input or computed new value
    wire [32*d-1:0] key_col_computed;
    wire should_update = enable & ((word_phase == i) | init);
    
    MSKmux #(.d(d), .count(32))
    u_key_col_mux (
        .sel(should_update),
        .in_true(init ? sh_key_word_in : key_col_computed),
        .in_false(key_col_out),
        .out(key_col_in)
    );
    
    MSKregEn #(.d(d), .count(32))
    u_key_col_reg (
        .clk(clk),
        .en(should_update),
        .in(key_col_in),
        .out(key_col[i])
    );
end
endgenerate

// =========================================================================
// Key Column Computation Logic (Word-based key schedule)
// =========================================================================

// Current column outputs
wire [32*d-1:0] col0 = key_col[0];
wire [32*d-1:0] col1 = key_col[1];
wire [32*d-1:0] col2 = key_col[2];
wire [32*d-1:0] col3 = key_col[3];

// Compute new key columns based on phase
// In AES-128:
// W[4] = W[0] XOR SubWord(RotWord(W[3])) XOR Rcon
// W[5] = W[1] XOR W[4]
// W[6] = W[2] XOR W[5]
// W[7] = W[3] XOR W[6]

// S-box output with rotation (from previous cycle)
wire [32*d-1:0] sb_rot_output;
wire [8*d-1:0] sb_byte [3:0];
generate
for (i = 0; i < 4; i = i + 1) begin : sb_rot_assign
    assign sb_byte[i] = sh_4bytes_from_SB[i*8*d +: 8*d];
end
endgenerate

// Rotated S-box output: [3,0,1,2] rotation
assign sb_rot_output = {sb_byte[0], sb_byte[3], sb_byte[2], sb_byte[1]};

// RCON addition (only to first byte of col0 update)
wire [8*d-1:0] rcon_added_byte;
MSKxor #(.d(d), .count(8))
u_xor_rcon (
    .ina(sb_byte[0]),
    .inb(sh_rcon_b0),
    .out(rcon_added_byte)
);

wire [32*d-1:0] sb_rot_with_rcon;
assign sb_rot_with_rcon = {sb_byte[3], sb_byte[2], sb_byte[1], rcon_added_byte};

// Mux to select S-box output with or without RCON
wire [32*d-1:0] sb_output_selected;
MSKmux #(.d(d), .count(32))
u_mux_rcon_sel (
    .sel(add_from_sb),
    .in_true(sb_rot_with_rcon),
    .in_false({(32*d){1'b0}}),
    .out(sb_output_selected)
);

// =========================================================================
// Column Update Logic (Combinatorial XORs)
// =========================================================================

wire [32*d-1:0] new_col0_w, new_col1_w, new_col2_w, new_col3_w;

// new_col0 = old_col0 XOR sb_rot_rcon
MSKxor #(.d(d), .count(32))
u_xor_col0 (
    .ina(col0),
    .inb(sb_output_selected),
    .out(new_col0_w)
);

// new_col1 = old_col1 XOR new_col0
MSKxor #(.d(d), .count(32))
u_xor_col1 (
    .ina(col1),
    .inb(new_col0_w),
    .out(new_col1_w)
);

// new_col2 = old_col2 XOR new_col1
MSKxor #(.d(d), .count(32))
u_xor_col2 (
    .ina(col2),
    .inb(new_col1_w),
    .out(new_col2_w)
);

// new_col3 = old_col3 XOR new_col2
MSKxor #(.d(d), .count(32))
u_xor_col3 (
    .ina(col3),
    .inb(new_col2_w),
    .out(new_col3_w)
);

// =========================================================================
// Output routing
// =========================================================================

// Key word to S-box: select based on phase and mode
wire [32*d-1:0] key_to_sb_word;
wire [32*d-1:0] key_to_sb_rotated;

// Mux to select which column based on phase
wire [32*d-1:0] key_word_selected;
wire [1:0] key_word_sel = word_phase;

generate
if (d == 2) begin : sel_key_word
    // Simple selector for 4 columns (would use case or decoder for efficiency)
    wire [32*d-1:0] candidates [3:0];
    assign candidates[0] = col0;
    assign candidates[1] = col1;
    assign candidates[2] = col2;
    assign candidates[3] = col3;
    
    // 4-way mux using cascaded 2-to-1 muxes
    wire [32*d-1:0] mux_01, mux_23, mux_final;
    MSKmux #(.d(d), .count(32))
    u_mux_01 (.sel(key_word_sel[0]), .in_true(candidates[1]), .in_false(candidates[0]), .out(mux_01));
    MSKmux #(.d(d), .count(32))
    u_mux_23 (.sel(key_word_sel[0]), .in_true(candidates[3]), .in_false(candidates[2]), .out(mux_23));
    MSKmux #(.d(d), .count(32))
    u_mux_hi (.sel(key_word_sel[1]), .in_true(mux_23), .in_false(mux_01), .out(key_word_selected));
end
endgenerate

// Apply rotation for S-box input [1,2,3,0]
wire [8*d-1:0] kw [3:0];
generate
for (i = 0; i < 4; i = i + 1) begin : key_word_bytes
    assign kw[i] = key_word_selected[i*8*d +: 8*d];
end
endgenerate

assign key_to_sb_rotated = {kw[3], kw[0], kw[1], kw[2]};

// Gate with enable
wire [32*d-1:0] zeros32;
MSKcst #(.d(d), .count(32))
u_zeros32 (.cst(32'b0), .out(zeros32));

MSKmux #(.d(d), .count(32))
u_mux_output_gate (
    .sel(enable),
    .in_true(key_to_sb_rotated),
    .in_false(zeros32),
    .out(sh_4bytes_to_rot_SB)
);

// Key for AddRoundKey: select based on phase
MSKmux #(.d(d), .count(32))
u_mux_output_ak (
    .sel(enable),
    .in_true(key_word_selected),
    .in_false(zeros32),
    .out(sh_4bytes_to_AK)
);

endmodule
