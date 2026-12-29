// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-S-2.0

// Iterative AES-128 key schedule (masked, HPC scheme).
// Generates round keys RK0..RK10 from a 128*d-bit masked input key.
//
// Timing (from start=1):
//   - Cycle 0 (start pulse): RK0 latched; key state loaded.
//   - Each of 10 key-expansion rounds takes 5 clock cycles:
//       sub-cycle 0 : idle (key state just updated; Sbox inputs driven)
//       sub-cycles 1-4: Sbox pipeline (4 cycles, gen_sbox latency)
//     At the end of sub-cycle 4, the new key state is computed and
//     registered; the corresponding RK is stored.
//   - done=1 after 51 cycles.
//
// Key state layout (shbus convention, column-major):
//   key_state[8*d*i +: 8*d] = byte i of the 128-bit state (i=0..15)
//   Word c (32 bits) = key_state[32*d*c +: 32*d] = bytes {4c,4c+1,4c+2,4c+3}
//
// AES-128 key expansion per round i (1..10):
//   temp  = SubWord(RotWord(W3)) XOR RCON[i]   (4-byte, in masked domain)
//   W0'   = W0 XOR temp
//   W1'   = W1 XOR W0'
//   W2'   = W2 XOR W1'
//   W3'   = W3 XOR W2'
//
// RotWord: rotate 4-byte word left by 1 byte (wire permutation).
// SubWord: apply masked Sbox to each of the 4 bytes.
// XOR with RCON: affine op; XOR RCON byte into share 0 of byte 0 only.
// All other XORs (W chain): sharewise (affine, no randomness needed).
//
// Sbox randomness: 4 Sboxes x (rnd_bus0+rnd_bus1+rnd_bus2+rnd_bus3) per cycle.
// The Sboxes are always clocked; inputs are gated to 0 when idle.

`ifndef NSHARES
`define NSHARES 2
`endif

module MSKaes_keyschedule_128
#(
    parameter integer d = `NSHARES
)
(
    clk,
    rst,
    start,      // Assert for 1 cycle while key_in is valid to begin
    key_in,     // [128*d-1:0] masked 128-bit input key (shbus format)
    rnd_bus0w,  // [4*rnd_bus0-1:0] fresh randomness for 4 SubWord Sboxes
    rnd_bus1w,  // [4*rnd_bus1-1:0]
    rnd_bus2w,  // [4*rnd_bus2-1:0]
    rnd_bus3w,  // [4*rnd_bus3-1:0]
    rk_out,     // [11*128*d-1:0] flattened RK0..RK10 (rk_out[128*d*k +: 128*d] = RK[k])
    done        // High when all 11 round keys are valid (remains until next start)
);

`include "canright_aes_sbox_dual.vh"

input clk;
input rst;
input start;
input  [128*d-1:0]     key_in;
input  [4*rnd_bus0-1:0] rnd_bus0w;
input  [4*rnd_bus1-1:0] rnd_bus1w;
input  [4*rnd_bus2-1:0] rnd_bus2w;
input  [4*rnd_bus3-1:0] rnd_bus3w;
output [11*128*d-1:0]  rk_out;
output                  done;

// ---- RCON table (rounds 1..10) ----
// RCON[i] is the 8-bit round constant for key expansion round i.
// Only byte 0 of the SubWord result is XOR'd with RCON.
function [7:0] rcon_byte;
    input integer round; // 1..10
    begin
        case (round)
            1:  rcon_byte = 8'h01;
            2:  rcon_byte = 8'h02;
            3:  rcon_byte = 8'h04;
            4:  rcon_byte = 8'h08;
            5:  rcon_byte = 8'h10;
            6:  rcon_byte = 8'h20;
            7:  rcon_byte = 8'h40;
            8:  rcon_byte = 8'h80;
            9:  rcon_byte = 8'h1b;
            10: rcon_byte = 8'h36;
            default: rcon_byte = 8'h00;
        endcase
    end
endfunction

// ---- FSM and counters ----
// cnt_cycle: 0..4 (5 sub-cycles per key expansion round)
//   0 = idle (key state updated this cycle; Sbox inputs driven)
//   1..4 = Sbox pipeline stages active
// cnt_round: 1..10 (key expansion round index)
localparam integer IDLE    = 0;
localparam integer RUNNING = 1;
localparam integer DONE    = 2;

reg [1:0]  state, next_state;
reg [2:0]  cnt_cycle;   // 0..4
reg [3:0]  cnt_round;   // 1..10

wire last_cycle = (cnt_cycle == 3'd4);
wire last_round = (cnt_round == 4'd10);

always @(posedge clk) begin
    if (rst) begin
        state     <= IDLE;
        cnt_cycle <= 3'd0;
        cnt_round <= 4'd1;
    end else begin
        state <= next_state;
        case (state)
            IDLE: begin
                cnt_cycle <= 3'd0;
                cnt_round <= 4'd1;
            end
            RUNNING: begin
                if (last_cycle) begin
                    cnt_cycle <= 3'd0;
                    cnt_round <= last_round ? 4'd10 : cnt_round + 4'd1;
                end else begin
                    cnt_cycle <= cnt_cycle + 3'd1;
                end
            end
            default: begin end
        endcase
    end
end

always @(*) begin
    case (state)
        IDLE:    next_state = start   ? RUNNING : IDLE;
        RUNNING: next_state = (last_cycle && last_round) ? DONE : RUNNING;
        DONE:    next_state = start   ? RUNNING : DONE;
        default: next_state = IDLE;
    endcase
end

assign done = (state == DONE);

// ---- Key state register ----
reg [128*d-1:0] key_state;

// ---- Round key storage (11 x 128*d bits) ----
reg [128*d-1:0] rk [11];

genvar k;
generate
for (k = 0; k < 11; k = k+1) begin: gen_rk_out
    assign rk_out[128*d*k +: 128*d] = rk[k];
end
endgenerate

// ---- RotWord(W3): wire permutation ----
// W3 = key_state[128*d-1 -: 32*d] = key_state[96*d +: 32*d]
// W3.byte_j = key_state[8*d*(12+j) +: 8*d]
// RotWord(W3).byte_j = W3.byte_{(j+1)%4} = key_state[8*d*(12 + (j+1)%4) +: 8*d]
wire [8*d-1:0] rot_w3 [4];
assign rot_w3[0] = key_state[8*d*13 +: 8*d]; // W3.byte_1
assign rot_w3[1] = key_state[8*d*14 +: 8*d]; // W3.byte_2
assign rot_w3[2] = key_state[8*d*15 +: 8*d]; // W3.byte_3
assign rot_w3[3] = key_state[8*d*12 +: 8*d]; // W3.byte_0

// ---- Gate Sbox inputs: active only when state==RUNNING ----
wire sbox_active = (state == RUNNING);
wire [8*d-1:0] sbox_in [4];

genvar b;
generate
for (b = 0; b < 4; b = b+1) begin: gen_sbox_gate
    genvar bit_s;
    for (bit_s = 0; bit_s < 8*d; bit_s = bit_s+1) begin: gen_gate_bit
        assign sbox_in[b][bit_s] = sbox_active ? rot_w3[b][bit_s] : 1'b0;
    end
end
endgenerate

// ---- 4 masked Sboxes for SubWord ----
wire [8*d-1:0] sw_out [4]; // SubWord output bytes

genvar j;
generate
for (j = 0; j < 4; j = j+1) begin: gen_subword_sbox
    gen_sbox #(.d(d)) sbox_inst (
        .clk       (clk),
        .i0        (sbox_in[j][0*d +: d]),
        .i1        (sbox_in[j][1*d +: d]),
        .i2        (sbox_in[j][2*d +: d]),
        .i3        (sbox_in[j][3*d +: d]),
        .i4        (sbox_in[j][4*d +: d]),
        .i5        (sbox_in[j][5*d +: d]),
        .i6        (sbox_in[j][6*d +: d]),
        .i7        (sbox_in[j][7*d +: d]),
        .rnd_bus0w (rnd_bus0w[j*rnd_bus0 +: rnd_bus0]),
        .rnd_bus1w (rnd_bus1w[j*rnd_bus1 +: rnd_bus1]),
        .rnd_bus2w (rnd_bus2w[j*rnd_bus2 +: rnd_bus2]),
        .rnd_bus3w (rnd_bus3w[j*rnd_bus3 +: rnd_bus3]),
        .inverse   (1'b0),
        .o0        (sw_out[j][0*d +: d]),
        .o1        (sw_out[j][1*d +: d]),
        .o2        (sw_out[j][2*d +: d]),
        .o3        (sw_out[j][3*d +: d]),
        .o4        (sw_out[j][4*d +: d]),
        .o5        (sw_out[j][5*d +: d]),
        .o6        (sw_out[j][6*d +: d]),
        .o7        (sw_out[j][7*d +: d])
    );
end
endgenerate

// ---- RCON XOR into byte 0 of SubWord result (share 0 only) ----
// sw_out[0] = byte 0 after RotWord/SubWord.
// RCON XOR is a constant addition: only share 0 of each bit is affected.
// cnt_round holds the round index (1..10) throughout the 5-cycle round.
wire [7:0] rcon_val;
assign rcon_val = rcon_byte(cnt_round);

wire [8*d-1:0] sw_byte0_rcon;
genvar rb;
generate
for (rb = 0; rb < 8; rb = rb+1) begin: gen_rcon_xor
    genvar rs;
    for (rs = 0; rs < d; rs = rs+1) begin: gen_rcon_share
        if (rs == 0) begin: gen_share0
            assign sw_byte0_rcon[d*rb + rs] = sw_out[0][d*rb + rs] ^ rcon_val[rb];
        end else begin: gen_share_other
            assign sw_byte0_rcon[d*rb + rs] = sw_out[0][d*rb + rs];
        end
    end
end
endgenerate

// Reassemble temp = SubWord(RotWord(W3)) XOR RCON (byte 0 modified):
wire [32*d-1:0] temp_word;
assign temp_word[0      +: 8*d] = sw_byte0_rcon;
assign temp_word[8*d    +: 8*d] = sw_out[1];
assign temp_word[16*d   +: 8*d] = sw_out[2];
assign temp_word[24*d   +: 8*d] = sw_out[3];

// ---- XOR chain: new W0..W3 (combinatorial from key_state and temp_word) ----
// Sharewise XOR is bitwise XOR of the shbus vectors.
wire [32*d-1:0] new_W0, new_W1, new_W2, new_W3;
assign new_W0 = key_state[32*d*0 +: 32*d] ^ temp_word;
assign new_W1 = key_state[32*d*1 +: 32*d] ^ new_W0;
assign new_W2 = key_state[32*d*2 +: 32*d] ^ new_W1;
assign new_W3 = key_state[32*d*3 +: 32*d] ^ new_W2;

wire [128*d-1:0] new_key_state;
assign new_key_state[32*d*0 +: 32*d] = new_W0;
assign new_key_state[32*d*1 +: 32*d] = new_W1;
assign new_key_state[32*d*2 +: 32*d] = new_W2;
assign new_key_state[32*d*3 +: 32*d] = new_W3;

// ---- Key state and round key register updates ----
// The Sbox has 4-cycle latency:
//   cnt_cycle=0 : key_state holds latest key; Sbox inputs driven by RotWord
//   cnt_cycle=1 : Sbox stage 1 latches RotWord(W3) (rising edge 0->1)
//   cnt_cycle=2 : stage 2
//   cnt_cycle=3 : stage 3
//   cnt_cycle=4 : stage 4 latches -> SubWord output valid; new_key_state ready
// At the rising edge (cnt_cycle 4->0 of next round):
//   key_state <- new_key_state; rk[cnt_round] <- new_key_state
//
// The rising edge (cnt=4->0) is also when Sbox stage 1 will latch RotWord
// of the OLD key_state (before the update), because both registers update
// simultaneously on the same edge.  However, during the subsequent
// cnt_cycle=0, key_state is already updated, so the combinatorial Sbox input
// correctly drives RotWord(new_W3) -- which Sbox stage 1 latches at edge 0->1.
// This is why cnt_cycle=0 exists as an idle sub-cycle.

integer rki;
always @(posedge clk) begin
    if (rst) begin
        key_state <= {128*d{1'b0}};
        for (rki = 0; rki < 11; rki = rki+1)
            rk[rki] <= {128*d{1'b0}};
    end else begin
        // Load initial key and RK0 on start pulse
        if (start) begin
            key_state <= key_in;
            rk[0]     <= key_in;
        end
        // At the end of each key expansion round, register new key state and RK
        if (state == RUNNING && last_cycle) begin
            key_state        <= new_key_state;
            rk[cnt_round]    <= new_key_state;
        end
    end
end

endmodule
