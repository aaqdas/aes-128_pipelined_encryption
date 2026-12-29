
module MSKnor_hpc2 #(parameter integer d=2) (ina, inb, rnd, clk, out);

`include "MSKand_hpc2.vh"


input  [d-1:0] ina;

input  [d-1:0] inb;


input [hpc2rnd-1:0] rnd;

input clk;

output [d-1:0] out;

wire [d-1:0] not_a, not_b;

MSKinv #(.d(d)) nota (.in(ina), .out(not_a));
MSKinv #(.d(d)) notb (.in(inb), .out(not_b));
MSKand_hpc2 #(.d(d)) andg (.ina(not_a), .inb(not_b), .rnd(rnd), .clk(clk), .out(out));

endmodule
