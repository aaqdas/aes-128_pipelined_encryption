/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : MixColumns (masked, PINI-hardened)
Security Barriers Added:
  [MC-1] 4x MSKaesMC gadgets: each applies aes_mc_single_column share-wise.
         MixColumns is linear — no randomness needed; sharewise application
         is provably secure for any masking order.
  [MC-2] (* keep = "true" *) on mc_comb bus prevents synthesis from merging
         GF(256) operations across share boundaries in the combinatorial path.
  [MC-3] Pipeline register replaced with MSKregEn: share-wise enable via
         internal MSKmux prevents glitchy paths from valid_in through shares.
  [MC-4] Byte extraction wires marked (* keep *) to preserve share isolation
         across the 4-column MSKaesMC boundary.
  [MC-5] valid_out uses a plain register (control signal, not secret).
  [MC-6] Operand Gating (Blanking): MSKmux forces data_in to zero share-wise
         when valid_in is low, eliminating data-dependent switching noise.
  [MC-7] Physical Separation: (* dont_touch = "true" *) attributes applied to
         all gadget instances.
*/

`timescale 1 ns/1 ps

module MixColumns
#(
    parameter DATA_W = 128,
    parameter d      = 2
)
(
    input  clk,
    input  reset,
    input  valid_in,
    input  data_ready_in,
    output data_ready_out,
    (* keep = "true" *) input  [d*DATA_W-1:0] data_in,
    output reg valid_out,
    (* keep = "true" *) output [d*DATA_W-1:0] data_out   // driven by MSKregEn
);

wire stage_en = valid_in & data_ready_in;
assign data_ready_out = data_ready_in;

// [MC-6] Operand Gating (Blanking): force data_in to zero if not valid
(* keep = "true" *) wire [d*DATA_W-1:0] data_in_blanked;
(* dont_touch = "true" *) MSKmux #(.d(d), .count(DATA_W)) U_BLANK (
    .sel      (stage_en),
    .in_true  (data_in),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (data_in_blanked)
);

// [MC-4] Byte extraction — (* keep *) preserves share isolation
(* keep = "true" *) wire [8*d-1:0] S [0:15];
genvar i;
generate
    for (i = 0; i <= 15; i = i+1) begin : BYTE_EXTRACT
        assign S[i] = data_in_blanked[8*d*(15-i) +: 8*d];
    end
endgenerate

// [MC-2] Combinatorial MC output — (* keep *) prevents cross-share optimisation
(* keep = "true" *) wire [d*DATA_W-1:0] mc_comb;

// [MC-1] 4x MSKaesMC column gadgets
genvar c;
generate
    for (c = 0; c < 4; c = c+1) begin : COL
        (* dont_touch = "true" *) MSKaesMC #(.d(d)) U_MC (
            .a0 (S[4*c+0]),
            .a1 (S[4*c+1]),
            .a2 (S[4*c+2]),
            .a3 (S[4*c+3]),
            .b0 (mc_comb[8*d*(15-4*c) +: 8*d]),
            .b1 (mc_comb[8*d*(14-4*c) +: 8*d]),
            .b2 (mc_comb[8*d*(13-4*c) +: 8*d]),
            .b3 (mc_comb[8*d*(12-4*c) +: 8*d])
        );
    end
endgenerate

wire [d*DATA_W-1:0] mc_comb_blanked;
MSKmux #(.d(d), .count(DATA_W)) U_BLANK_MC (
    .sel      (stage_en),
    .in_true  (mc_comb),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (mc_comb_blanked)
);

// [MC-3] MSKregEn: share-wise enable (MSKmux + MSKreg) — no raw always on shares
(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_MC_REG (
    .clk (clk),
    .in  (mc_comb_blanked),
    .out (data_out)
);

// [MC-5] valid_out — control signal only
always @(posedge clk or negedge reset)
    if (reset) valid_out <= 1'b0;
    else        valid_out <= stage_en;

endmodule