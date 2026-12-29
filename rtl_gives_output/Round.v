/*
Project        : AES - Masked Implementation
Standard doc.  : FIPS 197
Module name    : Round block (masked)
Description    : Chains SubBytes → ShiftRows → [MixColumns] → AddRoundKey
                 using masked gadgets.  Total latency = 7 cycles
                 (SubBytes=4, ShiftRows=1, MixColumns=1, AddRoundKey=1).
                 When LAST_ROUND=1, MixColumns is bypassed → 6 cycles.

                 Randomness buses are passed through for SubBytes (16 Sboxes).
                 See SubBytes.v for bus width details.

Security Barriers Added:
  [RND-1] (* keep = "true" *) applied to data ports and internal wires connecting
          submodules to prevent synthesis logic optimization across share boundaries.
  [RND-2] Physical Separation: (* dont_touch = "true" *) attributes applied to
          all inner module instances.
*/

`timescale 1 ns/1 ps

module Round
#(
    parameter DATA_W     = 128,
    parameter d          = 2,
    parameter LAST_ROUND = 0    // 1 = skip MixColumns (final AES round)
)
(
    input  clk,
    input  reset,                         // active-low async reset
    input  data_valid_in,
    input  data_ready_in,
    output data_ready_out,
    input  key_valid_in,
    (* keep = "true" *) input  [d*DATA_W-1:0] data_in,        // masked data  (shbus)
    (* keep = "true" *) input  [d*DATA_W-1:0] round_key,      // masked key   (shbus)
    output valid_out,
    (* keep = "true" *) output [d*DATA_W-1:0] data_out,       // masked output (shbus)

    // ---- Randomness for 16 SubBytes Sboxes ----
    input  [16*(4*d*(d-1))-1:0]  sub_rnd_bus0w,
    input  [16*(2*d*(d-1))-1:0]  sub_rnd_bus1w,
    input  [16*(4*d*(d-1))-1:0]  sub_rnd_bus2w,
    input  [16*(8*d*(d-1))-1:0]  sub_rnd_bus3w
);

// ── Internal wires ───────────────────────────────────────────────────────────
(* keep = "true" *) wire [d*DATA_W-1:0] data_sub2shift;
(* keep = "true" *) wire [d*DATA_W-1:0] data_shift2mix;
(* keep = "true" *) wire [d*DATA_W-1:0] data_mix2key;

wire valid_sub2shift;
wire valid_shift2mix;
wire valid_mix2key;
wire ready_sub2shift;
wire ready_shift2mix;
wire ready_mix2key;

// ── SubBytes (4-cycle latency) ───────────────────────────────────────────────
(* dont_touch = "true" *) SubBytes #(.DATA_W(DATA_W), .d(d)) U_SUB (
    .clk       (clk),
    .reset     (reset),
    .valid_in  (data_valid_in),
    .data_ready_in(ready_sub2shift),
    .data_ready_out(data_ready_out),
    .data_in   (data_in),
    .valid_out (valid_sub2shift),
    .data_out  (data_sub2shift),
    .rnd_bus0w (sub_rnd_bus0w),
    .rnd_bus1w (sub_rnd_bus1w),
    .rnd_bus2w (sub_rnd_bus2w),
    .rnd_bus3w (sub_rnd_bus3w)
);

// ── ShiftRows (1-cycle latency) ──────────────────────────────────────────────
(* dont_touch = "true" *) ShiftRows #(.DATA_W(DATA_W), .d(d)) U_SH (
    .clk      (clk),
    .reset    (reset),
    .valid_in (valid_sub2shift),
    .data_ready_in(ready_shift2mix),
    .data_ready_out(ready_sub2shift),
    .data_in  (data_sub2shift),
    .valid_out(valid_shift2mix),
    .data_out (data_shift2mix)
);

// ── MixColumns (1-cycle latency) — skipped in final round ───────────────────
generate
    if (LAST_ROUND == 0) begin : GEN_MC
        (* dont_touch = "true" *) MixColumns #(.DATA_W(DATA_W), .d(d)) U_MIX (
            .clk      (clk),
            .reset    (reset),
            .valid_in (valid_shift2mix),
            .data_ready_in(ready_mix2key),
            .data_ready_out(ready_shift2mix),
            .data_in  (data_shift2mix),
            .valid_out(valid_mix2key),
            .data_out (data_mix2key)
        );
    end else begin : BYPASS_MC
        // Final round: wire ShiftRows output directly to AddRoundKey
        assign valid_mix2key = valid_shift2mix;
        assign data_mix2key  = data_shift2mix;
        assign ready_shift2mix = ready_mix2key;
    end
endgenerate

// ── AddRoundKey (1-cycle latency) ────────────────────────────────────────────
(* dont_touch = "true" *) AddRoundKey #(.DATA_W(DATA_W), .d(d)) U_KEY (
    .clk          (clk),
    .reset        (reset),
    .data_valid_in(valid_mix2key),
    .data_ready_in(data_ready_in),
    .data_ready_out(ready_mix2key),
    .key_valid_in (key_valid_in),
    .data_in      (data_mix2key),
    .round_key    (round_key),
    .valid_out    (valid_out),
    .data_out     (data_out)
);

endmodule
