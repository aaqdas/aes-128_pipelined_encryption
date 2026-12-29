// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-S-2.0
// Copyright SIMPLE-Crypto Contributors.
// This source describes Open Hardware and is licensed under the CERN-OHL-S v2.
//
// Pipelined word-based AES state datapath
// Processes one 32-bit word (column) per cycle
// Maintains full 128-bit state across pipeline stages
//
// Input timing:
// - Accepts one 32-bit state word per cycle
// - 4 cycles needed to process full 128-bit block
// - Outputs one 32-bit word per cycle after S-box and key addition
//
// Masking: Maintains share structure throughout (MSK-style)

module MSKaes_32bits_state_datapath_pipelined
#(
    parameter d = 2
)
(
    // Global
    clk,
    rst,
    
    // Control
    enable,           // Enable word processing this cycle
    init,             // Initialize: load new state (start of block)
    word_phase,       // Which column (0-3) is being processed
    last_round,       // Last round: no MixColumns
    
    // Data input
    sh_state_word_in,    // One 32-bit state word per cycle
    sh_4bytes_from_SB,   // Output from S-box
    sh_4bytes_from_key,  // Key word for AddRoundKey
    
    // Data output
    sh_4bytes_to_SB,   // State word to S-box (post-AddKey, post-MC)
    sh_state_word_out  // Output state word
);

input clk;
input rst;
input enable;
input init;
input [1:0] word_phase;
input last_round;

input [32*d-1:0] sh_state_word_in;
input [32*d-1:0] sh_4bytes_from_SB;
input [32*d-1:0] sh_4bytes_from_key;

output [32*d-1:0] sh_4bytes_to_SB;
output [32*d-1:0] sh_state_word_out;

// =========================================================================
// State Storage: Four 32-bit columns (128-bit total)
// =========================================================================

reg [32*d-1:0] state_col [3:0];   // Four 32-bit columns

genvar i;
generate
for (i = 0; i < 4; i = i + 1) begin : state_col_regs
    wire [32*d-1:0] state_col_in;
    wire [32*d-1:0] state_col_out = state_col[i];
    
    // Input mux: new word from input or processed value
    wire [32*d-1:0] state_col_computed;
    wire should_update = enable & ((word_phase == i) | init);
    
    MSKmux #(.d(d), .count(32))
    u_state_col_mux (
        .sel(should_update),
        .in_true(init ? sh_state_word_in : state_col_computed),
        .in_false(state_col_out),
        .out(state_col_in)
    );
    
    MSKregEn #(.d(d), .count(32))
    u_state_col_reg (
        .clk(clk),
        .en(should_update),
        .in(state_col_in),
        .out(state_col[i])
    );
end
endgenerate

// =========================================================================
// Column Selection for Processing
// =========================================================================

wire [32*d-1:0] col0 = state_col[0];
wire [32*d-1:0] col1 = state_col[1];
wire [32*d-1:0] col2 = state_col[2];
wire [32*d-1:0] col3 = state_col[3];

wire [32*d-1:0] col_selected;

generate
if (d == 2) begin : sel_state_col
    wire [32*d-1:0] candidates [3:0];
    assign candidates[0] = col0;
    assign candidates[1] = col1;
    assign candidates[2] = col2;
    assign candidates[3] = col3;
    
    wire [32*d-1:0] mux_01, mux_23, mux_final;
    MSKmux #(.d(d), .count(32))
    u_mux_01 (.sel(word_phase[0]), .in_true(candidates[1]), .in_false(candidates[0]), .out(mux_01));
    MSKmux #(.d(d), .count(32))
    u_mux_23 (.sel(word_phase[0]), .in_true(candidates[3]), .in_false(candidates[2]), .out(mux_23));
    MSKmux #(.d(d), .count(32))
    u_mux_hi (.sel(word_phase[1]), .in_true(mux_23), .in_false(mux_01), .out(col_selected));
end
endgenerate

// =========================================================================
// AddRoundKey: XOR with key word
// =========================================================================

wire [32*d-1:0] after_add_key;
MSKxor #(.d(d), .count(32))
u_xor_add_key (
    .ina(col_selected),
    .inb(sh_4bytes_from_key),
    .out(after_add_key)
);

// =========================================================================
// MixColumns: Process through MixColumns if not last round
// =========================================================================

wire [32*d-1:0] after_mc;

// Extract bytes
wire [8*d-1:0] after_add_key_bytes [3:0];
generate
for (i = 0; i < 4; i = i + 1) begin : extract_bytes
    assign after_add_key_bytes[i] = after_add_key[i*8*d +: 8*d];
end
endgenerate

// MixColumns unit
MSKaesMC #(.d(d))
u_mc (
    .a0(after_add_key_bytes[0]),
    .a1(after_add_key_bytes[1]),
    .a2(after_add_key_bytes[2]),
    .a3(after_add_key_bytes[3]),
    .b0(after_mc[0 +: 8*d]),
    .b1(after_mc[8*d +: 8*d]),
    .b2(after_mc[16*d +: 8*d]),
    .b3(after_mc[24*d +: 8*d])
);

// Mux: last round bypass MixColumns
wire [32*d-1:0] zeros32;
MSKcst #(.d(d), .count(32))
u_zeros32 (.cst(32'b0), .out(zeros32));

wire [32*d-1:0] after_mc_selected;
MSKmux #(.d(d), .count(32))
u_mux_mc_bypass (
    .sel(last_round),
    .in_true(after_add_key),
    .in_false(after_mc),
    .out(after_mc_selected)
);

// =========================================================================
// Output to S-box (gated)
// =========================================================================

MSKmux #(.d(d), .count(32))
u_mux_output_sbox (
    .sel(enable),
    .in_true(after_mc_selected),
    .in_false(zeros32),
    .out(sh_4bytes_to_SB)
);

// =========================================================================
// Update column with S-box output and prepare new column value
// =========================================================================

// The new column value comes from:
// new_col = old_col XOR SB_output (for 32-bit word path)
// But we need to update the full state with this
// However, in a pipelined design, we're updating word-by-word

// For the state update during ShiftRows + SubBytes:
// Each column gets updated with its own S-box output
// The S-box output is used to compute the next round's input

wire [32*d-1:0] new_col_computed;
MSKxor #(.d(d), .count(32))
u_xor_sbox_update (
    .ina(col_selected),
    .inb(sh_4bytes_from_SB),
    .out(new_col_computed)
);

// =========================================================================
// State word output and Column update
// =========================================================================

// For encryption: output the result after S-box processing
// This is the state after one full round's SubBytes applied

// Update the appropriate column with the S-box output
// This represents the state progression through the round
wire [32*d-1:0] state_col_next [3:0];

generate
for (i = 0; i < 4; i = i + 1) begin : compute_col_updates
    // Each column is updated when its phase is active
    wire is_current_phase = (word_phase == i);
    
    MSKmux #(.d(d), .count(32))
    u_col_update_mux (
        .sel(is_current_phase & enable),
        .in_true(new_col_computed),
        .in_false(state_col[i]),
        .out(state_col_next[i])
    );
end
endgenerate

// =========================================================================
// Output routing
// =========================================================================

MSKmux #(.d(d), .count(32))
u_mux_output_word (
    .sel(enable),
    .in_true(col_selected),
    .in_false(zeros32),
    .out(sh_state_word_out)
);

endmodule
