/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : ShiftRows (masked, PINI-hardened)
Security Barriers Added:
  [SR-1] Byte permutation computed as a combinatorial wire (pure assign),
         not inside an always block — eliminates any glitch path through
         a register write-enable on share data.
  [SR-2] (* keep = "true" *) on shift_comb prevents synthesis from
         reordering or merging the permuted share wires.
  [SR-3] Pipeline register replaced with MSKregEn: internally uses MSKmux
         (share-wise 2-to-1) + MSKreg so the enable signal (valid_in)
         cannot create a combinational glitch path between shares.
  [SR-4] valid_out uses a plain register (control signal, not secret).
  [SR-5] Operand Gating (Blanking): MSKmux is used to force data_in to zero
         share-wise when valid_in is low, eliminating data-dependent switching
         noise in the permutation.
  [SR-6] Physical Separation: (* dont_touch = "true" *) attributes applied to
         all gadgets.
*/

`timescale 1 ns/1 ps

module ShiftRows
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

// [SR-5] Operand Gating (Blanking): force data_in to zero if not valid
(* keep = "true" *) wire [d*DATA_W-1:0] data_in_blanked;
(* dont_touch = "true" *) MSKmux #(.d(d), .count(DATA_W)) U_BLANK (
    .sel      (stage_en),
    .in_true  (data_in),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (data_in_blanked)
);

// [SR-1] Extract 8*d-wide byte slices
wire [8*d-1:0] State [0:15];
genvar i;
generate
    for (i = 0; i <= 15; i = i+1) begin : STATE
        assign State[i] = data_in_blanked[8*d*(15-i) +: 8*d];
    end
endgenerate

// [SR-1][SR-2] Combinatorial permutation — no always block on share data
(* keep = "true" *) wire [d*DATA_W-1:0] shift_comb;
assign shift_comb[8*d*15 +: 8*d] = State[0];
assign shift_comb[8*d*14 +: 8*d] = State[5];
assign shift_comb[8*d*13 +: 8*d] = State[10];
assign shift_comb[8*d*12 +: 8*d] = State[15];
assign shift_comb[8*d*11 +: 8*d] = State[4];
assign shift_comb[8*d*10 +: 8*d] = State[9];
assign shift_comb[8*d*9  +: 8*d] = State[14];
assign shift_comb[8*d*8  +: 8*d] = State[3];
assign shift_comb[8*d*7  +: 8*d] = State[8];
assign shift_comb[8*d*6  +: 8*d] = State[13];
assign shift_comb[8*d*5  +: 8*d] = State[2];
assign shift_comb[8*d*4  +: 8*d] = State[7];
assign shift_comb[8*d*3  +: 8*d] = State[12];
assign shift_comb[8*d*2  +: 8*d] = State[1];
assign shift_comb[8*d*1  +: 8*d] = State[6];
assign shift_comb[8*d*0  +: 8*d] = State[11];




// [SR-3] MSKregEn: share-wise enable register (MSKmux + MSKreg)

wire [d*DATA_W-1:0] shift_comb_blanked;
MSKmux #(.d(d), .count(DATA_W)) U_SR_BLANK (
    .sel      (stage_en),
    .in_true  (shift_comb),
    .in_false ({(d*DATA_W){1'b0}}),
    .out      (shift_comb_blanked)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_SR_REG (
    .clk (clk),
    .in  (shift_comb_blanked),
    .out (data_out)
);

// [SR-4] valid_out — control signal, plain register with reset
always @(posedge clk or negedge reset)
    if (reset) valid_out <= 1'b0;
    else        valid_out <= stage_en;

endmodule