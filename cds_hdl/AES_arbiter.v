module AES_arbiter
(
    input clk,
    input rst,

    //// Seed interface
    input  in_seed_valid,
    output in_seed_ready,

    //// Key interface
    input  in_key_valid,
    output in_key_ready,

    //// Data interface
    input  in_data_valid,
    output in_data_ready,

    //// Internal status signals
    input  KSU_in_ready,
    input  aes_in_ready,

    input  prng_busy,
    input  KSU_busy,
    input  aes_busy,

    input  prng_seeded,
    input  KSU_last_key_computation_required,

    //// Control outputs
    output prng_start_reseed,
    output KSU_start_fetch_procedure,
    output aes_valid_in,
    output KSU_valid_in
);

// ============================================================
// Priority (highest → lowest):
//   1. PRNG reseeding  (seed)
//   2. Key loading     (key)
//   3. Encryption      (data)
// ============================================================

// ------------------------------------------------------------
// 1. PRNG RESEED — highest priority
//    Blocked only when KSU or AES is busy (can't disturb them)
// ------------------------------------------------------------
wire lock_seed_stream = (KSU_busy | aes_busy);

assign prng_start_reseed = in_seed_valid & ~lock_seed_stream;

// in_seed_ready pulses on the rising edge of prng_busy
// (i.e. the cycle the PRNG actually accepts the seed)
reg prev_prng_busy;
always @(posedge clk) begin
    if (rst)
        prev_prng_busy <= 1'b0;
    else
        prev_prng_busy <= prng_busy;
end

assign in_seed_ready = ~prev_prng_busy & prng_busy & ~lock_seed_stream;

// ------------------------------------------------------------
// 2. KEY LOADING — second priority
//    Blocked when PRNG is busy/reseeding or AES is encrypting,
//    or when the PRNG has never been seeded yet.
// ------------------------------------------------------------
wire lock_key_stream = (prng_busy | aes_busy | prng_start_reseed | ~prng_seeded);

assign KSU_start_fetch_procedure = in_key_valid & ~lock_key_stream;
assign KSU_valid_in               = in_key_valid & ~lock_key_stream;
assign in_key_ready               = KSU_in_ready & ~lock_key_stream;

// ------------------------------------------------------------
// 3. ENCRYPTION — lowest priority
//    Blocked when anything above it is active.
//    Special case: while KSU is computing the last round key,
//    feed aes_valid_in so the AES core can start immediately.
// ------------------------------------------------------------
wire lock_data_stream = (KSU_busy | prng_busy | prng_start_reseed
                        | KSU_start_fetch_procedure | ~prng_seeded);

// aes_valid_in is asserted in two situations:
//   (a) KSU is finishing its last key computation — kick off AES
//       so it starts the moment the key is ready.
//   (b) Normal operation: no locks active and caller has valid data.
assign aes_valid_in  = KSU_busy ? (prng_seeded & KSU_last_key_computation_required)
                                 : (in_data_valid & ~lock_data_stream);



assign in_data_ready = aes_in_ready & ~lock_data_stream;

endmodule