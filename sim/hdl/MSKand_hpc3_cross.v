// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-P-2.0
// Copyright SIMPLE-Crypto Contributors.
// This source describes Open Hardware and is licensed under the CERN-OHL-P v2.
// You may redistribute and modify this source and make products using it under
// the terms of the CERN-OHL-P v2 (https://ohwr.org/cern_ohl_p_v2.txt).
// This source is distributed WITHOUT ANY EXPRESS OR IMPLIED WARRANTY, INCLUDING
// OF MERCHANTABILITY, SATISFACTORY QUALITY AND FITNESS FOR A PARTICULAR PURPOSE.
// Please see the CERN-OHL-P v2 for applicable conditions.

// Masked AND HPC3 gadget (only corss-domain terms).
`ifdef FULLVERIF

`endif
`ifdef MATCHI

`endif
`ifndef DEFAULTSHARES
`define DEFAULTSHARES 2
`endif
module MSKand_hpc3_cross #(parameter integer d=`DEFAULTSHARES)
(ina, inb, rnd, clk, out);

`include "MSKand_hpc3.vh"
localparam integer mat_rnd = hpc3rnd/2;


input  [d-1:0] ina;

input  [d-1:0] inb;


input [hpc3rnd-1:0] rnd;

input clk;


output [d-1:0] out;

wire [d-1:0] ina_prev;
bin_REG #(.W(d)) REGin_ina_prev (
    .clk(clk),
    .in(ina),
    .out(ina_prev)
);

MSKand_hpc3_cross_er #(.d(d))
inner(
    .ina(ina),
    .ina_prev(ina_prev),
    .inb(inb),
    .rnd(rnd),
    .clk(clk),
    .out(out)
);

endmodule
