/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : RoundKeyGen (masked, PINI-hardened — Refactored for strict compliance)
Security Barriers Added:
  [RKG-1] 4x gen_sbox for SubWord: fully PINI-compliant masked S-Boxes.
  [RKG-2] Key_SecondStage delay chain: 5x MSKreg gadgets (cycle-accurate with gen_sbox 5-cycle latency).
           No raw always blocks on masked key material; each share register is atomic.
  [RKG-3] round_key_delayed and round_key output: MSKregEn (share-wise enable via internal MSKmux).
           Prevents glitchy clock-enable paths from mixing shares during transitions.
  [RKG-4] (* keep = "true" *) on temp_round_key and temp_word prevents synthesis collapse.
  [RKG-5] Logic Substitution: All XOR chains (new_W0 through new_W3) use (* dont_touch = "true" *)
           MSKxor gadgets. RCON constant expanded to share-0 on shbus.
  [RKG-6] Valid signal pipeline: 5-bit valid_sb_pipe aligns with 5-cycle Key_SecondStage delay.
  [RKG-7] Operand Gating (Blanking): MSKmux forces Key_FirstStage to zero share-wise when invalid.
  [RKG-8] GLITCH-STOP: MSKreg barrier inserted after new_W0 (U_W0_BARRIER) to break combinational
           glitch propagation before W1, W2, W3 XORs reach downstream gates.
  [RKG-9] Bit Indexing Fixed: Corrected formulas from d*(N*WORD-1) to d*N*WORD-1 for d=2 PINI.
  [RKG-10] Physical Separation: (* dont_touch = "true" *) on all gadgets prevents share-domain collapse.
*/

`timescale 1 ns/1 ps

module RoundKeyGen
#(
    parameter KEY_L = 128,
    parameter WORD  = 32,
    parameter d     = 2
)
(
    input  clk,
    input  reset,
    input  [WORD-1:0]       RCON_Word,
    input  valid_in,
    (* keep = "true" *) input  [d*KEY_L-1:0] key,
    (* keep = "true" *) output [d*KEY_L-1:0] round_key,
    output                   valid_out,

    input  [4*(4*d*(d-1))-1:0]  rnd_bus0w,
    input  [4*(2*d*(d-1))-1:0]  rnd_bus1w,
    input  [4*(4*d*(d-1))-1:0]  rnd_bus2w,
    input  [4*(8*d*(d-1))-1:0]  rnd_bus3w
);

localparam RND0 = 4*d*(d-1);
localparam RND1 = 2*d*(d-1);
localparam RND2 = 4*d*(d-1);
localparam RND3 = 8*d*(d-1);

// ── Stage 1: MSKreg with blanking — zero invalid key material ────────────────
// [RKG-3] Blanking via MSKmux: force key to zero when valid_in is low
(* keep = "true" *) wire [d*KEY_L-1:0] Key_FirstStage;
wire [d*KEY_L-1:0] Key_FirstStage_in_blanked;
wire [d*KEY_L-1:0] zero_key_bus;
reg  valid_FirstStage;

// Zero constant for blanking
(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_STAGE1_ZERO (
    .cst({KEY_L{1'b0}}),
    .out(zero_key_bus)
);

// Blank invalid key to zero
(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_STAGE1_BLANK (
    .sel      (valid_in),
    .in_true  (key),
    .in_false (zero_key_bus),
    .out      (Key_FirstStage_in_blanked)
);

// Always-on register captures blanked data
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_STAGE1 (
    .clk (clk),
    .in  (Key_FirstStage_in_blanked),
    .out (Key_FirstStage)
);

always @(posedge clk or negedge reset)   // valid is not secret
    if (reset) valid_FirstStage <= 1'b0;
    else        valid_FirstStage <= valid_in;

// ── Operand Gating (Blanking) on Key_FirstStage ─────────────────────────────
// [RKG-7] Force key inputs to zero if not valid
(* keep = "true" *) wire [d*KEY_L-1:0] Key_FirstStage_blanked;
(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_BLANK (
    .sel      (valid_FirstStage),
    .in_true  (Key_FirstStage),
    .in_false ({(d*KEY_L){1'b0}}),
    .out      (Key_FirstStage_blanked)
);

// ── RotWord: wire permutation on W3 (last 32-bit word of key) ───────────────
// In shbus: {lower d*24 bits of W3, upper d*8 bits of W3}
(* keep = "true" *) wire [d*WORD-1:0] Key_RotWord;
assign Key_RotWord = {Key_FirstStage_blanked[d*(WORD-8)-1:0],
                      Key_FirstStage_blanked[d*WORD-1 : d*(WORD-8)]};

// ── SubWord: 4x PINI masked Sboxes ──────────────────────────────────────────
// [RKG-1] gen_sbox is PINI; output wires are the PINI boundary
(* keep = "true" *) wire [d*WORD-1:0] Key_SubBytes;
wire subbytes_valid_out;

reg [4:0] valid_sb_pipe;          // [RKG-6] FIXED: Extended to 5 bits to match 5-cycle Key_SecondStage delay
always @(posedge clk or negedge reset)
    if (reset) valid_sb_pipe <= 5'b0;
    else        valid_sb_pipe <= {valid_sb_pipe[3:0], valid_FirstStage};
assign subbytes_valid_out = valid_sb_pipe[4];  // Output valid at cycle 5

genvar j;
generate
    for (j = 0; j < 4; j = j+1) begin : SUBWORD_SBOX
        (* dont_touch = "true" *) gen_sbox #(.d(d)) U_SW (
            .clk      (clk),
            .i0       (Key_RotWord[d*8*j + 0*d +: d]),
            .i1       (Key_RotWord[d*8*j + 1*d +: d]),
            .i2       (Key_RotWord[d*8*j + 2*d +: d]),
            .i3       (Key_RotWord[d*8*j + 3*d +: d]),
            .i4       (Key_RotWord[d*8*j + 4*d +: d]),
            .i5       (Key_RotWord[d*8*j + 5*d +: d]),
            .i6       (Key_RotWord[d*8*j + 6*d +: d]),
            .i7       (Key_RotWord[d*8*j + 7*d +: d]),
            .rnd_bus0w(rnd_bus0w[j*RND0 +: RND0]),
            .rnd_bus1w(rnd_bus1w[j*RND1 +: RND1]),
            .rnd_bus2w(rnd_bus2w[j*RND2 +: RND2]),
            .rnd_bus3w(rnd_bus3w[j*RND3 +: RND3]),
            .inverse  (1'b0),
            .o0       (Key_SubBytes[d*8*j + 0*d +: d]),
            .o1       (Key_SubBytes[d*8*j + 1*d +: d]),
            .o2       (Key_SubBytes[d*8*j + 2*d +: d]),
            .o3       (Key_SubBytes[d*8*j + 3*d +: d]),
            .o4       (Key_SubBytes[d*8*j + 4*d +: d]),
            .o5       (Key_SubBytes[d*8*j + 5*d +: d]),
            .o6       (Key_SubBytes[d*8*j + 6*d +: d]),
            .o7       (Key_SubBytes[d*8*j + 7*d +: d])
        );
    end
endgenerate

// ── Key_SecondStage: 5x MSKreg delay chain ──────────────────────────────────
// [RKG-2] FIXED: MSKreg replaces raw reg array; now 5 stages to match gen_sbox
//         5-cycle latency: 1 cycle blanking (MSKmux) + 4 cycles in gen_sbox
//         This ensures temp_word and Key_SecondStage are cycle-accurate for XORs
(* keep = "true" *) wire [d*KEY_L-1:0] ksd [0:4];

(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD0 (.clk(clk), .in(Key_FirstStage), .out(ksd[0]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD1 (.clk(clk), .in(ksd[0]),         .out(ksd[1]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD2 (.clk(clk), .in(ksd[1]),         .out(ksd[2]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD3 (.clk(clk), .in(ksd[2]),         .out(ksd[3]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD4 (.clk(clk), .in(ksd[3]),         .out(ksd[4]));

wire [d*KEY_L-1:0] Key_SecondStage = ksd[4];

// ── RCON XOR into byte-0 share-0 ─────────────────────────────────────────────
// [RKG-5] Logic Substitution: use MSKxor for all XOR operations
(* keep = "true" *) wire [d*WORD-1:0] temp_word;
wire [d*WORD-1:0] rcon_shbus;


// Applying round constant to only one share (RCON xor S1 xor S2 = RCON xor S)
genvar rb, rs;
generate
    for (rb = 0; rb < WORD; rb = rb+1) begin : RCON_BUS
        assign rcon_shbus[d*rb] = RCON_Word[rb];
        for (rs = 1; rs < d; rs = rs+1) begin : RCON_SHARES
            assign rcon_shbus[d*rb + rs] = 1'b0;
        end
    end
endgenerate

(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_RCON_XOR (
    .ina (Key_SubBytes),
    .inb (rcon_shbus),
    .out (temp_word)
);

// ── Round key XOR chain ───────────────────────────────────────────────────────
// [RKG-4] (* keep *) on temp_round_key preserves XOR chain from synthesis merge
// [RKG-8] FIXED: Corrected bit indexing from d*(N*WORD-1) to d*N*WORD-1
(* keep = "true" *) wire [d*WORD-1:0] new_W0, new_W0_reg, new_W1, new_W2, new_W3;

(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W0 (
    .ina (Key_SecondStage[d*4*WORD-1 -: d*WORD]),
    .inb (temp_word),
    .out (new_W0)
);

// [RKG-8] GLITCH-STOP: Insert MSKreg after new_W0 to break combinational glitch path
// This prevents share-domain leakage from the XOR chain before it reaches W1, W2, W3
(* dont_touch = "true" *) MSKreg #(.d(d), .count(WORD)) U_W0_BARRIER (
    .clk (clk),
    .in  (new_W0),
    .out (new_W0_reg)
);

(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W1 (
    .ina (Key_SecondStage[d*3*WORD-1 -: d*WORD]),
    .inb (new_W0_reg),
    .out (new_W1)
);

(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W2 (
    .ina (Key_SecondStage[d*2*WORD-1 -: d*WORD]),
    .inb (new_W1),
    .out (new_W2)
);

(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W3 (
    .ina (Key_SecondStage[d*1*WORD-1 -: d*WORD]),
    .inb (new_W2),
    .out (new_W3)
);

(* keep = "true" *) wire [d*KEY_L-1:0] temp_round_key;
// concatenate new_W0 through new_W3 into temp_round_key
assign temp_round_key = {new_W0_reg, new_W1, new_W2, new_W3};
// assign temp_round_key = {new_W0, new_W1, new_W2, new_W3};

// ── Stage 3: MSKreg with blanking — zero invalid round key ───────────────────
// [RKG-3] Blanking via MSKmux: force temp_round_key to zero when subbytes_valid_out is low
(* keep = "true" *) wire [d*KEY_L-1:0] round_key_delayed_w;
wire [d*KEY_L-1:0] temp_round_key_blanked;
wire [d*KEY_L-1:0] zero_rkey_bus;
reg  valid_round_key;

// Zero constant for blanking
(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_STAGE3_ZERO (
    .cst({KEY_L{1'b0}}),
    .out(zero_rkey_bus)
);

// Blank invalid round key to zero
(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_STAGE3_BLANK (
    .sel      (subbytes_valid_out),
    .in_true  (temp_round_key),
    .in_false (zero_rkey_bus),
    .out      (temp_round_key_blanked)
);

// Always-on register captures blanked data
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_STAGE3 (
    .clk (clk),
    .in  (temp_round_key_blanked),
    .out (round_key_delayed_w)
);

always @(posedge clk or negedge reset)
    if (reset) valid_round_key <= 1'b0;
    else        valid_round_key <= subbytes_valid_out;

// ── Stage 4: MSKreg with blanking — output register with zero-blanking ────────
// [RKG-3] Blanking via MSKmux: force output to zero when valid_round_key is low
wire [d*KEY_L-1:0] round_key_delayed_w_blanked;
wire [d*KEY_L-1:0] zero_out_bus;
reg valid_out_r;

// Zero constant for blanking
(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_STAGE4_ZERO (
    .cst({KEY_L{1'b0}}),
    .out(zero_out_bus)
);

// Blank invalid output to zero
(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_STAGE4_BLANK (
    .sel      (valid_round_key),
    .in_true  (round_key_delayed_w),
    .in_false (zero_out_bus),
    .out      (round_key_delayed_w_blanked)
);

// Always-on register captures blanked data
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_STAGE4 (
    .clk (clk),
    .in  (round_key_delayed_w_blanked),
    .out (round_key)
);

always @(posedge clk or negedge reset)
    if (reset) valid_out_r <= 1'b0;
    else        valid_out_r <= valid_round_key;

assign valid_out = valid_out_r;

endmodule