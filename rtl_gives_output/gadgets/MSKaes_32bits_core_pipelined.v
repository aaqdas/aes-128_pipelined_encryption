// SPDX-FileCopyrightText: SIMPLE-Crypto Contributors <info@simple-crypto.dev>
// SPDX-License-Identifier: CERN-OHL-S-2.0
//
// Spatially pipelined AES-128 core with word-pipelined datapaths
//
// Key improvements over per-stage-phase version:
// -------------------------------------------------------
// - Key and state datapaths are now truly pipelined
// - Each round accepts one 32-bit word per cycle (4 cycles per block)
// - Full 128-bit state/key distributed across 4 pipeline stages
// - Per-stage phase counters track word position (0-3)
// - Masking maintained throughout (MSK-style)
//
// Pipeline flow:
// - Stage 0: Load new block (4 words over 4 cycles)
// - Stages 1-10: Process through AES rounds
// - Each stage: 4 cycles to process one block
// - Throughput: 1 block every 4 cycles after warm-up
//
// ============================================================================

`ifndef NSHARES
`define NSHARES 2
`endif
`ifndef AES128_NR
`define AES128_NR 10
`endif


module MSKaes_32bits_core_pipelined
#(
    parameter d  = `NSHARES
)
(
    clk,
    rst,

    valid_in,
    in_ready,
    out_valid,
    out_ready,

    sh_data_in,
    sh_key,
    sh_data_out,

    rnd_bus0_all,
    rnd_bus1_all,
    rnd_bus2_all,
    rnd_bus3_all,
    in_ready_rnd
);

`include "canright_aes_sbox_dual.vh"

// --------------------------------------------------------------------------
// Port directions and types
// --------------------------------------------------------------------------


input  clk;

input  rst;


input  valid_in;

output in_ready;

output out_valid;

input  out_ready;


input  [128*d-1:0] sh_data_in;


input  [128*d-1:0] sh_key;


output [128*d-1:0] sh_data_out;


input  [`AES128_NR*4*rnd_bus0-1:0] rnd_bus0_all;

input  [`AES128_NR*4*rnd_bus1-1:0] rnd_bus1_all;

input  [`AES128_NR*4*rnd_bus2-1:0] rnd_bus2_all;

input  [`AES128_NR*4*rnd_bus3-1:0] rnd_bus3_all;


output in_ready_rnd;

// --------------------------------------------------------------------------
// MATCHI formal-verification helpers
// --------------------------------------------------------------------------

`ifdef MATCHI
    wire matchi_input_active  = valid_in;
    wire matchi_output_active = out_valid;
    wire matchi_rnd_active    = 1'b1;
`endif

// ==========================================================================
// Constant-zero sharings
// ==========================================================================

wire [128*d-1:0] zeros128;
MSKcst #(.d(d), .count(128))
u_zeros128 (.cst(128'b0), .out(zeros128));

wire [32*d-1:0] zeros32;
MSKcst #(.d(d), .count(32))
u_zeros32 (.cst(32'b0), .out(zeros32));

// ==========================================================================
// Warm-up sequencer (Rcon seeding) — unchanged
// ==========================================================================

localparam WARMUP_LEN = 2 * (`AES128_NR - 1);  // 18 for AES-128

reg [4:0] warmup_ctr;
wire global_init_done = (warmup_ctr == WARMUP_LEN[4:0]);

always @(posedge clk) begin
    if (rst) begin
        warmup_ctr <= 5'd0;
    end else if (!global_init_done) begin
        warmup_ctr <= warmup_ctr + 5'd1;
    end
end

// ==========================================================================
// Global stage_valid shift register
// ==========================================================================

reg  [`AES128_NR-1:0] stage_valid;

// ==========================================================================
// Input acceptance
// ==========================================================================
// Accept when:
//   1. Warm-up is done
//   2. Stage 0 is idle (not processing a block)
//   3. Not in reset

wire can_accept_input = (~rst) & global_init_done & (~stage_valid[0]);
assign in_ready       = can_accept_input;
wire   input_accepted = valid_in & in_ready;

// ==========================================================================
// Word Phase Counters (per stage)
// ==========================================================================
// word_phase[r][1:0] tracks which word (0-3) is being processed in stage r
// Cycles through 0 -> 1 -> 2 -> 3 -> 0 when enabled

reg [1:0] word_phase_r [`AES128_NR-1:0];

// ==========================================================================
// Stage I/O arrays (declared outside generate for output assembly)
// ==========================================================================

wire [32*d-1:0] stage_state_word_out [`AES128_NR-1:0];
wire [32*d-1:0] stage_key_word_out [`AES128_NR-1:0];
wire [32*d-1:0] stage_key_word_to_sb [`AES128_NR-1:0];
wire [32*d-1:0] stage_state_word_to_sb [`AES128_NR-1:0];

// ==========================================================================
// Per-Round Stage Blocks
// ==========================================================================

genvar r, s;
generate
for (r = 0; r < `AES128_NR; r = r + 1) begin : round_stage

    // -----------------------------------------------------------------------
    // A. Stage enable and word phase management
    // -----------------------------------------------------------------------
    
    wire stage_active_r;
    wire stage_enable_r;
    wire word_phase_last;  // True when processing last word (phase 3)
    
    if (r == 0) begin : act_r0
        assign stage_active_r = stage_valid[0] | input_accepted;
    end else begin : act_rn
        assign stage_active_r = stage_valid[r];
    end
    
    if (r == `AES128_NR - 1) begin : en_last
        // Last stage: gate with out_ready for back-pressure
        assign stage_enable_r = (~rst) & global_init_done & stage_active_r & out_ready;
    end else begin : en_other
        assign stage_enable_r = (~rst) & global_init_done & stage_active_r;
    end
    
    assign word_phase_last = (word_phase_r[r] == 2'b11) & stage_enable_r;
    
    // Word phase counter
    always @(posedge clk) begin
        if (rst) begin
            word_phase_r[r] <= 2'b00;
        end else if (stage_enable_r) begin
            word_phase_r[r] <= word_phase_r[r] + 2'b01;
        end else if (!stage_active_r) begin
            word_phase_r[r] <= 2'b00;
        end
    end
    
    // -----------------------------------------------------------------------
    // B. stage_valid management
    // -----------------------------------------------------------------------
    // Set when previous stage completes (word_phase_last)
    // Clear when this stage completes
    
    if (r == 0) begin : sv_r0
        always @(posedge clk) begin
            if (rst) begin
                stage_valid[0] <= 1'b0;
            end else if (input_accepted) begin
                stage_valid[0] <= 1'b1;
            end else if (word_phase_last) begin
                stage_valid[0] <= 1'b0;
            end
        end
    end else begin : sv_rn
        always @(posedge clk) begin
            if (rst) begin
                stage_valid[r] <= 1'b0;
            end else if (word_phase_last & round_stage[r-1].word_phase_last) begin
                stage_valid[r] <= 1'b1;
            end else if (word_phase_last) begin
                stage_valid[r] <= 1'b0;
            end
        end
    end
    
    // -----------------------------------------------------------------------
    // C. Inter-stage pipeline registers for state and key words
    // -----------------------------------------------------------------------
    
    reg [32*d-1:0] state_word_pipe_reg;
    reg [32*d-1:0] key_word_pipe_reg;
    
    wire [32*d-1:0] state_word_in_r;
    wire [32*d-1:0] key_word_in_r;
    
    if (r == 0) begin : pipe_regs_r0
        // For stage 0, mux external input based on word_phase
        wire [32*d-1:0] input_word_candidates [3:0];
        wire [32*d-1:0] key_word_candidates [3:0];
        
        assign input_word_candidates[0] = sh_data_in[32*d*0 +: 32*d];
        assign input_word_candidates[1] = sh_data_in[32*d*1 +: 32*d];
        assign input_word_candidates[2] = sh_data_in[32*d*2 +: 32*d];
        assign input_word_candidates[3] = sh_data_in[32*d*3 +: 32*d];
        
        assign key_word_candidates[0] = sh_key[32*d*0 +: 32*d];
        assign key_word_candidates[1] = sh_key[32*d*1 +: 32*d];
        assign key_word_candidates[2] = sh_key[32*d*2 +: 32*d];
        assign key_word_candidates[3] = sh_key[32*d*3 +: 32*d];
        
        // 4-to-1 mux for data word
        wire [32*d-1:0] data_mux_01, data_mux_23;
        MSKmux #(.d(d), .count(32))
        u_data_mux_01 (.sel(word_phase_r[0][0]), .in_true(input_word_candidates[1]), 
                       .in_false(input_word_candidates[0]), .out(data_mux_01));
        MSKmux #(.d(d), .count(32))
        u_data_mux_23 (.sel(word_phase_r[0][0]), .in_true(input_word_candidates[3]), 
                       .in_false(input_word_candidates[2]), .out(data_mux_23));
        MSKmux #(.d(d), .count(32))
        u_data_mux_hi (.sel(word_phase_r[0][1]), .in_true(data_mux_23), 
                       .in_false(data_mux_01), .out(state_word_pipe_reg));
        
        // 4-to-1 mux for key word
        wire [32*d-1:0] key_mux_01, key_mux_23;
        MSKmux #(.d(d), .count(32))
        u_key_mux_01 (.sel(word_phase_r[0][0]), .in_true(key_word_candidates[1]), 
                      .in_false(key_word_candidates[0]), .out(key_mux_01));
        MSKmux #(.d(d), .count(32))
        u_key_mux_23 (.sel(word_phase_r[0][0]), .in_true(key_word_candidates[3]), 
                      .in_false(key_word_candidates[2]), .out(key_mux_23));
        MSKmux #(.d(d), .count(32))
        u_key_mux_hi (.sel(word_phase_r[0][1]), .in_true(key_mux_23), 
                      .in_false(key_mux_01), .out(key_word_pipe_reg));
        
        assign state_word_in_r = state_word_pipe_reg;
        assign key_word_in_r = key_word_pipe_reg;
        
    end else begin : pipe_regs_rn
        // For stages r >= 1, latch from previous stage on its word_phase_last
        always @(posedge clk) begin
            if (round_stage[r-1].word_phase_last) begin
                state_word_pipe_reg <= stage_state_word_out[r-1];
                key_word_pipe_reg   <= stage_key_word_out[r-1];
            end
        end
        
        assign state_word_in_r = state_word_pipe_reg;
        assign key_word_in_r = key_word_pipe_reg;
    end
    
    // -----------------------------------------------------------------------
    // D. Rcon control for key schedule
    // -----------------------------------------------------------------------
    
    wire rcon_rst_r;
    wire rcon_update_r;
    
    if (r == 0) begin : rcon_ctl_0
        assign rcon_rst_r    = rst;
        assign rcon_update_r = word_phase_last;
    end else begin : rcon_ctl_n
        wire in_warmup_reset = (!global_init_done) & (warmup_ctr < r[4:0]);
        assign rcon_rst_r = rst | in_warmup_reset;
        wire [5:0] warmup_limit = 2 * r;
        wire wu_pulse = (!global_init_done) & (warmup_ctr < warmup_limit[4:0]);
        assign rcon_update_r = wu_pulse | word_phase_last;
    end
    
    // -----------------------------------------------------------------------
    // E. S-box cluster for 4 bytes
    // -----------------------------------------------------------------------
    
    wire [8*d-1:0] bytes_to_SB [3:0];
    wire [8*d-1:0] bytes_from_SB [3:0];
    wire [32*d-1:0] sh_4bytes_from_SB_w;
    
    for (s = 0; s < 4; s = s + 1) begin : sbox_inst
        localparam OFF0 = (r*4 + s) * rnd_bus0;
        localparam OFF1 = (r*4 + s) * rnd_bus1;
        localparam OFF2 = (r*4 + s) * rnd_bus2;
        localparam OFF3 = (r*4 + s) * rnd_bus3;
        
        gen_sbox #(.d(d))
        u_sbox (
            .clk(clk),
            .rst(rst),
            .enable(stage_enable_r),
            .sh_in(bytes_to_SB[s]),
            .sh_out(bytes_from_SB[s]),
            .rnd_bus0(rnd_bus0_all[OFF0 +: rnd_bus0]),
            .rnd_bus1(rnd_bus1_all[OFF1 +: rnd_bus1]),
            .rnd_bus2(rnd_bus2_all[OFF2 +: rnd_bus2]),
            .rnd_bus3(rnd_bus3_all[OFF3 +: rnd_bus3])
        );
    end
    
    assign sh_4bytes_from_SB_w[0      +: 8*d] = bytes_from_SB[0];
    assign sh_4bytes_from_SB_w[8*d    +: 8*d] = bytes_from_SB[1];
    assign sh_4bytes_from_SB_w[16*d   +: 8*d] = bytes_from_SB[2];
    assign sh_4bytes_from_SB_w[24*d   +: 8*d] = bytes_from_SB[3];
    
    // -----------------------------------------------------------------------
    // F. Pipelined Key Datapath
    // -----------------------------------------------------------------------
    
    wire [32*d-1:0] kh_to_AK;
    
    MSKaes_32bits_key_datapath_pipelined #(.d(d))
    u_key_pipelined (
        .clk(clk),
        .rst(rcon_rst_r),
        .enable(stage_enable_r),
        .init(input_accepted & (r == 0)),
        .word_phase(word_phase_r[r]),
        .add_from_sb(word_phase_r[r] == 2'b00),  // Add S-box output on phase 0
        .rcon_update(rcon_update_r),
        .rcon_inverse(1'b0),
        .sh_key_word_in(key_word_in_r),
        .sh_4bytes_from_SB(sh_4bytes_from_SB_w),
        .sh_4bytes_to_rot_SB(stage_key_word_to_sb[r]),
        .sh_4bytes_to_AK(kh_to_AK),
        .rnd_rcon(1'b0)
    );
    
    assign stage_key_word_out[r] = kh_to_AK;
    
    // -----------------------------------------------------------------------
    // G. Pipelined State Datapath
    // -----------------------------------------------------------------------
    
    MSKaes_32bits_state_datapath_pipelined #(.d(d))
    u_state_pipelined (
        .clk(clk),
        .rst(rst),
        .enable(stage_enable_r),
        .init(input_accepted & (r == 0)),
        .word_phase(word_phase_r[r]),
        .last_round(r == `AES128_NR - 1),
        .sh_state_word_in(state_word_in_r),
        .sh_4bytes_from_SB(sh_4bytes_from_SB_w),
        .sh_4bytes_from_key(kh_to_AK),
        .sh_4bytes_to_SB(stage_state_word_to_sb[r]),
        .sh_state_word_out(stage_state_word_out[r])
    );
    
    // -----------------------------------------------------------------------
    // H. Mux to select between state and key S-box input
    // -----------------------------------------------------------------------
    
    wire feed_sb_key = (word_phase_r[r] == 2'b00);  // Key uses S-box on phase 0
    wire [32*d-1:0] sb_input_selected;
    
    MSKmux #(.d(d), .count(32))
    u_mux_sb_sel (
        .sel(feed_sb_key),
        .in_true(stage_key_word_to_sb[r]),
        .in_false(stage_state_word_to_sb[r]),
        .out(sb_input_selected)
    );
    
    // Gate with stage enable
    wire [32*d-1:0] sb_input_gated;
    MSKmux #(.d(d), .count(32))
    u_mux_sb_gate (
        .sel(stage_enable_r),
        .in_true(sb_input_selected),
        .in_false(zeros32),
        .out(sb_input_gated)
    );
    
    assign bytes_to_SB[0] = sb_input_gated[0      +: 8*d];
    assign bytes_to_SB[1] = sb_input_gated[8*d    +: 8*d];
    assign bytes_to_SB[2] = sb_input_gated[16*d   +: 8*d];
    assign bytes_to_SB[3] = sb_input_gated[24*d   +: 8*d];

end // round_stage
endgenerate

// ==========================================================================
// in_ready_rnd — OR of all stage enable signals
// ==========================================================================

reg in_ready_rnd_r;
always @(posedge clk) begin
    integer k;
    in_ready_rnd_r = 1'b0;
    for (k = 0; k < `AES128_NR; k = k + 1)
        in_ready_rnd_r = in_ready_rnd_r | round_stage[k].stage_enable_r;
end
assign in_ready_rnd = in_ready_rnd_r;

// ==========================================================================
// Output Assembly
// ==========================================================================
// The final stage outputs one word per cycle.
// We accumulate 4 words and output the full 128-bit ciphertext.

// Compute final stage enable signal
wire final_stage_enable = (~rst) & global_init_done & stage_valid[`AES128_NR-1] & out_ready;
wire final_stage_word_phase_last = (word_phase_r[`AES128_NR-1] == 2'b11) & final_stage_enable;

reg [32*d-1:0] output_buffer [3:0];

// Store each output word as it arrives from final stage
always @(posedge clk) begin
    if (rst) begin
        output_buffer[0] <= {(32*d){1'b0}};
        output_buffer[1] <= {(32*d){1'b0}};
        output_buffer[2] <= {(32*d){1'b0}};
        output_buffer[3] <= {(32*d){1'b0}};
    end else if (final_stage_enable) begin
        case (word_phase_r[`AES128_NR-1])
            2'b00: output_buffer[0] <= stage_state_word_out[`AES128_NR-1];
            2'b01: output_buffer[1] <= stage_state_word_out[`AES128_NR-1];
            2'b10: output_buffer[2] <= stage_state_word_out[`AES128_NR-1];
            2'b11: output_buffer[3] <= stage_state_word_out[`AES128_NR-1];
        endcase
    end
end

assign out_valid = final_stage_word_phase_last;

// Assemble 128-bit output from 4 buffered words
wire [128*d-1:0] output_assembled;
assign output_assembled = {output_buffer[3], output_buffer[2], 
                           output_buffer[1], output_buffer[0]};

MSKmux #(.d(d), .count(128))
u_mux_out (
    .sel(out_valid),
    .in_true(output_assembled),
    .in_false(zeros128),
    .out(sh_data_out)
);

endmodule
