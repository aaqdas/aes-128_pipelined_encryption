// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-S-2.0

// One pipelined AES-128 encryption round (masked, HPC scheme).
// Chain 10 instances for full AES-128 encryption pipeline.
//
// Latency: 4 clock cycles (determined by gen_sbox's internal pipeline).
// Operations: SubBytes -> ShiftRows -> [MixColumns] -> AddRoundKey
//
// The Sbox internal pipeline registers act as the inter-stage registers;
// no additional registers are needed between chained instances.  The
// combinatorial outputs of each instance (state_out) feed directly into
// the Sbox inputs of the next instance, which latch on the next rising edge.
//
// State/key byte indexing (column-major shbus convention):
//   bus[8*d*i +: 8*d] = byte i, for i in 0..15
//   Row r = i%4, Col c = i/4; column c = bytes {4c, 4c+1, 4c+2, 4c+3}
//
// ShiftRows source permutation (output byte j <- sbox output sr_src[j]):
//   sr_src = {0,5,10,15, 4,9,14,3, 8,13,2,7, 12,1,6,11}
//
// AddRoundKey: sharewise XOR with rk (static constant during pipeline run).
// rk is applied combinatorially after the Sbox output; since rk is a
// registered constant set once by the key schedule, timing is always met.

`ifndef NSHARES
`define NSHARES 2
`endif

module MSKaes_round_enc
#(
    parameter integer d          = `NSHARES,
    parameter integer LAST_ROUND = 0   // 1 = skip MixColumns (round 10)
)
(
    clk,
    state_in,   // [128*d-1:0] state with prev AddRoundKey already applied
    rk,         // [128*d-1:0] round key (static); XOR'd after SB/SR/MC
    rnd_bus0w,  // [16*rnd_bus0-1:0] fresh randomness for 16 Sboxes
    rnd_bus1w,  // [16*rnd_bus1-1:0]
    rnd_bus2w,  // [16*rnd_bus2-1:0]
    rnd_bus3w,  // [16*rnd_bus3-1:0]
    state_out   // [128*d-1:0] valid 4 cycles after state_in is applied
);

`include "canright_aes_sbox_dual.vh"

input clk;
input  [128*d-1:0]      state_in;
input  [128*d-1:0]      rk;
input  [16*rnd_bus0-1:0] rnd_bus0w;
input  [16*rnd_bus1-1:0] rnd_bus1w;
input  [16*rnd_bus2-1:0] rnd_bus2w;
input  [16*rnd_bus3-1:0] rnd_bus3w;
output [128*d-1:0]      state_out;

// ---- SubBytes: 16 parallel masked Sboxes (one per byte) ----
wire [8*d-1:0] sb_in  [16];
wire [8*d-1:0] sb_out [16];

genvar i;
generate
for (i = 0; i < 16; i = i+1) begin: gen_sbox_byte
    assign sb_in[i] = state_in[8*d*i +: 8*d];

    gen_sbox #(.d(d)) sbox_inst (
        .clk       (clk),
        .i0        (sb_in[i][0*d +: d]),
        .i1        (sb_in[i][1*d +: d]),
        .i2        (sb_in[i][2*d +: d]),
        .i3        (sb_in[i][3*d +: d]),
        .i4        (sb_in[i][4*d +: d]),
        .i5        (sb_in[i][5*d +: d]),
        .i6        (sb_in[i][6*d +: d]),
        .i7        (sb_in[i][7*d +: d]),
        .rnd_bus0w (rnd_bus0w[i*rnd_bus0 +: rnd_bus0]),
        .rnd_bus1w (rnd_bus1w[i*rnd_bus1 +: rnd_bus1]),
        .rnd_bus2w (rnd_bus2w[i*rnd_bus2 +: rnd_bus2]),
        .rnd_bus3w (rnd_bus3w[i*rnd_bus3 +: rnd_bus3]),
        .inverse   (1'b0),
        .o0        (sb_out[i][0*d +: d]),
        .o1        (sb_out[i][1*d +: d]),
        .o2        (sb_out[i][2*d +: d]),
        .o3        (sb_out[i][3*d +: d]),
        .o4        (sb_out[i][4*d +: d]),
        .o5        (sb_out[i][5*d +: d]),
        .o6        (sb_out[i][6*d +: d]),
        .o7        (sb_out[i][7*d +: d])
    );
end
endgenerate

// ---- ShiftRows: static wire permutation ----
// Byte at (row r, col c) maps to output (row r, col (c-r) mod 4).
// output[j] <- sb_out[sr_src[j]]:
//   sr_src = {0,5,10,15, 4,9,14,3, 8,13,2,7, 12,1,6,11}
wire [8*d-1:0] sr_out [16];
assign sr_out[0]  = sb_out[0];
assign sr_out[1]  = sb_out[5];
assign sr_out[2]  = sb_out[10];
assign sr_out[3]  = sb_out[15];
assign sr_out[4]  = sb_out[4];
assign sr_out[5]  = sb_out[9];
assign sr_out[6]  = sb_out[14];
assign sr_out[7]  = sb_out[3];
assign sr_out[8]  = sb_out[8];
assign sr_out[9]  = sb_out[13];
assign sr_out[10] = sb_out[2];
assign sr_out[11] = sb_out[7];
assign sr_out[12] = sb_out[12];
assign sr_out[13] = sb_out[1];
assign sr_out[14] = sb_out[6];
assign sr_out[15] = sb_out[11];

// ---- MixColumns: 4 columns (combinatorial) ----
// Column c: bytes sr_out[4c], sr_out[4c+1], sr_out[4c+2], sr_out[4c+3]
// MSKaesMC is purely combinatorial (fv_latency=0).
wire [128*d-1:0] mc_out;

generate
if (LAST_ROUND == 0) begin: gen_mc
    genvar c;
    for (c = 0; c < 4; c = c+1) begin: gen_mc_col
        MSKaesMC #(.d(d)) mc_inst (
            .a0 (sr_out[4*c+0]),
            .a1 (sr_out[4*c+1]),
            .a2 (sr_out[4*c+2]),
            .a3 (sr_out[4*c+3]),
            .b0 (mc_out[8*d*(4*c+0) +: 8*d]),
            .b1 (mc_out[8*d*(4*c+1) +: 8*d]),
            .b2 (mc_out[8*d*(4*c+2) +: 8*d]),
            .b3 (mc_out[8*d*(4*c+3) +: 8*d])
        );
    end
end else begin: gen_no_mc
    // Last round: bypass MixColumns
    genvar b;
    for (b = 0; b < 16; b = b+1) begin: gen_bypass
        assign mc_out[8*d*b +: 8*d] = sr_out[b];
    end
end
endgenerate

// ---- AddRoundKey: sharewise XOR with (static) rk ----
// rk is set once by the key schedule and never changes during pipeline
// operation.  Bitwise XOR of the shbus vectors equals sharewise XOR.
assign state_out = mc_out ^ rk;

endmodule
