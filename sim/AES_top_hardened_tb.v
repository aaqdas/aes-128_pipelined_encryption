`timescale 1 ns/1 ps

module AES_top_hardened_tb;

localparam DATA_W    = 128;
localparam KEY_L     = 128;
localparam NO_ROUNDS = 10;
localparam d         = 2;

localparam [127:0] FIPS_KEY = 128'h000102030405060708090a0b0c0d0e0f;
localparam [127:0] FIPS_PT  = 128'h00112233445566778899aabbccddeeff;
localparam [127:0] FIPS_CT  = 128'h69c4e0d86a7b0430d8cdb78070b4c55a;

localparam [127:0] KEY_MASK = 128'h3c2f1e0d5a69788796a5b4c3d2e1f001;
localparam [127:0] PT_MASK  = 128'h55aa55aa33cc33cc0f0ff0f0a5a55a5a;

reg clk;
reg reset;
reg [79:0] prng_seed;
reg prng_valid_in;
wire prng_ready_out;

reg  [31:0] key_in;
reg  key_in_valid;
reg  [d*DATA_W-1:0] plain_text;
reg  plain_text_valid_in;
wire plain_text_ready_out;
wire [d*DATA_W-1:0] cipher_text;
wire cipher_text_valid_out;
reg  cipher_text_ready_in;
wire key_in_ready;
wire key_loaded;

integer cycle_count;
integer timeout_ctr;
integer errors;

reg [127:0] pt_share0;
reg [127:0] pt_share1;

reg [127:0] ct_share0;
reg [127:0] ct_share1;
reg [127:0] ct_reconstructed;
reg [127:0] key_word;
reg [127:0] key_share0_local;
reg [127:0] key_share1_local;

parameter Clk2Q = 2;
parameter No_Patterns = 284;

reg [127:0] data_input_vectors [0:No_Patterns-1];
reg [127:0] cipherkey_input_vectors [0:No_Patterns-1];
reg [127:0] output_vectors [0:No_Patterns-1];

integer input_time [0:No_Patterns-1];
integer output_time [0:No_Patterns-1];
integer latency_arr [0:No_Patterns-1];

integer loop_i;
integer loop_latency_sum;

reg leakage_check_enable;
reg [d*KEY_L-1:0] prev_key_bus;
wire [d*KEY_L-1:0] mon_key_bus;

function [2*128-1:0] shares_to_packed_128;
    input [127:0] s0;
    input [127:0] s1;
    integer i;
    begin
        for (i = 0; i < 128; i = i + 1) begin
            shares_to_packed_128[i]        = s0[i];
            shares_to_packed_128[128 + i]  = s1[i];
        end
    end
endfunction

task automatic send_key_word;
    input [31:0] word;
    begin
        key_in = word;
        key_in_valid = 1'b1;
        @(posedge clk);
        while (!key_in_ready) begin
            @(posedge clk);
        end
        @(posedge clk);
        key_in_valid = 1'b0;
    end
endtask

task automatic send_key_stream;
    input [127:0] share0;
    input [127:0] share1;
    begin
        send_key_word(share0[127:96]);
        send_key_word(share0[95:64]);
        send_key_word(share0[63:32]);
        send_key_word(share0[31:0]);
        send_key_word(share1[127:96]);
        send_key_word(share1[95:64]);
        send_key_word(share1[63:32]);
        send_key_word(share1[31:0]);
    end
endtask

assign mon_key_bus = dut.ksu_sh_key_out[0 +: d*KEY_L];

AES_Top_Hardened #(
    .DATA_W(DATA_W),
    .KEY_L(KEY_L),
    .NO_ROUNDS(NO_ROUNDS),
    .d(d)
) dut (
    .clk(clk),
    .reset(reset),
    .prng_seed(prng_seed),
    .prng_valid_in(prng_valid_in),
    .prng_ready_out(prng_ready_out),
    .key_in(key_in),
    .key_in_valid(key_in_valid),
    .key_in_ready(key_in_ready),
    .key_loaded(key_loaded),
    .plain_text(plain_text),
    .plain_text_valid_in(plain_text_valid_in),
    .plain_text_ready_out(plain_text_ready_out),
    .cipher_text(cipher_text),
    .cipher_text_valid_out(cipher_text_valid_out),
    .cipher_text_ready_in(cipher_text_ready_in)
);

always #5 clk = ~clk;

always @(posedge clk or negedge reset) begin
    if (reset) begin
        cycle_count <= 0;
    end else begin
        cycle_count <= cycle_count + 1;
    end
end

always @(posedge clk) begin
    if (reset && leakage_check_enable) begin
        if (!cipher_text_valid_out && (mon_key_bus !== prev_key_bus)) begin
            $display("[LEAKAGE-PRECHECK] ERROR at cycle %0d: secret-share key bus toggled while valid_out=0", cycle_count);
            errors = errors + 1;
        end
    end
    prev_key_bus <= mon_key_bus;
end

initial begin
    clk = 1'b0;
    reset = 1'b1;
    prng_seed = 80'h0123_4567_89ab_cdef_fedc;
    prng_valid_in = 1'b0;
    key_in = 32'h0000_0000;
    plain_text = {d*DATA_W{1'b0}};
    plain_text_valid_in = 1'b0;
    cipher_text_ready_in = 1'b1;
    errors = 0;
    leakage_check_enable = 1'b0;
    prev_key_bus = {d*KEY_L{1'b0}};

    // Reset sequence
    repeat (4) @(posedge clk);
    reset = 1'b0;

    // Seed PRNG before any AES activity
    @(posedge clk);
    prng_valid_in = 1'b1;
    @(posedge clk);
    prng_valid_in = 1'b0;

    timeout_ctr = 0;
    while (!prng_ready_out && timeout_ctr < 5000) begin
        @(posedge clk);
        timeout_ctr = timeout_ctr + 1;
    end
    if (!prng_ready_out) begin
        $display("[TB] ERROR: PRNG did not accept seed request.");
        $finish;
    end

    // Load test vectors from files (hex, one 128-bit value per line)
    $readmemh("topcipher_data_test_inputs.txt", data_input_vectors);
    $readmemh("topcipher_key_test_inputs.txt", cipherkey_input_vectors);
    $readmemh("topcipher_test_outputs.txt", output_vectors);

    // Run through patterns
    leakage_check_enable = 1'b1;
    loop_latency_sum = 0;

    @(posedge clk);

    for (loop_i = 0; loop_i < No_Patterns; loop_i = loop_i + 1) begin
        // load key and plaintext for this pattern
        $display("[TB] PT: %h \n, Key: %h", data_input_vectors[loop_i], cipherkey_input_vectors[loop_i]);
        key_word = cipherkey_input_vectors[loop_i];
        key_share0_local = key_word;
        key_share1_local = 128'h0;

        pt_share0 = PT_MASK;
        pt_share1 = data_input_vectors[loop_i] ^ pt_share0;

        // plain_text = shares_to_packed_128(pt_share0, pt_share1);
        plain_text = {pt_share1, pt_share0}; // Assuming the AES core expects shares in this order. Adjust if necessary.

        // Stream key as two shares: the real key followed by the zero share,
        // matching the functional testbench transaction pattern.
        send_key_stream(key_share0_local, key_share1_local);

        // Wait for key_loaded to be asserted by MSKkey_holder
        timeout_ctr = 0;
        while (!key_loaded && timeout_ctr < 1000) begin
            @(posedge clk);
            timeout_ctr = timeout_ctr + 1;
        end
        if (!key_loaded) begin
            $display("[TB] ERROR: Timed out waiting for key_loaded on pattern %0d.", loop_i);
            errors = errors + 1;
            $finish;
        end

        // Record input time and start encryption
        input_time[loop_i] = cycle_count;
        @(posedge clk);

        // Start encryption through plain_text valid handshake (one-cycle pulse)
        while (!plain_text_ready_out) begin
            @(posedge clk);
        end
        plain_text_valid_in = 1'b1;
        @(posedge clk);
        plain_text_valid_in = 1'b0;

        // Wait for cipher_text_valid_out
        timeout_ctr = 0;
        while (!cipher_text_valid_out && timeout_ctr < 10000) begin
            @(posedge clk);
            timeout_ctr = timeout_ctr + 1;
        end
        if (!cipher_text_valid_out) begin
            $display("[TB] ERROR: Timed out waiting for cipher_text_valid_out on pattern %0d.", loop_i);
            errors = errors + 1;
            $finish;
        end

        output_time[loop_i] = cycle_count;
        latency_arr[loop_i] = output_time[loop_i] - input_time[loop_i];
        loop_latency_sum = loop_latency_sum + latency_arr[loop_i];

        {ct_share1, ct_share0} = cipher_text;
        ct_reconstructed = ct_share0 ^ ct_share1;
        $display("[TB] share0: %h, share1: %h, Latency for pattern %0d: %0d cycles", ct_share0, ct_share1, loop_i, latency_arr[loop_i]);
        if (ct_reconstructed !== output_vectors[loop_i]) begin
            $display("[TB] MISMATCH at pattern %0d: got %h expected %h", loop_i, ct_reconstructed, output_vectors[loop_i]);
            errors = errors + 1;
        end

    end

    if (No_Patterns > 0) $display("Average Latency = %0d cycles", loop_latency_sum / No_Patterns);

    if (errors == 0) begin
        $display("[TB] PASS: all patterns matched.");
    end else begin
        $display("[TB] FAIL: %0d errors.", errors);
    end

    repeat (10) @(posedge clk);
    $finish;
end

endmodule
