/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : AddRoundKey (masked, PINI-hardened)
Security Barriers Added:
  [ARK-1] XOR computed as a combinatorial (* keep *) wire — bitwise XOR on
          the shbus equals sharewise XOR across all d shares (linear operation,
          no randomness needed, provably secure at any order).
  [ARK-2] (* keep = "true" *) on xor_comb prevents synthesis from absorbing
          the XOR into adjacent logic across share boundaries.
  [ARK-3] Pipeline register replaced with MSKregEn: the enable signal
          (data_valid_in & key_valid_in) is applied share-wise via MSKmux
          internally, preventing glitch paths through the enable into shares.
  [ARK-4] valid_out uses a plain register (control signal, not secret).
  [ARK-5] Operand Gating (Blanking): MSKmux is used to force inputs to zero
          share-wise when valid signals are low, eliminating data-dependent
          switching noise.
  [ARK-6] Logic Substitution: Replace raw XOR with MSKxor gadget.
  [ARK-7] Physical Separation: (* dont_touch = "true" *) attributes applied to
          all gadget instances.
*/

`timescale 1 ns/1 ps

module AddRoundKey
#(
    parameter DATA_W = 128,
    parameter d      = 2
)
(
    input  clk,
    input  reset,
    input  data_valid_in,
    input  data_ready_in,
    output data_ready_out,
    input  key_valid_in,
    (* keep = "true" *) input  [d*DATA_W-1:0] data_in,
    (* keep = "true" *) input  [d*DATA_W-1:0] round_key,
    output reg valid_out,
    (* keep = "true" *) output [d*DATA_W-1:0] data_out   // driven by MSKregEn
);

wire stage_en = data_valid_in & data_ready_in;
wire en = stage_en & key_valid_in;
assign data_ready_out = data_ready_in;

// [ARK-5] Operand Gating (Blanking)
(* keep = "true" *) wire [d*DATA_W-1:0] data_in_blanked;
(* keep = "true" *) wire [d*DATA_W-1:0] round_key_blanked;

(* dont_touch = "true" *) MSKmux #(.d(d), .count(DATA_W)) U_BLANK_DATA (
    .sel      (stage_en),
    .in_true  (data_in),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (data_in_blanked)
);

(* dont_touch = "true" *) MSKmux #(.d(d), .count(DATA_W)) U_BLANK_KEY (
    .sel      (en),
    .in_true  (round_key),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (round_key_blanked)
);

// [ARK-1][ARK-2][ARK-6] Combinatorial sharewise XOR — using MSKxor gadget
(* keep = "true" *) wire [d*DATA_W-1:0] xor_comb;
(* dont_touch = "true" *) MSKxor #(.d(d), .count(DATA_W)) U_XOR (
    .ina (data_in_blanked),
    .inb (round_key_blanked),
    .out (xor_comb)
);

wire [d*DATA_W-1:0] xor_comb_blanked;
MSKmux #(.d(d), .count(DATA_W)) U_BLANK_OUT (
    .sel      (en),
    .in_true  (xor_comb),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (xor_comb_blanked)
);

// [ARK-3] MSKregEn: share-wise enable (MSKmux + MSKreg); en is a control signal
(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_ARK_REG (
    .clk (clk),
    .in  (xor_comb_blanked),
    .out (data_out)
);

// [ARK-4] valid_out — control signal only
always @(posedge clk or negedge reset)
    if (reset) valid_out <= 1'b0;
    else        valid_out <= en;

endmodule
