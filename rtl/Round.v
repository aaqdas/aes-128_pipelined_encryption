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
// --- Debug Logic Tools ---
`ifndef SYNTHESIS
    // Task to print the current state of the transformation
    task dbg_print_stage;
        input [8*12:1] stage_name; // String name
        input [d*DATA_W-1:0] masked_data_shares;
        reg [DATA_W-1:0] state_plain;
        begin
            state_plain = dbg_xor_shares(masked_data_shares);
            $display("[%0t ns] STAGE: %s | Plaintext Share 0: %h | Plaintext Share 1: %h | Plaintext Unmasked State: %h", 
                     $time, stage_name, masked_data_shares[DATA_W-1:0], masked_data_shares[2*DATA_W-1:DATA_W], state_plain);
        end
    endtask
`endif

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




// ── Key delay pipeline: per-share per-stage using MSKmux + MSKreg
//    Implements blanking via MSKmux and always-on MSKreg captures. Capture
//    occurs when `data_valid_in & data_ready_out` is high. Registers are
//    annotated to prevent synthesis from collapsing share boundaries.
localparam integer KEY_STAGES = (LAST_ROUND == 0) ? 7 : 6;
wire [d*DATA_W-1:0] round_key_delayed;

(* keep = "true" *) wire [d*DATA_W-1:0] round_key_stage [0:KEY_STAGES];
(* keep = "true" *) reg  [KEY_STAGES-1:0] key_valid_pipe;

assign round_key_stage[0] = round_key;

genvar sh, ks;
generate
    for (ks = 0; ks < KEY_STAGES; ks = ks + 1) begin : KEY_DELAY
            wire [d*DATA_W-1:0] mux_out;
            wire [d*DATA_W-1:0] zero_bus;

            (* dont_touch = "true" *)
            MSKcst #(.d(d), .count(DATA_W)) U_KEY_ZERO (
                .cst({DATA_W{1'b0}}),
                .out(zero_bus)
            );

            MSKmux #(.d(d), .count(DATA_W)) U_KEY_BLANK (
                .sel (ks == 0 ? key_valid_in & data_valid_in : key_valid_pipe[ks-1]),
                .in_true (round_key_stage[ks]),
                .in_false(zero_bus),
                .out (mux_out)
            );

            (* keep = "true", dont_touch = "true" *) MSKreg #(.d(d), .count(DATA_W)) U_KEY_REG (
                .clk (clk),
                .in  (mux_out),
                .out (round_key_stage[ks+1])
            );
    end
endgenerate

assign round_key_delayed = round_key_stage[KEY_STAGES];

always @(posedge clk) begin
    if (reset) begin
        key_valid_pipe <= {KEY_STAGES{1'b0}};
    end else begin
        key_valid_pipe <= {key_valid_pipe[KEY_STAGES-2:0], (key_valid_in & data_valid_in)};
    end
end

// ── AddRoundKey (1-cycle latency) ───────────────────────────────────────────-
(* dont_touch = "true" *) AddRoundKey #(.DATA_W(DATA_W), .d(d)) U_KEY (
    .clk          (clk),
    .reset        (reset),
    .data_valid_in(valid_mix2key),
    .data_ready_in(data_ready_in),
    .data_ready_out(ready_mix2key),
    .key_valid_in (key_valid_pipe[KEY_STAGES-1]),
    .data_in      (data_mix2key),
    .round_key    (round_key_delayed),
    .valid_out    (valid_out),
    .data_out     (data_out)
);

// ── Debug Monitors ───────────────────────────────────────────────────────────
`ifndef SYNTHESIS

wire [d*DATA_W-1:0] data2_sub2shift_debug;
shbus2shares #(.d(2), .count(DATA_W)) UDEBUG_SUB (
    .shbus  (data_sub2shift),
    .shares (data2_sub2shift_debug)
);

wire [d*DATA_W-1:0] data2_shift2mix_debug;
shbus2shares #(.d(2), .count(DATA_W)) UDEBUG_SHIFT (
    .shbus  (data_shift2mix),
    .shares (data2_shift2mix_debug)
);

wire [d*DATA_W-1:0] data2_mix2key_debug;
shbus2shares #(.d(2), .count(DATA_W)) UDEBUG_MIX (
    .shbus  (data_mix2key),
    .shares (data2_mix2key_debug)
);

always @(posedge clk) begin
    if (valid_sub2shift) 
        dbg_print_stage("SUB_BYTES  ", data2_sub2shift_debug);
    
    if (valid_shift2mix) 
        dbg_print_stage("SHIFT_ROWS ", data2_shift2mix_debug);
    
    if (valid_mix2key && LAST_ROUND == 0) 
        dbg_print_stage("MIX_COLUMNS", data2_mix2key_debug);
end
`endif

endmodule
