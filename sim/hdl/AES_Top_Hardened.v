/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : AES_Secure_Top
Description    : Secure top-level wrapper integrating:
                 - Centralized Trivium PRNG.
                 - Library-native MSKkey_holder for masked key storage/refresh.
                 - Top_PipelinedCipher AES core.
                 - AES_arbiter for PRNG/key/data arbitration.

                 This wrapper targets AES-128 with d=2 masked shares.
*/

`timescale 1 ns/1 ps

module AES_Top_Hardened
#(
    parameter DATA_W    = 128,
    parameter KEY_L     = 128,
    parameter NO_ROUNDS = 10,
    parameter d         = 2
)
(
    input  clk,
    input  reset,

    // PRNG control
    input  [79:0] prng_seed,
    input  prng_valid_in,
    output prng_ready_out,

    // Key loading interface (streaming 32-bit words)
    (* keep = "true", dont_touch = "true" *) input  [31:0] key_in,
    input  key_in_valid,
    output key_in_ready,
    output key_loaded,

    // Data interface (masked shbus)
    (* keep = "true", dont_touch = "true" *) input  [d*DATA_W-1:0] plain_text,
    input  plain_text_valid_in,
    output plain_text_ready_out,

    (* keep = "true", dont_touch = "true" *) output [d*DATA_W-1:0] cipher_text,
    output cipher_text_valid_out,
    input  cipher_text_ready_in
);

// ----------------------------------------------------------------------------
// Randomness slicing
// ----------------------------------------------------------------------------
localparam RND_KH = (d-1)*16;

localparam SUB_0 = NO_ROUNDS * 16 * (4*d*(d-1));
localparam SUB_1 = NO_ROUNDS * 16 * (2*d*(d-1));
localparam SUB_2 = NO_ROUNDS * 16 * (4*d*(d-1));
localparam SUB_3 = NO_ROUNDS * 16 * (8*d*(d-1));

localparam KEY_0 = NO_ROUNDS * 4 * (4*d*(d-1));
localparam KEY_1 = NO_ROUNDS * 4 * (2*d*(d-1));
localparam KEY_2 = NO_ROUNDS * 4 * (4*d*(d-1));
localparam KEY_3 = NO_ROUNDS * 4 * (8*d*(d-1));

localparam RND_TOTAL = RND_KH + SUB_0 + SUB_1 + SUB_2 + SUB_3 + KEY_0 + KEY_1 + KEY_2 + KEY_3;

wire [RND_TOTAL-1:0] prng_rnd_bus;
wire prng_start_reseed;
wire prng_busy;
wire prng_valid;
wire prng_update;

prng_top #(.RND(RND_TOTAL)) U_PRNG (
    .clk          (clk),
    .rst          (reset),
    .start_reseed (prng_start_reseed),
    .busy         (prng_busy),
    .seed         (prng_seed),
    .out_ready    (prng_update),
    .out_valid    (prng_valid),
    .out_rnd      (prng_rnd_bus)
);

localparam OFS_KH = 0;
localparam OFS_S0 = OFS_KH + RND_KH;
localparam OFS_S1 = OFS_S0 + SUB_0;
localparam OFS_S2 = OFS_S1 + SUB_1;
localparam OFS_S3 = OFS_S2 + SUB_2;

localparam OFS_K0 = OFS_S3 + SUB_3;
localparam OFS_K1 = OFS_K0 + KEY_0;
localparam OFS_K2 = OFS_K1 + KEY_1;
localparam OFS_K3 = OFS_K2 + KEY_2;

wire [RND_KH-1:0] rnd_kh   = prng_rnd_bus[OFS_KH +: RND_KH];

wire [SUB_0-1:0] sub_rnd_0 = prng_rnd_bus[OFS_S0 +: SUB_0];
wire [SUB_1-1:0] sub_rnd_1 = prng_rnd_bus[OFS_S1 +: SUB_1];
wire [SUB_2-1:0] sub_rnd_2 = prng_rnd_bus[OFS_S2 +: SUB_2];
wire [SUB_3-1:0] sub_rnd_3 = prng_rnd_bus[OFS_S3 +: SUB_3];

wire [KEY_0-1:0] key_rnd_0 = prng_rnd_bus[OFS_K0 +: KEY_0];
wire [KEY_1-1:0] key_rnd_1 = prng_rnd_bus[OFS_K1 +: KEY_1];
wire [KEY_2-1:0] key_rnd_2 = prng_rnd_bus[OFS_K2 +: KEY_2];
wire [KEY_3-1:0] key_rnd_3 = prng_rnd_bus[OFS_K3 +: KEY_3];

// ----------------------------------------------------------------------------
// Arbiter control and state tracking
// ----------------------------------------------------------------------------
wire ksu_start_fetch_procedure;
wire ksu_valid_in;
wire aes_valid_in;

wire arb_seed_ready;
wire arb_key_ready;
wire arb_data_ready;

wire ksu_data_in_ready;
wire ksu_busy;
wire ksu_last_key_computation_required;

reg prng_seeded;
reg aes_busy;
reg prev_ksu_busy;
reg key_loaded_r;
reg key_loaded_pulse;

// PRNG becomes seeded once a seed request is accepted by PRNG.
always @(posedge clk) begin
    if (reset)
        prng_seeded <= 1'b0;
    else if (arb_seed_ready)
        prng_seeded <= 1'b1;
end

// Key load completion pulse and sticky key-loaded status.
always @(posedge clk) begin
    if (reset) begin
        prev_ksu_busy    <= 1'b0;
        key_loaded_r     <= 1'b0;
        key_loaded_pulse <= 1'b0;
    end else begin
        prev_ksu_busy    <= ksu_busy;
        key_loaded_pulse <= prev_ksu_busy & ~ksu_busy;

        if (ksu_start_fetch_procedure)
            key_loaded_r <= 1'b0;
        else if (prev_ksu_busy & ~ksu_busy)
            key_loaded_r <= 1'b1;
    end
end

// AES busy from accepted start until pipeline output arrives.
wire aes_core_valid_out;
always @(posedge clk) begin
    if (reset)
        aes_busy <= 1'b0;
    else begin
        if (aes_valid_in)
            aes_busy <= 1'b1;
        else if (aes_core_valid_out)
            aes_busy <= 1'b0;
    end
end

(* dont_touch = "true" *) AES_arbiter U_AES_ARBITER (
    .clk                               (clk),
    .rst                               (reset),
    .in_seed_valid                     (prng_valid_in),
    .in_seed_ready                     (arb_seed_ready),
    .in_key_valid                      (key_in_valid),
    .in_key_ready                      (arb_key_ready),
    .in_data_valid                     (plain_text_valid_in),
    .in_data_ready                     (arb_data_ready),
    .KSU_in_ready                      (ksu_data_in_ready),
    .aes_in_ready                      (~aes_busy),
    .prng_busy                         (prng_busy),
    .KSU_busy                          (ksu_busy),
    .aes_busy                          (aes_busy),
    .prng_seeded                       (prng_seeded),
    .KSU_last_key_computation_required (ksu_last_key_computation_required),
    .prng_start_reseed                 (prng_start_reseed),
    .KSU_start_fetch_procedure         (ksu_start_fetch_procedure),
    .aes_valid_in                      (aes_valid_in),
    .KSU_valid_in                      (ksu_valid_in)
);

assign prng_ready_out       = arb_seed_ready;
assign key_in_ready         = arb_key_ready;
assign plain_text_ready_out = arb_data_ready;
assign key_loaded           = key_loaded_r;

// Inform PRNG when any operation consumes fresh randomness.
assign prng_update = aes_valid_in | ksu_valid_in | ksu_start_fetch_procedure;

// ----------------------------------------------------------------------------
// Data-format conversion and output buffering
// ----------------------------------------------------------------------------
wire [d*DATA_W-1:0] sh_plain_text;
wire [d*DATA_W-1:0] sh_cipher_text_core;
reg  [d*DATA_W-1:0] sh_cipher_text_hold;

shares2shbus #(.d(d), .count(DATA_W)) U_PLAIN_IN_ENCODE (
    .shares (plain_text),
    .shbus  (sh_plain_text)
);

always @(posedge clk) begin
    if (reset)
        sh_cipher_text_hold <= {d*DATA_W{1'b0}};
    else if (aes_core_valid_out)
        sh_cipher_text_hold <= sh_cipher_text_core;
end

// Core produces a pulse; expose it through ready/valid style gating.
assign cipher_text_valid_out = aes_core_valid_out;

shbus2shares #(.d(d), .count(DATA_W)) U_CIPHER_OUT_DECODE (
    .shbus  (sh_cipher_text_hold),
    .shares (cipher_text)
);

// ----------------------------------------------------------------------------
// Key storage path
// ----------------------------------------------------------------------------
wire [d*256-1:0] ksu_sh_key_out;
(* keep = "true", dont_touch = "true" *) wire [d*KEY_L-1:0] sh_key_128 = ksu_sh_key_out[0 +: d*KEY_L];

(* dont_touch = "true" *) MSKkey_holder #(.d(d)) U_KEY_HOLDER (
    .clk                           (clk),
    .rst                           (reset),
    .data_in                       (key_in),
    .data_in_valid                 (ksu_valid_in),
    .data_in_ready                 (ksu_data_in_ready),
    .sh_last_key_col               (),
    .sh_last_key_col_pre_valid     (),
    .sh_data_out                   (ksu_sh_key_out),
    .rnd_rfrsh_in                  (rnd_kh),
    .rnd_rfrsh_in_valid            (prng_valid),
    .start_fetch_procedure         (ksu_start_fetch_procedure),
    .key_size_cfg                  (2'b00),
    .mode_inverse                  (1'b0),
    .busy                          (ksu_busy),
    .aes_busy                      (aes_busy),
    .last_key_computation_required (ksu_last_key_computation_required),
    .aes_mode_256                  (),
    .aes_mode_192                  (),
    .aes_mode_inverse              ()
);

// ----------------------------------------------------------------------------
// AES core interconnect
// ----------------------------------------------------------------------------
(* dont_touch = "true" *) Top_PipelinedCipher #(
    .DATA_W(DATA_W),
    .KEY_L(KEY_L),
    .NO_ROUNDS(NO_ROUNDS),
    .d(d)
) U_AES_CORE (
    .clk                (clk),
    .reset              (reset),
    .data_valid_in      (aes_valid_in),
    .cipherkey_valid_in (key_loaded_pulse),
    .cipher_key         (sh_key_128),
    .plain_text         (sh_plain_text),
    .valid_out          (aes_core_valid_out),
    .cipher_text        (sh_cipher_text_core),
    .aes_out_ready      (cipher_text_ready_in),
    .aes_in_ready       (aes_core_ready),
    .sub_rnd_bus0w      (sub_rnd_0),
    .sub_rnd_bus1w      (sub_rnd_1),
    .sub_rnd_bus2w      (sub_rnd_2),
    .sub_rnd_bus3w      (sub_rnd_3),
    .key_rnd_bus0w      (key_rnd_0),
    .key_rnd_bus1w      (key_rnd_1),
    .key_rnd_bus2w      (key_rnd_2),
    .key_rnd_bus3w      (key_rnd_3)
);

endmodule
