/*
Project        : AES - Masked Implementation (PINI-Hardened)
Standard doc.  : FIPS 197
Module name    : RoundKeyGen (masked, PINI-hardened — Refactored for strict compliance)
Security Barriers Added:
  [RKG-1] 4x gen_sbox for SubWord: fully PINI-compliant masked S-Boxes.
  [RKG-2] Key_SecondStage delay chain: 6x MSKreg gadgets (cycle-accurate with gen_sbox 5-cycle
           latency + 1-cycle U_W0_BARRIER). No raw always blocks on masked key material;
           each share register is atomic.
  [RKG-3] round_key_delayed and round_key output: MSKregEn (share-wise enable via internal MSKmux).
           Prevents glitchy clock-enable paths from mixing shares during transitions.
  [RKG-4] (* keep = "true" *) on temp_round_key and temp_word prevents synthesis collapse.
  [RKG-5] Logic Substitution: All XOR chains (new_W0 through new_W3) use (* dont_touch = "true" *)
           MSKxor gadgets. RCON constant expanded to share-0 on shbus.
  [RKG-6] Valid signal pipeline: 6-bit valid_sb_pipe aligns with 6-cycle total latency
           (5-cycle gen_sbox + 1-cycle U_W0_BARRIER).
  [RKG-7] Operand Gating (Blanking): MSKmux forces Key_FirstStage to zero share-wise when invalid.
  [RKG-8] GLITCH-STOP: MSKreg barrier inserted after new_W0 (U_W0_BARRIER) to break combinational
           glitch propagation before W1, W2, W3 XORs reach downstream gates.
  [RKG-9] Bit Indexing Fixed: Corrected formulas from d*(N*WORD-1) to d*N*WORD-1 for d=2 PINI.
  [RKG-10] Physical Separation: (* dont_touch = "true" *) on all gadgets prevents share-domain collapse.

Pipeline depth summary (from Key_FirstStage):
  Depth 1  : Key_FirstStage captured (U_STAGE1 MSKreg)
  Depth 1  : Key_RotWord (wire permutation, no register)
  Depth 1-5: gen_sbox internal pipeline (5 cycles)
  Depth 5  : Key_SubBytes valid; temp_word valid (combinational from SubBytes)
  Depth 5  : new_W0 valid (combinational XOR of temp_word and ksd[4])
  Depth 6  : new_W0_reg valid (U_W0_BARRIER MSKreg)
  Depth 6  : new_W1, new_W2, new_W3 valid (combinational from new_W0_reg and ksd[5])
  Depth 6  : temp_round_key valid (concatenation of above)
  Depth 7  : round_key_delayed_w valid (U_STAGE3 MSKreg, blanked by subbytes_valid_out delayed +1)
  Depth 8  : round_key valid (U_STAGE4 MSKreg, blanked by valid_round_key)

Reset polarity: ACTIVE-HIGH. reset=1 clears all valid registers. reset=0 = running.

Valid signal alignment:
  valid_FirstStage    : depth 1  (registered valid_in)
  valid_sb_pipe[5]    : depth 6  (subbytes_valid_out) — gates U_STAGE3_BLANK
  valid_xor_chain     : depth 7  (subbytes_valid_out + 1) — simulation monitor only
  valid_round_key     : depth 7  (registered subbytes_valid_out) — gates U_STAGE4_BLANK
  valid_out_r         : depth 8  (registered valid_round_key) — drives valid_out
*/

`timescale 1 ns/1 ps

module RoundKeyGen
#(
    parameter KEY_L = 128,
    parameter WORD  = 32,
    parameter d     = 2
)
(
    input  clk,
    input  reset,
    input  [WORD-1:0]            RCON_Word,
    input                        valid_in,
    (* keep = "true" *) input  [d*KEY_L-1:0] key,
    (* keep = "true" *) output [d*KEY_L-1:0] round_key,
    output                       valid_out,

    input  [4*(4*d*(d-1))-1:0]  rnd_bus0w,
    input  [4*(2*d*(d-1))-1:0]  rnd_bus1w,
    input  [4*(4*d*(d-1))-1:0]  rnd_bus2w,
    input  [4*(8*d*(d-1))-1:0]  rnd_bus3w
);

localparam RND0 = 4*d*(d-1);
localparam RND1 = 2*d*(d-1);
localparam RND2 = 4*d*(d-1);
localparam RND3 = 8*d*(d-1);


// ============================================================================
// Stage 1: Input capture with blanking
// [RKG-3][RKG-7] MSKmux forces key shares to zero when valid_in is low,
//                then MSKreg atomically captures the blanked result.
// ============================================================================

(* keep = "true" *) wire [d*KEY_L-1:0] Key_FirstStage;
wire [d*KEY_L-1:0] Key_FirstStage_in_blanked;
wire [d*KEY_L-1:0] zero_key_bus;
reg  valid_FirstStage;

// Zero constant for blanking
(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_STAGE1_ZERO (
    .cst ({KEY_L{1'b0}}),
    .out (zero_key_bus)
);

// Blank invalid key to zero before register
(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_STAGE1_BLANK (
    .sel      (valid_in),
    .in_true  (key),
    .in_false (zero_key_bus),
    .out      (Key_FirstStage_in_blanked)
);

// Always-on register captures blanked data
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_STAGE1 (
    .clk (clk),
    .in  (Key_FirstStage_in_blanked),
    .out (Key_FirstStage)
);

always @(posedge clk or posedge reset)
    if (reset) valid_FirstStage <= 1'b0;
    else       valid_FirstStage <= valid_in;


// ============================================================================
// Operand gating on Key_FirstStage
// [RKG-7] Additional blanking stage: force key shares to zero if not valid.
//         This protects both the RotWord path and the Key_SecondStage delay chain.
// ============================================================================

(* keep = "true" *) wire [d*KEY_L-1:0] Key_FirstStage_blanked;
wire [d*KEY_L-1:0] zero_gate_bus;

// [RKG-7] Zero constant generated via MSKcst gadget — consistent with all other
//         blanking sites; never use inline literals on secret-domain ports.
(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_GATE_ZERO (
    .cst ({KEY_L{1'b0}}),
    .out (zero_gate_bus)
);

(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_BLANK (
    .sel      (valid_FirstStage),
    .in_true  (Key_FirstStage),
    .in_false (zero_gate_bus),
    .out      (Key_FirstStage_blanked)
);


// ============================================================================
// RotWord: wire permutation on W3 (most-significant 32-bit word)
// No register here — purely structural, zero extra latency.
// Share-bus layout: for each bit position b, bits [d*b +: d] hold d shares of bit b.
// RotWord rotates bytes: {B3,B2,B1,B0} -> {B2,B1,B0,B3}
//   i.e. drop the top byte (bits 31:24) to position 0, shift rest up.
//   In shbus terms: lower d*24 bits move to upper positions, upper d*8 bits move to bottom.
// SECURITY NOTE: This is a share-preserving structural wire permutation only.
//   Each output bit [d*b +: d] connects to exactly one input bit [d*b' +: d] with the
//   same d share-lanes intact. No share index is ever mixed with another share index.
//   (* dont_touch *) prevents synthesis from reordering or merging wires across lanes.
// ============================================================================

// RotWord source is W3 ONLY: least-significant d*WORD bits of Key_FirstStage_blanked.
// Key shbus layout (MSB first): [W0|W1|W2|W3], so W3 = [d*WORD-1 : 0].
// RotWord({B3,B2,B1,B0}) = {B2,B1,B0,B3}:
//   B3 is the most-significant byte of W3: W3[d*WORD-1 : d*(WORD-8)]
//   B2,B1,B0 are the lower three bytes:   W3[d*(WORD-8)-1 : 0]
// BUG FIXED: previous code sliced the full key bus (d*KEY_L wide) instead of
//            W3 (d*WORD wide), pulling bits from W2 into the sbox — wrong SubWord.
(* keep = "true" *) (* dont_touch = "true" *) wire [d*WORD-1:0] Key_RotWord;
wire [d*WORD-1:0] W3_shbus;
assign W3_shbus    = Key_FirstStage_blanked[d*WORD-1 : 0];
assign Key_RotWord = {W3_shbus[d*(WORD-8)-1 : 0],
                      W3_shbus[d*WORD-1     : d*(WORD-8)]};


// ============================================================================
// SubWord: 4x PINI masked S-Boxes
// [RKG-1] Each gen_sbox is independently PINI-compliant.
//         Output wires form the PINI boundary; no combinational paths cross sboxes.
//         gen_sbox has a 5-cycle internal pipeline latency.
// ============================================================================

(* keep = "true" *) wire [d*WORD-1:0] Key_SubBytes;
wire subbytes_valid_out;

// [RKG-6] 6-bit pipe: 5 cycles for gen_sbox + 1 cycle for U_W0_BARRIER.
//         subbytes_valid_out fires when new_W0_reg (and thus new_W1/W2/W3) are valid.
reg [5:0] valid_sb_pipe;
always @(posedge clk or posedge reset)
    if (reset) valid_sb_pipe <= 6'b0;
    else       valid_sb_pipe <= {valid_sb_pipe[4:0], valid_FirstStage};
assign subbytes_valid_out = valid_sb_pipe[3];

genvar j;
generate
    for (j = 0; j < 4; j = j+1) begin : SUBWORD_SBOX
        (* dont_touch = "true" *) gen_sbox #(.d(d)) U_SW (
            .clk       (clk),
            .i0        (Key_RotWord[d*8*j + 0*d +: d]),
            .i1        (Key_RotWord[d*8*j + 1*d +: d]),
            .i2        (Key_RotWord[d*8*j + 2*d +: d]),
            .i3        (Key_RotWord[d*8*j + 3*d +: d]),
            .i4        (Key_RotWord[d*8*j + 4*d +: d]),
            .i5        (Key_RotWord[d*8*j + 5*d +: d]),
            .i6        (Key_RotWord[d*8*j + 6*d +: d]),
            .i7        (Key_RotWord[d*8*j + 7*d +: d]),
            .rnd_bus0w (rnd_bus0w[j*RND0 +: RND0]),
            .rnd_bus1w (rnd_bus1w[j*RND1 +: RND1]),
            .rnd_bus2w (rnd_bus2w[j*RND2 +: RND2]),
            .rnd_bus3w (rnd_bus3w[j*RND3 +: RND3]),
            .inverse   (1'b0),
            .o0        (Key_SubBytes[d*8*j + 0*d +: d]),
            .o1        (Key_SubBytes[d*8*j + 1*d +: d]),
            .o2        (Key_SubBytes[d*8*j + 2*d +: d]),
            .o3        (Key_SubBytes[d*8*j + 3*d +: d]),
            .o4        (Key_SubBytes[d*8*j + 4*d +: d]),
            .o5        (Key_SubBytes[d*8*j + 5*d +: d]),
            .o6        (Key_SubBytes[d*8*j + 6*d +: d]),
            .o7        (Key_SubBytes[d*8*j + 7*d +: d])
        );
    end
endgenerate


// ============================================================================
// Key_SecondStage: 6x MSKreg delay chain
// [RKG-2] FIXED: 6 stages to match total XOR-chain depth:
//           5 cycles (gen_sbox latency) + 1 cycle (U_W0_BARRIER) = 6 cycles total.
//         ksd[4] feeds new_W0 XOR (combinational, depth 5 from Key_FirstStage).
//         ksd[5] feeds new_W1/W2/W3 XORs (combinational, depth 6 from Key_FirstStage,
//                after new_W0_reg is registered through U_W0_BARRIER).
//         Using two taps (ksd[4] and ksd[5]) ensures all four new_Wx words are
//         cycle-accurate with their respective XOR operands.
// ============================================================================

(* keep = "true" *) wire [d*KEY_L-1:0] ksd [0:5];

(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD0 (.clk(clk), .in(Key_FirstStage), .out(ksd[0]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD1 (.clk(clk), .in(ksd[0]),         .out(ksd[1]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD2 (.clk(clk), .in(ksd[1]),         .out(ksd[2]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD3 (.clk(clk), .in(ksd[2]),         .out(ksd[3]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD4 (.clk(clk), .in(ksd[3]),         .out(ksd[4]));
(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_KSD5 (.clk(clk), .in(ksd[4]),         .out(ksd[5]));

// ksd[4]: depth-5 tap — used for new_W0 XOR (before barrier)
// ksd[5]: depth-6 tap — used for new_W1/W2/W3 XORs (after barrier)
wire [d*KEY_L-1:0] Key_SecondStage_D4 = ksd[3];
wire [d*KEY_L-1:0] Key_SecondStage_D5 = ksd[4];
wire [d*KEY_L-1:0] Key_SecondStage_D6 = ksd[5];


// ============================================================================
// RCON expansion to share-bus format
// [RKG-5] RCON is a public constant. Injected via MSKcst-equivalent pattern:
//         share 0 receives the actual RCON bit; all other shares receive 0.
//         This preserves the masking invariant: XOR of all shares = SubBytes XOR RCON.
//
//         IMPORTANT: We cannot use a single MSKcst here because RCON_Word is a
//         runtime input (it changes each round), not a compile-time constant.
//         The generate loop below is the correct equivalent: it produces a
//         share-bus where only share-0 carries the public value and all higher
//         shares are tied to the synthesised-zero constant 1'b0.
//         (* dont_touch *) on the wire prevents synthesis from folding this
//         into the downstream MSKxor and obscuring the share-lane structure.
// ============================================================================

(* keep = "true" *) (* dont_touch = "true" *) wire [d*WORD-1:0] rcon_shbus;

genvar rb, rs;
generate
    for (rb = 0; rb < WORD; rb = rb+1) begin : RCON_BUS
        assign rcon_shbus[d*rb]      = RCON_Word[rb];  // share 0: public constant
        for (rs = 1; rs < d; rs = rs+1) begin : RCON_SHARES
            assign rcon_shbus[d*rb + rs] = 1'b0;       // shares 1..d-1: zero
        end
    end
endgenerate


// ============================================================================
// temp_word: SubWord output XOR RCON
// [RKG-5] MSKxor gadget; combinational, no register.
//         Depth from Key_FirstStage: 5 cycles (same as Key_SubBytes).
// ============================================================================

(* keep = "true" *) wire [d*WORD-1:0] temp_word;

(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_RCON_XOR (
    .ina (Key_SubBytes),
    .inb (rcon_shbus),
    .out (temp_word)
);


// ============================================================================
// XOR chain: new_W0 through new_W3
// [RKG-4][RKG-5][RKG-8][RKG-9]
//
// AES key schedule:
//   W0_new = W0_old XOR SubWord(RotWord(W3_old)) XOR RCON
//   W1_new = W1_old XOR W0_new
//   W2_new = W2_old XOR W1_new
//   W3_new = W3_old XOR W2_new
//
// Key_SecondStage word layout (128-bit key, MSB first):
//   [d*4*WORD-1 -: d*WORD]  = W0_old  (most significant word)
//   [d*3*WORD-1 -: d*WORD]  = W1_old
//   [d*2*WORD-1 -: d*WORD]  = W2_old
//   [d*1*WORD-1 -: d*WORD]  = W3_old  (least significant word)
//
// Depth accounting:
//   new_W0     : combinational from temp_word (D5) XOR Key_SecondStage_D5[W0] => depth 5
//   new_W0_reg : registered through U_W0_BARRIER => depth 6
//   new_W1     : combinational from new_W0_reg (D6) XOR Key_SecondStage_D6[W1] => depth 6 ✓
//   new_W2     : combinational from new_W1     (D6) XOR Key_SecondStage_D6[W2] => depth 6 ✓
//   new_W3     : combinational from new_W2     (D6) XOR Key_SecondStage_D6[W3] => depth 6 ✓
// ============================================================================

(* keep = "true" *) wire [d*WORD-1:0] new_W0, new_W0_reg, new_W1, new_W2, new_W3;

// W0_new = W0_old XOR temp_word  (both at depth 5)
(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W0 (
    .ina (Key_SecondStage_D4[d*4*WORD-1 -: d*WORD]),
    .inb (temp_word),
    .out (new_W0)
);

// [RKG-8] GLITCH-STOP barrier: register new_W0 before it fans out to W1/W2/W3 XORs.
//         Breaks combinational glitch propagation across the share-domain boundary.
//         Advances depth from 5 to 6, matching Key_SecondStage_D6.
(* dont_touch = "true" *) MSKreg #(.d(d), .count(WORD)) U_W0_BARRIER (
    .clk (clk),
    .in  (new_W0),
    .out (new_W0_reg)
);

// W1_new = W1_old XOR W0_new  (both at depth 6)
(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W1 (
    .ina (Key_SecondStage_D5[d*3*WORD-1 -: d*WORD]),
    .inb (new_W0_reg),
    .out (new_W1)
);

// W2_new = W2_old XOR W1_new  (both at depth 6)
(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W2 (
    .ina (Key_SecondStage_D5[d*2*WORD-1 -: d*WORD]),
    .inb (new_W1),
    .out (new_W2)
);

// W3_new = W3_old XOR W2_new  (both at depth 6)
(* dont_touch = "true" *) MSKxor #(.d(d), .count(WORD)) U_XOR_W3 (
    .ina (Key_SecondStage_D5[d*1*WORD-1 -: d*WORD]),
    .inb (new_W2),
    .out (new_W3)
);

// Concatenate into full round key word (all at depth 6)
(* keep = "true" *) wire [d*KEY_L-1:0] temp_round_key;
assign temp_round_key = {new_W0_reg, new_W1, new_W2, new_W3};


// ============================================================================
// Stage 3: Blanked register on temp_round_key
// [RKG-3] subbytes_valid_out (valid_sb_pipe[5]) is depth-6 aligned, gating
//         the MSKmux correctly for all four new_Wx signals.
// ============================================================================

(* keep = "true" *) wire [d*KEY_L-1:0] round_key_delayed_w;
wire [d*KEY_L-1:0] temp_round_key_blanked;
wire [d*KEY_L-1:0] zero_rkey_bus;
reg  valid_round_key;

(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_STAGE3_ZERO (
    .cst ({KEY_L{1'b0}}),
    .out (zero_rkey_bus)
);

(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_STAGE3_BLANK (
    .sel      (valid_sb_pipe[4]),
    .in_true  (temp_round_key),
    .in_false (zero_rkey_bus),
    .out      (temp_round_key_blanked)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_STAGE3 (
    .clk (clk),
    .in  (temp_round_key_blanked),
    .out (round_key_delayed_w)
);

assign valid_round_key = valid_sb_pipe[5];  // subbytes_valid_out is depth-6 aligned, matching round_key_delayed_w
// always @(posedge clk or posedge reset)
//     if (reset) valid_round_key <= 1'b0;
//     else       valid_round_key <= valid_sb_pipe[4];  // subbytes_valid_out is depth-6 aligned, matching round_key_delayed_w


// ============================================================================
// Stage 4: Output register with blanking
// [RKG-3] valid_round_key gates the final MSKmux before the output register.
// ============================================================================

wire [d*KEY_L-1:0] round_key_delayed_w_blanked;
wire [d*KEY_L-1:0] zero_out_bus;
reg  valid_out_r;

(* dont_touch = "true" *) MSKcst #(.d(d), .count(KEY_L)) U_STAGE4_ZERO (
    .cst ({KEY_L{1'b0}}),
    .out (zero_out_bus)
);

(* dont_touch = "true" *) MSKmux #(.d(d), .count(KEY_L)) U_STAGE4_BLANK (
    .sel      (valid_round_key),
    .in_true  (round_key_delayed_w),
    .in_false (zero_out_bus),
    .out      (round_key_delayed_w_blanked)
);

(* dont_touch = "true" *) MSKreg #(.d(d), .count(KEY_L)) U_STAGE4 (
    .clk (clk),
    .in  (round_key_delayed_w_blanked),
    .out (round_key)
);

always @(posedge clk or posedge reset)
    if (reset) valid_out_r <= 1'b0;
    else       valid_out_r <= valid_round_key;

assign valid_out = valid_out_r;


// ============================================================================
// Simulation monitors
//
// Guard strategy:
//   - Functions are declared OUTSIDE `ifndef SYNTHESIS so they are always
//     compiled. Synthesis tools ignore function bodies never called from
//     synthesisable code, so this is safe.
//   - The always/initial monitor blocks ARE inside `ifndef SYNTHESIS.
//     If your sim passes +define+SYNTHESIS at compile time (check your
//     Makefile / compile script) the block is silently skipped — that is
//     the most common reason for a blank console. Remove that define from
//     the simulation invocation, not from the synthesis invocation.
//   - The `initial block fires at t=0 unconditionally. If "RKG_MONITOR ACTIVE"
//     does not appear in your log, the `ifndef block is being suppressed.
// ============================================================================

// ----------------------------------------------------------------------------
// Unmask helpers — outside `ifndef so they always compile.
// Synthesis tools never call these; no hardware is inferred.
// ----------------------------------------------------------------------------

function automatic [127:0] dbg_unmask128;
    input [d*128-1:0] shbus;
    integer i;
    reg [127:0] result;
    begin
        result = shbus[127:0];
        for (i = 1; i < d; i = i+1)
            result = result ^ shbus[i*128 +: 128];
        dbg_unmask128 = result;
    end
endfunction

function automatic [31:0] dbg_unmask32;
    input [d*32-1:0] shbus;
    integer i;
    reg [31:0] result;
    begin
        result = shbus[31:0];
        for (i = 1; i < d; i = i+1)
            result = result ^ shbus[i*32 +: 32];
        dbg_unmask32 = result;
    end
endfunction

`ifndef SYNTHESIS

    // ------------------------------------------------------------------------
    // valid_xor_chain: registered one cycle after subbytes_valid_out.
    // Gates the XOR-chain monitor; new_W0_reg and new_W1/W2/W3 are all
    // stable at this point (depth 6 from Key_FirstStage).
    // ------------------------------------------------------------------------

    reg valid_xor_chain;
    always @(posedge clk or posedge reset)
        if (reset) valid_xor_chain <= 1'b0;
        else       valid_xor_chain <= valid_sb_pipe[4];

    // ------------------------------------------------------------------------
    // Cycle counter — heartbeat every clock so you can confirm simulation is
    // advancing even before any valid signal fires.
    // Comment out the heartbeat $display once the pipeline is confirmed working.
    // ------------------------------------------------------------------------

    // integer dbg_cycle;
    // initial begin
    //     dbg_cycle = 0;
    //     // Fires at t=0. If this line is ABSENT from your log then +define+SYNTHESIS
    //     // is active in your sim compile. Remove it from the sim invocation.
    //     $display("[%0t ns] RKG_MONITOR ACTIVE | d=%0d KEY_L=%0d WORD=%0d | reset=active-LOW (0=in-reset 1=running)",
    //              $time, d, KEY_L, WORD);
    // end

    // always @(posedge clk) begin
    //     dbg_cycle = dbg_cycle + 1;
    //     // Heartbeat: visible every cycle, confirms clk is toggling and module is live.
    //     $display("[%0t ns] RKG_CYCLE %0d | valid_in=%b valid_FS=%b sb_pipe=%06b valid_rk=%b valid_out=%b reset=%b",
    //              $time, dbg_cycle,
    //              valid_in, valid_FirstStage,
    //              valid_sb_pipe,
    //              valid_round_key, valid_out_r, reset);
    // end

    // ------------------------------------------------------------------------
    // Pipeline stage monitors — each gated by the correct valid for that depth.
    // BUG FIX: Wire widths must match shbus2shares output widths (d*count for each).
    // ------------------------------------------------------------------------
    wire [d*WORD-1:0] Key_RotWord_debug;
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_ROT (
        .shbus (Key_RotWord),
        .shares (Key_RotWord_debug)
    );

    // BUG: Was [d*WORD-1:0]; should be [d*KEY_L-1:0] to hold full 128-bit key
    wire [d*KEY_L-1:0] Key_FirstStage_debug;
    shbus2shares #(.d(d), .count(KEY_L)) U_DEBUG_FS (
        .shbus (Key_FirstStage),
        .shares (Key_FirstStage_debug)
    );

    wire [d*WORD-1:0] Key_SubBytes_debug;
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_SUBBYTES (
        .shbus (Key_SubBytes),
        .shares (Key_SubBytes_debug)
    );

    wire [d*WORD-1:0] temp_word_debug;
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_TEMP (
        .shbus (temp_word),
        .shares (temp_word_debug)
    );

    // BUG: Were 1-bit scalars; should be [d*WORD-1:0] vectors
    wire [d*WORD-1:0] new_W0_reg_debug, new_W1_debug, new_W2_debug, new_W3_debug;
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_W0 (
        .shbus (new_W0_reg),
        .shares (new_W0_reg_debug)
    );
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_W1 (
        .shbus (new_W1),
        .shares (new_W1_debug)
    );
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_W2 (
        .shbus (new_W2),
        .shares (new_W2_debug)
    );
    shbus2shares #(.d(d), .count(WORD)) U_DEBUG_W3 (
        .shbus (new_W3),
        .shares (new_W3_debug)
    );

    always @(posedge clk) begin

        // -- Stage 1 (depth 1): key registered, RotWord wire permutation -----
        // TRACE valid_in to diagnose key blanking
        // if (valid_in)
        //     $display("[%0t ns] RKG_valid_in=HIGH | key will be sampled (not blanked)", $time);
        // else if (valid_FirstStage)
        //     $display("[%0t ns] RKG_valid_in=LOW  | key WAS blanked to zero (check top-level: cipherkey_valid_in & in_fire)",
        //              $time);

        if (valid_FirstStage) begin
            $display("[%0t ns] ROUND KEY GEN [INPUT] : %h  (registered input, blanked to zero if invalid)",
                     $time, dbg_unmask128(Key_FirstStage_debug));
            $display("[%0t ns] ROUND KEY GEN [ROTATE-WORD] : %h  (W3 byte-rotated)",
                     $time, dbg_unmask32(Key_RotWord_debug));
            
        end

        // -- Stage 2 (depth 5): SubWord + RCON combinational outputs ---------
        // Key_SubBytes and temp_word are combinational from gen_sbox outputs.
        // valid_sb_pipe[4] is high at cycle 5 when those outputs are stable.
        // Displayed one cycle before subbytes_valid_out (which also accounts
        // for the U_W0_BARRIER register).
       
        if (subbytes_valid_out) begin
            $display("[%0t ns] ROUND KEY GEN [SUBWORD]    : %h  (SubWord output)",
                     $time, dbg_unmask32(Key_SubBytes_debug));
            $display("[%0t ns] ROUND KEY GEN [RCON]       : %h  (SubBytes XOR RCON)",
                     $time, dbg_unmask32(temp_word_debug));
        end

        // -- Stage 3 (depth 6): XOR chain registered outputs ----------------
        // new_W0_reg has exited U_W0_BARRIER.
        // new_W1/W2/W3 are combinational from new_W0_reg + Key_SecondStage_D6;
        // all are stable at the rising edge gated by valid_xor_chain.
        

        if (valid_xor_chain) begin
            $display("[%0t ns] ROUND KEY GEN [XORCHAIN-W0]     : %h  (W0_old XOR temp_word, barrier-reg)",
                     $time, dbg_unmask32(new_W0_reg_debug));
            $display("[%0t ns] ROUND KEY GEN [XORCHAIN-W1]     : %h  (W1_old XOR W0_new)",
                     $time, dbg_unmask32(new_W1_debug));
            $display("[%0t ns] ROUND KEY GEN [XORCHAIN-W2]     : %h  (W2_old XOR W1_new)",
                     $time, dbg_unmask32(new_W2_debug));
            $display("[%0t ns] ROUND KEY GEN [XORCHAIN-W3]     : %h  (W3_old XOR W2_new)",
                     $time, dbg_unmask32(new_W3_debug));
        end

    end

`endif

endmodule