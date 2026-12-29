/*
Project        : AES - Masked Implementation
Standard doc.  : FIPS 197
Module name    : KeyExpantion block (masked, pipelined — Option 1B)
Description    : Chains NO_ROUNDS masked RoundKeyGen modules to produce all
                 round keys concurrently using a pipelined architecture.
                 Each RoundKeyGen has 7-cycle latency matching the masked
                 Round modules.
                 Randomness buses for each RoundKeyGen are sliced from the
                 total input buses and exposed externally (Option 2B).

                 Randomness per RoundKeyGen (4 SubWord Sboxes):
                   rnd_bus0: 4*(4*d*(d-1)) bits
                   rnd_bus1: 4*(2*d*(d-1)) bits
                   rnd_bus2: 4*(4*d*(d-1)) bits
                   rnd_bus3: 4*(8*d*(d-1)) bits
                 Total bus widths are NO_ROUNDS times these values.

Security Barriers Added:
  [KE-1] (* keep = "true" *) applied to data ports and W_array to preserve
         share boundaries preventing cross-share logic merging.
  [KE-2] Physical Separation: (* dont_touch = "true" *) attributes applied to
         all RoundKeyGen instances to prevent synthesis optimization across
         the boundary.
*/

`timescale 1 ns/1 ps

module KeyExpantion
#(
    parameter DATA_W    = 128,
    parameter KEY_L     = 128,
    parameter NO_ROUNDS = 10,
    parameter d         = 2
)
(
    input  clk,
    input  reset,                                    // active-low async reset
    input  valid_in,
    input  data_ready_in,
    (* keep = "true" *) input  [d*KEY_L-1:0] cipher_key,                // masked cipher key (shbus)
    (* keep = "true" *) output [(NO_ROUNDS*d*DATA_W)-1:0] W,             // all round keys (shbus)
    output [NO_ROUNDS-1:0] valid_out,               // per-round-key valid

    // ---- Randomness for all RoundKeyGen instances (fresh every cycle) ----
    // Each RoundKeyGen needs 4 * rnd_busX bits (4 SubWord Sboxes)
    // Total = NO_ROUNDS * 4 * rnd_busX
    input  [NO_ROUNDS*4*(4*d*(d-1))-1:0]  rnd_bus0w,
    input  [NO_ROUNDS*4*(2*d*(d-1))-1:0]  rnd_bus1w,
    input  [NO_ROUNDS*4*(4*d*(d-1))-1:0]  rnd_bus2w,
    input  [NO_ROUNDS*4*(8*d*(d-1))-1:0]  rnd_bus3w
);

// Per-RoundKeyGen randomness widths
localparam RKG_RND0 = 4*(4*d*(d-1));
localparam RKG_RND1 = 4*(2*d*(d-1));
localparam RKG_RND2 = 4*(4*d*(d-1));
localparam RKG_RND3 = 4*(8*d*(d-1));

// Round constant table
wire [31:0] RCON [0:9];
assign RCON[0] = 32'h01000000;
assign RCON[1] = 32'h02000000;
assign RCON[2] = 32'h04000000;
assign RCON[3] = 32'h08000000;
assign RCON[4] = 32'h10000000;
assign RCON[5] = 32'h20000000;
assign RCON[6] = 32'h40000000;
assign RCON[7] = 32'h80000000;
assign RCON[8] = 32'h1b000000;
assign RCON[9] = 32'h36000000;

wire [NO_ROUNDS-1:0] keygen_valid_out;
(* keep = "true" *) wire [d*DATA_W-1:0]  W_array [0:NO_ROUNDS-1];
wire key_launch_en;

assign key_launch_en = valid_in & data_ready_in;

// First RoundKeyGen takes cipher_key as input
(* dont_touch = "true" *) RoundKeyGen #(.KEY_L(KEY_L), .d(d)) RKGEN_U0 (
    .clk       (clk),
    .reset     (reset),
    .RCON_Word (RCON[0]),
    .valid_in  (key_launch_en),
    .key       (cipher_key),
    .round_key (W_array[0]),
    .valid_out (keygen_valid_out[0]),
    .rnd_bus0w (rnd_bus0w[0*RKG_RND0 +: RKG_RND0]),
    .rnd_bus1w (rnd_bus1w[0*RKG_RND1 +: RKG_RND1]),
    .rnd_bus2w (rnd_bus2w[0*RKG_RND2 +: RKG_RND2]),
    .rnd_bus3w (rnd_bus3w[0*RKG_RND3 +: RKG_RND3])
);

// Chained RoundKeyGen modules
genvar i;
generate
    for (i = 1; i < NO_ROUNDS; i = i+1) begin : ROUND_KEY_GEN
        (* dont_touch = "true" *) RoundKeyGen #(.KEY_L(KEY_L), .d(d)) RKGEN_U (
            .clk       (clk),
            .reset     (reset),
            .RCON_Word (RCON[i]),
            .valid_in  (keygen_valid_out[i-1]),
            .key       (W_array[i-1]),
            .round_key (W_array[i]),
            .valid_out (keygen_valid_out[i]),
            .rnd_bus0w (rnd_bus0w[i*RKG_RND0 +: RKG_RND0]),
            .rnd_bus1w (rnd_bus1w[i*RKG_RND1 +: RKG_RND1]),
            .rnd_bus2w (rnd_bus2w[i*RKG_RND2 +: RKG_RND2]),
            .rnd_bus3w (rnd_bus3w[i*RKG_RND3 +: RKG_RND3])
        );
    end
endgenerate

// Flatten all round keys into W output
// assign W = { W_array[0], W_array[1], W_array[2], W_array[3], W_array[4],
//              W_array[5], W_array[6], W_array[7], W_array[8], W_array[9] };
// Concatenate W_array in a generate loop to avoid synthesis issues with large multi-dimensional arrays
wire [(NO_ROUNDS*d*DATA_W)-1:0] W_tmp;
generate
    for (i = 0; i < NO_ROUNDS; i = i+1
        ) begin : W_FLATTEN
        assign W_tmp[(NO_ROUNDS-1-i)*d*DATA_W +: d*DATA_W] = W_array[i];
    end
endgenerate



MSKreg #(.d(2), .count(NO_ROUNDS*d*DATA_W)) U_W_REG (
    .clk (clk),
    .in  (W_tmp),
    .out (W)
);

assign valid_out = keygen_valid_out;

endmodule