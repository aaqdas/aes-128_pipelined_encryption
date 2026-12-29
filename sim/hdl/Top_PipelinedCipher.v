/*
Project        : AES - Masked Implementation
Standard doc.  : FIPS 197
Module name    : Top_AES_PipelinedCipher (masked)
Description    : Top-level masked AES-128 pipelined cipher.
                 Instantiates:
                   - KeyExpantion: pipelined masked key schedule (10x RoundKeyGen,
                     each 7 cycles), producing 10 round keys concurrently.
                   - One initial masked AddRoundKey (whitening with cipher_key).
                   - 9 masked Round instances (LAST_ROUND=0, 7-cycle each).
                   - 1 final masked Round (LAST_ROUND=1, 6-cycle — no MixColumns).
                 Because the final round is 1 cycle shorter than the normal round,
                 a 1-cycle delay register is inserted before the final AddRoundKey
                 to keep data aligned with the key schedule.

                 Randomness buses (Option 2B — external, fresh every cycle):
                   Sub-byte randomness per normal Round (16 Sboxes each):
                     sub_rnd_bus0w: [NO_ROUNDS * 16 * (4*d*(d-1)) - 1 : 0]
                     sub_rnd_bus1w: [NO_ROUNDS * 16 * (2*d*(d-1)) - 1 : 0]
                     sub_rnd_bus2w: [NO_ROUNDS * 16 * (4*d*(d-1)) - 1 : 0]
                     sub_rnd_bus3w: [NO_ROUNDS * 16 * (8*d*(d-1)) - 1 : 0]
                   Key-schedule randomness (10 RoundKeyGen, each 4 Sboxes):
                     key_rnd_bus0w: [NO_ROUNDS * 4 * (4*d*(d-1)) - 1 : 0]
                     key_rnd_bus1w: [NO_ROUNDS * 4 * (2*d*(d-1)) - 1 : 0]
                     key_rnd_bus2w: [NO_ROUNDS * 4 * (4*d*(d-1)) - 1 : 0]
                     key_rnd_bus3w: [NO_ROUNDS * 4 * (8*d*(d-1)) - 1 : 0]
                 For d=2: datapath = 576 bits/cycle per active round;
                          key sched = 144 bits/cycle per active round-key-gen.

Security Barriers Added:
  [TOP-1] MSKregEn used for the final round 1-cycle delay register. This replaces
          a raw always block over masked data, ensuring share-wise enable logic.
  [TOP-2] (* keep = "true" *) attributes applied to primary data ports and internal
          round data arrays to guarantee formal preservation of share separation.
  [TOP-3] Physical Separation: (* dont_touch = "true" *) attributes applied to
          all module instances.
*/

`timescale 1 ns/1 ps

module Top_PipelinedCipher
#(
    parameter DATA_W    = 128,   // data width
    parameter KEY_L     = 128,   // key length
    parameter NO_ROUNDS = 10,    // number of rounds
    parameter d         = 2      // number of shares (d >= 2 for masking)
)
(
    input  clk,
    input  reset,                          // active-low async reset
    input  data_valid_in,
    input  cipherkey_valid_in,
    (* keep = "true" *) input  [d*KEY_L-1:0]  cipher_key,
    (* keep = "true" *) input  [d*DATA_W-1:0] plain_text,
    output valid_out,
    (* keep = "true" *) output [d*DATA_W-1:0] cipher_text,

    // ── Datapath randomness (NO_ROUNDS rounds; round i gets slice [i]) ──────
    // Index 0 = first normal round, ..., index NO_ROUNDS-1 = final round
    input  [NO_ROUNDS*16*(4*d*(d-1))-1:0]  sub_rnd_bus0w,
    input  [NO_ROUNDS*16*(2*d*(d-1))-1:0]  sub_rnd_bus1w,
    input  [NO_ROUNDS*16*(4*d*(d-1))-1:0]  sub_rnd_bus2w,
    input  [NO_ROUNDS*16*(8*d*(d-1))-1:0]  sub_rnd_bus3w,

    // ── Key-schedule randomness (NO_ROUNDS RoundKeyGen instances) ───────────
    input  [NO_ROUNDS*4*(4*d*(d-1))-1:0]  key_rnd_bus0w,
    input  [NO_ROUNDS*4*(2*d*(d-1))-1:0]  key_rnd_bus1w,
    input  [NO_ROUNDS*4*(4*d*(d-1))-1:0]  key_rnd_bus2w,
    input  [NO_ROUNDS*4*(8*d*(d-1))-1:0]  key_rnd_bus3w
);

// Per-round randomness widths
localparam SUB_RND0 = 16*(4*d*(d-1));
localparam SUB_RND1 = 16*(2*d*(d-1));
localparam SUB_RND2 = 16*(4*d*(d-1));
localparam SUB_RND3 = 16*(8*d*(d-1));

// ── Key Expansion ─────────────────────────────────────────────────────────────
wire [NO_ROUNDS-1:0]                          valid_round_key;
(* keep = "true" *) wire [(NO_ROUNDS*d*DATA_W)-1:0] W;

(* dont_touch = "true" *) KeyExpantion #(.DATA_W(DATA_W), .KEY_L(KEY_L), .NO_ROUNDS(NO_ROUNDS), .d(d))
U_KEYEXP (
    .clk        (clk),
    .reset      (reset),
    .valid_in   (cipherkey_valid_in),
    .cipher_key (cipher_key),
    .W          (W),
    .valid_out  (valid_round_key),
    .rnd_bus0w  (key_rnd_bus0w),
    .rnd_bus1w  (key_rnd_bus1w),
    .rnd_bus2w  (key_rnd_bus2w),
    .rnd_bus3w  (key_rnd_bus3w)
);

// ── Round data wires ──────────────────────────────────────────────────────────
wire [NO_ROUNDS-1:0]                       valid_round_data;
(* keep = "true" *) wire [d*DATA_W-1:0]    data_round [0:NO_ROUNDS-1];

// ── Initial whitening: AddRoundKey with cipher_key (RK0) ─────────────────────
(* dont_touch = "true" *) AddRoundKey #(.DATA_W(DATA_W), .d(d)) U0_ARK (
    .clk          (clk),
    .reset        (reset),
    .data_valid_in(data_valid_in),
    .key_valid_in (cipherkey_valid_in),
    .data_in      (plain_text),
    .round_key    (cipher_key),
    .valid_out    (valid_round_data[0]),
    .data_out     (data_round[0])
);

// ── 9 normal rounds (i=0..7 → produce data_round[1..8]) ─────────────────────
// Round i feeds from data_round[i] and uses W key slice for round i+1
// W layout: W[NO_ROUNDS*d*DATA_W-1 : 0] = {W_array[0], ..., W_array[9]}
// W_array[i] = W[(NO_ROUNDS-i)*d*DATA_W-1 : (NO_ROUNDS-i-1)*d*DATA_W]
genvar i;
generate
    for (i = 0; i < NO_ROUNDS-1; i = i+1) begin : ROUND
        (* dont_touch = "true" *) Round #(.DATA_W(DATA_W), .d(d), .LAST_ROUND(0)) U_ROUND (
            .clk          (clk),
            .reset        (reset),
            .data_valid_in(valid_round_data[i]),
            .key_valid_in (valid_round_key[i]),
            .data_in      (data_round[i]),
            .round_key    (W[(NO_ROUNDS-i)*d*DATA_W-1 : (NO_ROUNDS-i-1)*d*DATA_W]),
            .valid_out    (valid_round_data[i+1]),
            .data_out     (data_round[i+1]),
            .sub_rnd_bus0w(sub_rnd_bus0w[i*SUB_RND0 +: SUB_RND0]),
            .sub_rnd_bus1w(sub_rnd_bus1w[i*SUB_RND1 +: SUB_RND1]),
            .sub_rnd_bus2w(sub_rnd_bus2w[i*SUB_RND2 +: SUB_RND2]),
            .sub_rnd_bus3w(sub_rnd_bus3w[i*SUB_RND3 +: SUB_RND3])
        );
    end
endgenerate

// ── Final round (LAST_ROUND=1 — no MixColumns, 6-cycle latency) ───────────────
wire valid_sub2shift_final;
wire valid_shift2key_final;
wire [d*DATA_W-1:0] data_sub2shift_final;
wire [d*DATA_W-1:0] data_shift2key_final;

// SubBytes for final round
(* dont_touch = "true" *) SubBytes #(.DATA_W(DATA_W), .d(d)) U_SUB_FINAL (
    .clk       (clk),
    .reset     (reset),
    .valid_in  (valid_round_data[NO_ROUNDS-1]),
    .data_in   (data_round[NO_ROUNDS-1]),
    .valid_out (valid_sub2shift_final),
    .data_out  (data_sub2shift_final),
    .rnd_bus0w (sub_rnd_bus0w[(NO_ROUNDS-1)*SUB_RND0 +: SUB_RND0]),
    .rnd_bus1w (sub_rnd_bus1w[(NO_ROUNDS-1)*SUB_RND1 +: SUB_RND1]),
    .rnd_bus2w (sub_rnd_bus2w[(NO_ROUNDS-1)*SUB_RND2 +: SUB_RND2]),
    .rnd_bus3w (sub_rnd_bus3w[(NO_ROUNDS-1)*SUB_RND3 +: SUB_RND3])
);

// ShiftRows for final round
(* dont_touch = "true" *) ShiftRows #(.DATA_W(DATA_W), .d(d)) U_SH_FINAL (
    .clk      (clk),
    .reset    (reset),
    .valid_in (valid_sub2shift_final),
    .data_in  (data_sub2shift_final),
    .valid_out(valid_shift2key_final),
    .data_out (data_shift2key_final)
);

// The final round data path is 6 cycles (SB4+SR1+ARK1); key schedule is 7.
// 1-cycle delay register aligns data with key — implemented as MSKregEn
// [TOP-1] MSKregEn: share-wise enable; plain register for valid.
(* keep = "true" *) wire [d*DATA_W-1:0] data_shift2key_delayed;
reg                                    valid_shift2key_delayed;

(* dont_touch = "true" *) MSKregEn #(.d(d), .count(DATA_W)) U_FINAL_DELAY (
    .clk (clk),
    .en  (valid_shift2key_final),
    .in  (data_shift2key_final),
    .out (data_shift2key_delayed)
);

always @(posedge clk or negedge reset)
    if (reset) valid_shift2key_delayed <= 1'b0;
    else        valid_shift2key_delayed <= valid_shift2key_final;

// Final AddRoundKey — uses last round key W[d*DATA_W-1:0] = W_array[9]
(* dont_touch = "true" *) AddRoundKey #(.DATA_W(DATA_W), .d(d)) U_KEY_FINAL (
    .clk          (clk),
    .reset        (reset),
    .data_valid_in(valid_shift2key_delayed),
    .key_valid_in (valid_round_key[NO_ROUNDS-1]),
    .data_in      (data_shift2key_delayed),
    .round_key    (W[d*DATA_W-1:0]),
    .valid_out    (valid_out),
    .data_out     (cipher_text)
);

endmodule
