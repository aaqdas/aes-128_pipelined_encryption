/*
Project        : AES
Standard doc.  : FIPS 197
Module name    : SBox block
Dependancy     :
Design doc.    : 
References     : 
Description    : Sbox is a lookup/substitution table to 
                 substitute the input byte
Owner          : Amr Salah
*/

`timescale 1 ns/1 ps

module SBox  
#(
    parameter d         = 2      // number of shares (d >= 2 for masking)
) 
(
input clk,               //system clock
input reset,             //asynch active low reset
input valid_in,          //valid input signal
input [d*8-1:0] sh_data_in,        //SBox input byte
output [d*8-1:0] sh_data_out,   //SBox output
input [d*(4*d*(d-1))-1:0]rnd_bus0w,
input [d*(2*d*(d-1))-1:0]rnd_bus1w,
input [d*(4*d*(d-1))-1:0]rnd_bus2w,
input [d*(8*d*(d-1))-1:0]rnd_bus3w
);


// Add these to ensure the shares remain physically separate wires in the netlist
(* keep = "true" *) wire [d-1:0] i0, i1, i2, i3, i4, i5, i6, i7;
(* keep = "true" *) wire [d-1:0] o0, o1, o2, o3, o4, o5, o6, o7;

wire [d*8-1:0] addr_gated;
wire [d*8-1:0] zeros_data_in;
wire [d*8-1:0] addr_sync;

MSKcst #(.d(d),.count(8))
cst_zeros(
    .cst(8'h00),
    .out(zeros_data_in)
);

MSKmux #(.d(d),.count(8)) U_MSKMUX (
  .sel(valid_in),
  .in_true(sh_data_in),
  .in_false(zeros_data_in),
  .out(addr_gated)
);

MSKreg #(.d(d), .count(8)) U_SBOX_INPUT (
    .clk(clk),
    .in(addr_gated),
    .out(addr_sync)
);

assign i0 = addr_sync[0*d +: d];
assign i1 = addr_sync[1*d +: d];
assign i2 = addr_sync[2*d +: d];
assign i3 = addr_sync[3*d +: d];
assign i4 = addr_sync[4*d +: d];
assign i5 = addr_sync[5*d +: d];
assign i6 = addr_sync[6*d +: d];
assign i7 = addr_sync[7*d +: d];

assign sh_data_out = {o7,o6,o5,o4,o3,o2,o1,o0};

gen_sbox #(.d(d)) U_GEN_SBOX (
  // Circuit inputs IOs
	.clk(clk),
	.i0(i0),
	.i1(i1),
	.i2(i2),
	.i3(i3),
	.i4(i4),
	.i5(i5),
	.i6(i6),
	.i7(i7),
	.rnd_bus0w(rnd_bus0w),
	.rnd_bus1w(rnd_bus1w),
	.rnd_bus2w(rnd_bus2w),
  .rnd_bus3w(rnd_bus3w),
  .inverse(0),
	// Circuit outputs IOs
	.o0(o0),
	.o1(o1),
	.o2(o2),
	.o3(o3),
	.o4(o4),
	.o5(o5),
	.o6(o6),
	.o7(o7)
);




endmodule 
