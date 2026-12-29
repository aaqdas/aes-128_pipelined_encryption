// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-P-2.0
// Copyright SIMPLE-Crypto Contributors.
// This source describes Open Hardware and is licensed under the CERN-OHL-P v2.
// You may redistribute and modify this source and make products using it under
// the terms of the CERN-OHL-P v2 (https://ohwr.org/cern_ohl_p_v2.txt).
// This source is distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING
// OF MERCHANTABILITY, SATISFACTORY QUALITY AND FITNESS FOR A PARTICULAR PURPOSE.
// Please see the CERN-OHL-P v2 for applicable conditions.

// Masked AND2 GHPC gadget.
`ifdef FULLVERIF

`endif
module MSKand_ghpc #(parameter integer d=2) (ina, inb, rnd, clk, out);

generate
if (d != 2) begin: gen_failure
    // Invalid parameter.
    inst_irrelevant_d parameter_d_must_be_2();
end
endgenerate


input  [1:0] ina;

input  [1:0] inb;

input rnd;

input clk;

output [1:0] out;

wire a0 = ina[0];
wire b0 = inb[0];

wire [4-1:0] fx1 = {~a0 & ~b0, ~a0 ^ b0, a0 & ~b0, a0 & b0};
reg [4-1:0] r_fx1;
always @(posedge clk) begin
    r_fx1 <= fx1 ^ {4{rnd}};
end


reg a1, b1;
always @(posedge clk) begin
    a1 <= ina[1];
    b1 <= inb[1];
end
wire [4-1:0] sel = {a1 & b1, a1 & ~b1, ~a1 & b1, ~a1 & ~b1};

reg [4-1:0] filtered;
always @(posedge clk) begin
    filtered <= r_fx1 & sel;
end

assign out[1] = ^filtered;


reg rnd_d, rnd_dd;

always @(posedge clk) begin
    rnd_d <= rnd;
    rnd_dd <= rnd_d;
end
assign out[0] = rnd_dd;


endmodule
