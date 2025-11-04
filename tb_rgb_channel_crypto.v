`timescale 1ns/1ps
`include "chaotic_rgb_encryptor_top.v"
`include "chaotic_rgb_decryptor_top.v"
module tb_rgb_crypto;

  // -----------------------------------------------------------------
  // Parameters (use small image for quick simulation)
  // -----------------------------------------------------------------
  parameter IMG_W    = 128;
  parameter IMG_H    = 128;
  parameter PIX_BITS = 8;
  parameter FP_W     = 24;
  parameter FP_Q     = 20;
  localparam NPIX     = IMG_W*IMG_H;

  // -----------------------------------------------------------------
  // DUT signals
  // -----------------------------------------------------------------
  reg                   clk;
  reg                   rstn;
  reg  [31:0]           key;
  reg                   in_valid_e, in_valid_d;
  reg  [PIX_BITS-1:0]   in_red_e, in_red_d;
  reg  [PIX_BITS-1:0]   in_grn_e, in_grn_d;
  reg  [PIX_BITS-1:0]   in_blu_e, in_blu_d;
  wire                  out_valid_d, out_valid_e;
  wire [PIX_BITS-1:0]   out_red_e, out_red_d;
  wire [PIX_BITS-1:0]   out_grn_e, out_grn_d;
  wire [PIX_BITS-1:0]   out_blu_e, out_blu_d;

    // ---- Memories ----
  reg [PIX_BITS-1:0] img_plain_R [0:NPIX-1];
  reg [PIX_BITS-1:0] img_enc_R   [0:NPIX-1];
  reg [PIX_BITS-1:0] img_dec_R   [0:NPIX-1];

  reg [PIX_BITS-1:0] img_plain_G [0:NPIX-1];
  reg [PIX_BITS-1:0] img_enc_G   [0:NPIX-1];
  reg [PIX_BITS-1:0] img_dec_G   [0:NPIX-1];

  reg [PIX_BITS-1:0] img_plain_B [0:NPIX-1];
  reg [PIX_BITS-1:0] img_enc_B   [0:NPIX-1];
  reg [PIX_BITS-1:0] img_dec_B   [0:NPIX-1];

  // -----------------------------------------------------------------
  // Instantiate the DUT
  // -----------------------------------------------------------------
  chaotic_rgb_encryptor_top #(
    .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
    .FP_W(FP_W), .FP_Q(FP_Q)
  ) enc (
    .clk(clk),
    .rstn(rstn),
    .key(key),
    .in_valid(in_valid_e),
    .in_red(in_red_e),
    .in_grn(in_grn_e),
    .in_blu(in_blu_e),
    .out_valid(out_valid_e),
    .out_red(out_red_e),
    .out_grn(out_grn_e),
    .out_blu(out_blu_e)
  );

  chaotic_rgb_decryptor_top #(
    .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
    .FP_W(FP_W), .FP_Q(FP_Q)
  ) dec (
    .clk(clk),
    .rstn(rstn),
    .key(key),
    .in_valid(in_valid_d),
    .in_red(in_red_d),
    .in_grn(in_grn_d),
    .in_blu(in_blu_d),
    .out_valid(out_valid_d),
    .out_red(out_red_d),
    .out_grn(out_grn_d),
    .out_blu(out_blu_d)
  );

  // -----------------------------------------------------------------
  // Clock generation
  // -----------------------------------------------------------------
  initial begin
    clk = 1'b0;
    forever #5 clk = ~clk;   // 100 MHz clock
  end

  // -----------------------------------------------------------------
  // Stimulus
  // -----------------------------------------------------------------
  integer i;
  integer errs;
  initial begin
    // Prepare a simple gradient image
    for (i = 0; i < NPIX; i = i + 1) begin
      img_plain_R[i] = i + 8'd10;
      img_plain_G[i] = i + 8'd20;
      img_plain_B[i] = i + 8'd30;
    end

    // initialize signals
    rstn     = 1'b0;
    key      = 32'hCAFEBABE;   // arbitrary 32-bit key
    in_valid_e = 1'b0;
    in_valid_d = 1'b0;

    in_red_e   = 8'd0;
    in_grn_e   = 8'd0;
    in_blu_e   = 8'd0;

    in_red_d   = 8'd0;
    in_grn_d   = 8'd0;
    in_blu_d   = 8'd0;

    // release reset
    #20 rstn = 1'b1;

    // feed some RGB pixel data
    #10;
    in_valid_e = 1'b1;
    i=0;
    while (i < NPIX) begin
      @(posedge clk);
      in_red_e = img_plain_R[i];   // simple increasing pattern
      in_grn_e = img_plain_G[i];
      in_blu_e = img_plain_B[i];
      i=i+1;
    end
    @(posedge clk);
    in_valid_e = 1'b0;

    // Collect ciphertext
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      if (out_valid_e) begin
        img_enc_R[i] = out_red_e;
        img_enc_G[i] = out_grn_e;
        img_enc_B[i] = out_blu_e;
        i = i + 1;
      end
    end

    // wait for encryption outputs
    #2000;

    // ================= DECRYPT =================
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      in_valid_d <= 1'b1;
      in_red_d   <= img_enc_R[i];
      in_grn_d   <= img_enc_G[i];
      in_blu_d   <= img_enc_B[i];
      i = i + 1;
    end
    @(posedge clk);
    in_valid_d <= 1'b0;

    // Collect decrypted plaintext
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      if (out_valid_d) begin
        img_dec_R[i] = out_red_d;
        img_dec_G[i] = out_grn_d;
        img_dec_B[i] = out_blu_d;
        i = i + 1;
      end
    end

    // ================= COMPARE =================
    errs = 0;
    for (i = 0; i < NPIX; i = i + 1) begin
      if (img_dec_R[i] !== img_plain_R[i]) begin
        $display("MISCOMPARE idx=%0d dec=%0d plain=%0d", i, img_dec_R[i], img_plain_R[i]);
        errs = errs + 1;
      end
      if (img_dec_G[i] !== img_plain_G[i]) begin
        $display("MISCOMPARE idx=%0d dec=%0d plain=%0d", i, img_dec_G[i], img_plain_G[i]);
        errs = errs + 1;
      end
      if (img_dec_B[i] !== img_plain_B[i]) begin
        $display("MISCOMPARE idx=%0d dec=%0d plain=%0d", i, img_dec_B[i], img_plain_B[i]);
        errs = errs + 1;
      end
    end

    if (errs == 0)
      $display("PASS: %0d pixels match.", NPIX);
    else
      $display("FAIL: %0d mismatches.", errs);

    #50;
    $finish;
  end

  // -----------------------------------------------------------------
  // Display decrypted output
  // -----------------------------------------------------------------
  // always @(posedge clk) begin
  //   if (out_valid_d) begin
  //     $display("Time=%0t ns  Decrypted: R=%0d G=%0d B=%0d",
  //               $time, out_red_d, out_grn_d, out_blu_d);
  //   end
  // end

  // -----------------------------------------------------------------
  // Waveform dump
  // -----------------------------------------------------------------
  initial begin
    $dumpfile("tb_rgb_crypto.vcd");
    $dumpvars(0, tb_rgb_crypto);
  end

endmodule
