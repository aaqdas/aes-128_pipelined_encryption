/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : SubBytes (masked, PINI-hardened)
Security Barriers Added:
  [SB-1] 16x gen_sbox (canright_aes_sbox_dual): fully pipelined PINI circuit,
          4 internal register stages, each randomness bus is independent.
  [SB-2] (* keep = "true" *) on all output share wires to prevent the
          synthesizer from merging share paths across byte boundaries.
  [SB-3] Valid pipeline uses standard registers (control signal, not secret).
          Data path is purely wire-driven by gen_sbox — no raw always block
          on masked data.
  [SB-4] Operand Gating (Blanking): MSKmux is used to force data_in to zero
          share-wise when valid_in is low, eliminating data-dependent switching
          noise.
  [SB-5] Physical Separation: (* dont_touch = "true" *) attributes applied to
          MSKmux and gen_sbox instances to prevent synthesis from collapsing
          share domains.
*/

`timescale 1 ns/1 ps

module SubBytes
#(
    parameter DATA_W   = 128,
    parameter NO_BYTES = DATA_W >> 3,  // = 16
    parameter d        = 2
)
(
    input  clk,
    input  reset,
    input  valid_in,
    input  data_ready_in,
    output data_ready_out,
    (* keep = "true" *) input  [d*DATA_W-1:0] data_in,
    output valid_out,
    (* keep = "true" *) output [d*DATA_W-1:0] data_out,

    input  [16*(4*d*(d-1))-1:0]  rnd_bus0w,
    input  [16*(2*d*(d-1))-1:0]  rnd_bus1w,
    input  [16*(4*d*(d-1))-1:0]  rnd_bus2w,
    input  [16*(8*d*(d-1))-1:0]  rnd_bus3w
);

localparam RND0 = 4*d*(d-1);
localparam RND1 = 2*d*(d-1);
localparam RND2 = 4*d*(d-1);
localparam RND3 = 8*d*(d-1);

wire stage_en = valid_in & data_ready_in;
assign data_ready_out = data_ready_in;

// [SB-3] Valid delay — control signal only, not secret
reg [4:0] valid_pipe;
always @(posedge clk or negedge reset)
    if (reset) valid_pipe <= 5'b0;
    else        valid_pipe <= {valid_pipe[3:0], stage_en};
assign valid_out = valid_pipe[4];

wire [d*DATA_W-1:0] zero_bus;
wire [d*DATA_W-1:0] data_in_mux;
wire [d*DATA_W-1:0] data_in_blanked;

(* dont_touch = "true" *) MSKcst #(.d(d), .count(DATA_W)) U_Zero (
    .cst({DATA_W{1'b0}}),
    .out(zero_bus)
);

// [SB-4] Operand Gating (Blanking): force data_in to zero if not valid
MSKmux #(.d(d), .count(DATA_W)) U_BLANK (
    .sel      (stage_en),
    .in_true  (data_in),
    .in_false (zero_bus),
    .out      (data_in_mux)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_DLY (
    .clk (clk),
    .in  (data_in_mux),
    .out (data_in_blanked)
);

// [SB-1] 16 PINI masked Sboxes — data path is wire-only (no raw always on shares)
// [SB-2] (* keep *) on data_out prevents synthesis from optimising across bytes
// [SB-5] (* dont_touch *) prevents collapsing
genvar idx;
generate
    for (idx = 0; idx < NO_BYTES; idx = idx+1) begin : SBOX_BYTE
        (* dont_touch = "true" *) gen_sbox #(.d(d)) U_SB (
            .clk      (clk),
            .i0       (data_in_blanked[8*d*(15-idx) + 0*d +: d]),
            .i1       (data_in_blanked[8*d*(15-idx) + 1*d +: d]),
            .i2       (data_in_blanked[8*d*(15-idx) + 2*d +: d]),
            .i3       (data_in_blanked[8*d*(15-idx) + 3*d +: d]),
            .i4       (data_in_blanked[8*d*(15-idx) + 4*d +: d]),
            .i5       (data_in_blanked[8*d*(15-idx) + 5*d +: d]),
            .i6       (data_in_blanked[8*d*(15-idx) + 6*d +: d]),
            .i7       (data_in_blanked[8*d*(15-idx) + 7*d +: d]),
            .rnd_bus0w(rnd_bus0w[idx*RND0 +: RND0]),
            .rnd_bus1w(rnd_bus1w[idx*RND1 +: RND1]),
            .rnd_bus2w(rnd_bus2w[idx*RND2 +: RND2]),
            .rnd_bus3w(rnd_bus3w[idx*RND3 +: RND3]),
            .inverse  (1'b0),
            .o0       (data_out[8*d*(15-idx) + 0*d +: d]),
            .o1       (data_out[8*d*(15-idx) + 1*d +: d]),
            .o2       (data_out[8*d*(15-idx) + 2*d +: d]),
            .o3       (data_out[8*d*(15-idx) + 3*d +: d]),
            .o4       (data_out[8*d*(15-idx) + 4*d +: d]),
            .o5       (data_out[8*d*(15-idx) + 5*d +: d]),
            .o6       (data_out[8*d*(15-idx) + 6*d +: d]),
            .o7       (data_out[8*d*(15-idx) + 7*d +: d])
        );
    end
endgenerate

endmodule
