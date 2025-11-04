// ============================================================
// Chaotic RGB Image Encryptor (Parallel 3-Channel)
// ------------------------------------------------------------
// • Instantiates 3 independent channel_encryptor blocks:
//     - u_enc_r : Red   (key[1:0] forced to 2'b00)
//     - u_enc_g : Green (key[1:0] forced to 2'b01)
//     - u_enc_b : Blue  (key[1:0] forced to 2'b10)
// • All three channels run concurrently.
// • out_valid is asserted only when ALL three channel outputs
//   are valid in the same cycle (aligned frame flow).
// ============================================================
`timescale 1ns/1ps
`include "channel_decryptor.v"

module chaotic_rgb_decryptor_top #(
    parameter IMG_W     = 128,
    parameter IMG_H     = 128,
    parameter PIX_BITS  = 8,
    parameter FP_W      = 24,   // fixed-point width (signed)
    parameter FP_Q      = 20    // fractional bits (Q-format)
)(
    input  wire                clk,
    input  wire                rstn,

    // 32-bit key (upper 30 bits shared; low 2 bits forced per channel)
    input  wire [31:0]         key,

    // Streaming RGB inputs (one pixel per channel per cycle when in_valid=1)
    input  wire                in_valid,
    input  wire [PIX_BITS-1:0] in_red,
    input  wire [PIX_BITS-1:0] in_grn,
    input  wire [PIX_BITS-1:0] in_blu,

    // Encrypted RGB outputs
    output wire                out_valid,   // high when R,G,B outputs are all valid
    output wire [PIX_BITS-1:0] out_red,
    output wire [PIX_BITS-1:0] out_grn,
    output wire [PIX_BITS-1:0] out_blu
);

    // ----------------------------------------------------------------
    // Force different seed set per channel by overriding key[1:0]
    // (S1 for Red, S2 for Green, S3 for Blue). You can change the
    // mapping if you prefer a different permutation.
    // ----------------------------------------------------------------
    wire [31:0] key_r = { key[31:2], 2'b00 };
    wire [31:0] key_g = { key[31:2], 2'b01 };
    wire [31:0] key_b = { key[31:2], 2'b10 };

    // ----------------------------------------------------------------
    // Red channel encryptor
    // ----------------------------------------------------------------
    wire               r_in_ready;
    wire               r_out_valid;
    wire [PIX_BITS-1:0] r_out_pix;
    wire               r_done;

    channel_decryptor #(
        .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
        .FP_W(FP_W), .FP_Q(FP_Q)
    ) u_dec_r (
        .clk(clk),
        .rstn(rstn),
        .key(key_r),
        .in_valid(in_valid),
        .in_pix(in_red),
        .in_ready(r_in_ready),
        .out_valid(r_out_valid),
        .out_pix(r_out_pix),
        .done(r_done)
    );

    // ----------------------------------------------------------------
    // Green channel encryptor
    // ----------------------------------------------------------------
    wire               g_in_ready;
    wire               g_out_valid;
    wire [PIX_BITS-1:0] g_out_pix;
    wire               g_done;

    channel_decryptor #(
        .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
        .FP_W(FP_W), .FP_Q(FP_Q)
    ) u_dec_g (
        .clk(clk),
        .rstn(rstn),
        .key(key_g),
        .in_valid(in_valid),
        .in_pix(in_grn),
        .in_ready(g_in_ready),
        .out_valid(g_out_valid),
        .out_pix(g_out_pix),
        .done(g_done)
    );

    // ----------------------------------------------------------------
    // Blue channel encryptor
    // ----------------------------------------------------------------
    wire               b_in_ready;
    wire               b_out_valid;
    wire [PIX_BITS-1:0] b_out_pix;
    wire               b_done;

    channel_decryptor #(
        .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
        .FP_W(FP_W), .FP_Q(FP_Q)
    ) u_dec_b (
        .clk(clk),
        .rstn(rstn),
        .key(key_b),
        .in_valid(in_valid),
        .in_pix(in_blu),
        .in_ready(b_in_ready),
        .out_valid(b_out_valid),
        .out_pix(b_out_pix),
        .done(b_done)
    );

    // ----------------------------------------------------------------
    // Output aggregation
    // ----------------------------------------------------------------
    // We assert out_valid only when all three channels have a valid
    // output in the same cycle (keeps the triplet aligned).
    assign out_valid = r_out_valid & g_out_valid & b_out_valid;

    // Pass through the channel outputs
    assign out_red = r_out_pix;
    assign out_grn = g_out_pix;
    assign out_blu = b_out_pix;

    // NOTE:
    // - If your upstream source supports back-pressure, you might also
    //   want to expose an 'in_ready' port that ANDs r_in_ready &
    //   g_in_ready & b_in_ready to ensure all channels collect in lockstep.
    // - The current top doesn't expose in_ready; it assumes the source
    //   can stream continuously (as in your original time-mux design).

endmodule
