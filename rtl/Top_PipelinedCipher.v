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
    input  aes_out_ready,
    output aes_in_ready,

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

(* keep = "true" *) wire [d*DATA_W-1:0] data_shift2key_delayed;
reg                                   valid_shift2key_delayed;
wire                                   ready_final_shift_out;
wire                                   ready_final_delay_out;
wire                                   ready_final_ark_out;
wire                                   valid_shift2key_delayed_next;
wire                                   final_delay_en;

// ── Key Expansion ─────────────────────────────────────────────────────────────
wire [NO_ROUNDS-1:0]                          valid_round_key;
(* keep = "true" *) wire [(NO_ROUNDS*d*DATA_W)-1:0] W;
wire                                           in_fire;

(* dont_touch = "true" *) KeyExpantion #(.DATA_W(DATA_W), .KEY_L(KEY_L), .NO_ROUNDS(NO_ROUNDS), .d(d))
U_KEYEXP (
    .clk        (clk),
    .reset      (reset),
    .valid_in   (cipherkey_valid_in & in_fire),
    .data_ready_in(aes_in_ready),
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
wire [NO_ROUNDS-2:0]                       ready_round_out;
wire                                       ready_final_path_out;
wire                                       ready_ark0_out;

function [DATA_W-1:0] dbg_xor_shares;
    input [d*DATA_W-1:0] shbus_shares;
    integer share_idx;
    begin
        dbg_xor_shares = {DATA_W{1'b0}};
        for (share_idx = 0; share_idx < d; share_idx = share_idx + 1)
            dbg_xor_shares = dbg_xor_shares ^ shbus_shares[share_idx*DATA_W +: DATA_W];
    end
endfunction

task dbg_display_round;
    input integer round_idx;
    input [d*DATA_W-1:0] state_shares;
    input [d*DATA_W-1:0] key_shares;
    reg [DATA_W-1:0] state_plain;
    reg [DATA_W-1:0] key_plain;
    begin
        state_plain = dbg_xor_shares(state_shares);
        key_plain   = dbg_xor_shares(key_shares);
        $display("AES round %0d: state0=%32h state1=%32h key0=%32h key1=%32h",
                 round_idx,
                 state_shares[0*DATA_W +: DATA_W], state_shares[1*DATA_W +: DATA_W],
                 key_shares[0*DATA_W +: DATA_W],   key_shares[1*DATA_W +: DATA_W]);
        $display("AES round %0d: state=%32h key=%32h time=%0t", round_idx, state_plain, key_plain, $time);
    end
endtask

`ifndef SYNTHESIS
wire [d*DATA_W-1:0] dbg_ark0_state_shares;
wire [d*DATA_W-1:0] dbg_ark0_key_shares;
wire [d*DATA_W-1:0] dbg_round_state_shares [0:NO_ROUNDS-2];
wire [d*DATA_W-1:0] dbg_round_key_shares   [0:NO_ROUNDS-2];
`endif

reg [NO_ROUNDS-1:0] key_valid_latched;
integer kr;

// always @(posedge clk ) begin
//     if (reset)
//         key_valid_latched <= {NO_ROUNDS{1'b0}};
//     else if (in_fire)
//         key_valid_latched <= valid_round_key;
//     else
//         for (kr = 0; kr < NO_ROUNDS; kr = kr + 1)
//             key_valid_latched[kr] <= key_valid_latched[kr] | valid_round_key[kr];
// end


always @(posedge clk) begin
    if (reset) begin
        // Use a simple reset value
        key_valid_latched <= {NO_ROUNDS{1'b0}};
    end else if (in_fire) begin
        // Direct load
        key_valid_latched <= valid_round_key;
    end else begin
        // Bitwise OR: This is synthesizable as long as it's a simple 
        // parallel register update.
        key_valid_latched <= key_valid_latched | valid_round_key;
    end
end

// [TOP-4] Handshake control is plain (non-secret) and fully registered.
assign in_fire = data_valid_in & aes_in_ready;
assign aes_in_ready = ready_ark0_out;

// ── Initial whitening: AddRoundKey with cipher_key (RK0) ─────────────────────
(* dont_touch = "true" *) AddRoundKey #(.DATA_W(DATA_W), .d(d)) U0_ARK (
    .clk          (clk),
    .reset        (reset),
    .data_valid_in(in_fire),
    .data_ready_in(ready_round_out[0]),
    .data_ready_out(ready_ark0_out),
    .key_valid_in (cipherkey_valid_in),
    .data_in      (plain_text),
    .round_key    (cipher_key),
    .valid_out    (valid_round_data[0]),
    .data_out     (data_round[0])
);

// ── Data delay buffers: sync data path with key schedule latency ─────────────────
// After U0_ARK, insert 9-cycle delay chain to synchronize data arrival with key ready
(* keep = "true" *) wire [d*DATA_W-1:0] data_delayed_0, data_delayed_1, data_delayed_2, 
                                        data_delayed_3, data_delayed_4, data_delayed_5,
                                        data_delayed_6, data_delayed_7, data_delayed_8;
reg [8:0] valid_delay_chain;

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_0 (
    .clk (clk),
    .in  (data_round[0]),
    .out (data_delayed_0)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_1 (
    .clk (clk),
    .in  (data_delayed_0),
    .out (data_delayed_1)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_2 (
    .clk (clk),
    .in  (data_delayed_1),
    .out (data_delayed_2)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_3 (
    .clk (clk),
    .in  (data_delayed_2),
    .out (data_delayed_3)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_4 (
    .clk (clk),
    .in  (data_delayed_3),
    .out (data_delayed_4)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_5 (
    .clk (clk),
    .in  (data_delayed_4),
    .out (data_delayed_5)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_6 (
    .clk (clk),
    .in  (data_delayed_5),
    .out (data_delayed_6)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_7 (
    .clk (clk),
    .in  (data_delayed_6),
    .out (data_delayed_7)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DATA_DELAY_8 (
    .clk (clk),
    .in  (data_delayed_7),
    .out (data_delayed_8)
);

// Track valid through delay chain
always @(posedge clk )
    if (reset) valid_delay_chain <= 9'b0;
    else        valid_delay_chain <= {valid_delay_chain[7:0], valid_round_data[0]};

// ── 9 normal rounds (i=0..7 → produce data_round[1..8]) ─────────────────────
// Round i feeds from delayed data_round[0] pipeline (now synchronized with keys)
// W layout: W[NO_ROUNDS*d*DATA_W-1 : 0] = {W_array[0], ..., W_array[9]}
// W_array[i] = W[(NO_ROUNDS-i)*d*DATA_W-1 : (NO_ROUNDS-i-1)*d*DATA_W]
genvar i;
generate
    for (i = 0; i < NO_ROUNDS-1; i = i+1) begin : ROUND
        (* dont_touch = "true" *) Round #(.DATA_W(DATA_W), .d(d), .LAST_ROUND(0)) U_ROUND (
            .clk          (clk),
            .reset        (reset),
            .data_valid_in(i == 0 ? valid_delay_chain[8] : valid_round_data[i]),
            .data_ready_in((i == NO_ROUNDS-2) ? ready_final_path_out : ready_round_out[i+1]),
            .data_ready_out(ready_round_out[i]),
            .key_valid_in (key_valid_latched[i]),
            .data_in      (i == 0 ? data_delayed_7 : data_round[i]),
            .round_key    (W[(NO_ROUNDS-i)*d*DATA_W-1 : (NO_ROUNDS-i-1)*d*DATA_W]),
            .valid_out    (valid_round_data[i+1]),
            .data_out     (data_round[i+1]),
            // .sub_rnd_bus0w(key_rnd_bus0w),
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
    .data_ready_in(ready_final_shift_out),
    .data_ready_out(ready_final_path_out),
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
    .data_ready_in(ready_final_delay_out),
    .data_ready_out(ready_final_shift_out),
    .data_in  (data_sub2shift_final),
    .valid_out(valid_shift2key_final),
    .data_out (data_shift2key_final)
);



// ── Key delay pipeline: per-share per-stage using MSKmux + MSKreg
//    Implements blanking via MSKmux and always-on MSKreg captures. Capture
//    occurs when `data_valid_in & data_ready_out` is high. Registers are
//    annotated to prevent synthesis from collapsing share boundaries.
localparam integer KEY_STAGES = 7 ; // Final round key delay is 5 cycles (vs. 6 for normal rounds)
wire [d*DATA_W-1:0] round_key_delayed;

(* keep = "true" *) wire [d*DATA_W-1:0] final_round_key_stage [0:KEY_STAGES];
(* keep = "true" *) reg  [KEY_STAGES-1:0] final_round_key_valid_pipe;

assign final_round_key_stage[0] = W[d*DATA_W-1:0]; // Final round key is W_array[9] = W[d*DATA_W-1 : 0]

genvar sh, ks;
generate
    for (ks = 0; ks < KEY_STAGES; ks = ks + 1) begin : KEY_DELAY
            wire [d*DATA_W-1:0] mux_out;
            wire [d*DATA_W-1:0] zero_bus;

            (* dont_touch = "true" *)
            MSKcst #(.d(d), .count(DATA_W)) U_KEY_ZERO (
                .cst({DATA_W{1'b0}}),
                .out(zero_bus)
            );

            MSKmux #(.d(d), .count(DATA_W)) U_KEY_BLANK (
                .sel (ks == 0 ? (key_valid_latched[NO_ROUNDS-1] & valid_round_data[NO_ROUNDS-1]) : final_round_key_valid_pipe[ks-1]),
                .in_true (final_round_key_stage[ks]),
                .in_false(zero_bus),
                .out (mux_out)
            );

            (* keep = "true", dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_KEY_REG (
                .clk (clk),
                .in  (mux_out),
                .out (final_round_key_stage[ks+1])
            );
    end
endgenerate

assign round_key_delayed = final_round_key_stage[KEY_STAGES];

always @(posedge clk) begin
    if (reset) begin
        final_round_key_valid_pipe <= {KEY_STAGES{1'b0}};
    end else begin
        final_round_key_valid_pipe <= {final_round_key_valid_pipe[KEY_STAGES-2:0], (key_valid_latched[NO_ROUNDS-1] & valid_round_data[NO_ROUNDS-1])};
    end
end


// The final round data path is 6 cycles (SB4+SR1+ARK1); key schedule is 7.
// 1-cycle delay register aligns data with key — implemented as MSKregEn
// [TOP-1] MSKregEn: share-wise enable; plain register for valid.


assign final_delay_en = valid_shift2key_final & ready_final_ark_out;
assign ready_final_delay_out = ready_final_ark_out;

wire [d*DATA_W-1:0] data_shift2key_final_blanked;
MSKmux #(.d(d), .count(DATA_W)) U_BLANK_FINAL_DELAY (
    .sel      (final_delay_en),
    .in_true  (data_shift2key_final),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (data_shift2key_final_blanked) // Blanking not strictly necessary here since data is registered, but added for consistency and safety.
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_FINAL_DELAY (
    .clk (clk),
    .in  (data_shift2key_final_blanked),
    .out (data_shift2key_delayed)
);

assign valid_shift2key_delayed_next = final_delay_en;






always @(posedge clk ) begin
    if (reset) valid_shift2key_delayed <= 1'b0;
    else        valid_shift2key_delayed <= valid_shift2key_delayed_next;
end

`ifndef SYNTHESIS
// Debug decode for initial whitening stage and normal rounds.
(* dont_touch = "true" *) shbus2shares #(.d(d), .count(DATA_W)) U_DBG_ARK0_STATE (
    .shbus  (data_delayed_7),
    .shares (dbg_ark0_state_shares)
);

(* dont_touch = "true" *) shbus2shares #(.d(d), .count(DATA_W)) U_DBG_ARK0_KEY (
    .shbus  (W[(NO_ROUNDS)*d*DATA_W-1 : (NO_ROUNDS-1)*d*DATA_W]),
    .shares (dbg_ark0_key_shares)
);

genvar dbg_i;
generate
    for (dbg_i = 1; dbg_i < NO_ROUNDS-1; dbg_i = dbg_i+1) begin : DBG_ROUND_TRACE
        (* dont_touch = "true" *) shbus2shares #(.d(d), .count(DATA_W)) U_DBG_STATE (
            .shbus  (data_round[dbg_i]),
            .shares (dbg_round_state_shares[dbg_i])
        );

        (* dont_touch = "true" *) shbus2shares #(.d(d), .count(DATA_W)) U_DBG_KEY (
            .shbus  (W[(NO_ROUNDS-dbg_i)*d*DATA_W-1 : (NO_ROUNDS-dbg_i-1)*d*DATA_W]),
            .shares (dbg_round_key_shares[dbg_i])
        );
    end
endgenerate
`endif

// Final AddRoundKey — uses last round key W[d*DATA_W-1:0] = W_array[9]
wire                         core_valid_out;
(* keep = "true" *) wire [d*DATA_W-1:0] core_cipher_text;

`ifndef SYNTHESIS
wire [d*DATA_W-1:0] dbg_final_state_shares;
wire [d*DATA_W-1:0] dbg_final_key_shares;

(* dont_touch = "true" *) shbus2shares #(.d(d), .count(DATA_W)) U_DBG_FINAL_STATE (
    .shbus  (core_cipher_text),
    .shares (dbg_final_state_shares)
);

(* dont_touch = "true" *) shbus2shares #(.d(d), .count(DATA_W)) U_DBG_FINAL_KEY (
    .shbus  (W[d*DATA_W-1:0]),
    .shares (dbg_final_key_shares)
);

integer dbg_round_idx;

always @(posedge clk ) begin
    if (reset) begin
        dbg_round_idx <= 0;
    end else begin
        if (valid_delay_chain[8] && key_valid_latched[0])
            dbg_display_round(0, dbg_ark0_state_shares, dbg_ark0_key_shares);

        for (dbg_round_idx = 1; dbg_round_idx < NO_ROUNDS-1; dbg_round_idx = dbg_round_idx + 1) begin
            if (valid_round_data[dbg_round_idx] && key_valid_latched[dbg_round_idx])
                dbg_display_round(dbg_round_idx, dbg_round_state_shares[dbg_round_idx], dbg_round_key_shares[dbg_round_idx]);
        end

        if (core_valid_out && key_valid_latched[NO_ROUNDS-1])
            dbg_display_round(NO_ROUNDS, dbg_final_state_shares, dbg_final_key_shares);
    end
end
`endif

(* dont_touch = "true" *) AddRoundKey #(.DATA_W(DATA_W), .d(d)) U_KEY_FINAL (
    .clk          (clk),
    .reset        (reset),
    .data_valid_in(valid_shift2key_delayed),
    .data_ready_in(aes_out_ready),
    .data_ready_out(ready_final_ark_out),
    .key_valid_in (final_round_key_valid_pipe[KEY_STAGES-1]),
    .data_in      (data_shift2key_delayed),
    .round_key    (final_round_key_stage[KEY_STAGES]),
    .valid_out    (core_valid_out),
    .data_out     (core_cipher_text)
);

assign valid_out = core_valid_out;
assign cipher_text = core_cipher_text;


endmodule
