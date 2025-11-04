`timescale 1ns/1ps
`include "channel_encryptor.v"
`include "channel_decryptor.v"

module tb_channel_encryptor_decryption;

  // ---- Parameters ----
  localparam IMG_W    = 128;
  localparam IMG_H    = 128;
  localparam NPIX     = IMG_W*IMG_H;
  localparam PIX_BITS = 8;
  localparam FP_W     = 24;
  localparam FP_Q     = 20;

  // ---- Clk/Reset/Key ----
  reg clk;
  reg rstn;
  reg [31:0] key;

  // ---- Encryptor I/O ----
  reg                  in_valid_e;
  reg  [PIX_BITS-1:0]  in_pix_e;
  wire                 out_valid_e;
  wire [PIX_BITS-1:0]  out_pix_e;
  wire                 done_e;

  // ---- Decryptor I/O ----
  reg                  in_valid_d;
  reg  [PIX_BITS-1:0]  in_pix_d;
  wire                 out_valid_d;
  wire [PIX_BITS-1:0]  out_pix_d;
  wire                 done_d;

  // ---- Memories ----
  reg [PIX_BITS-1:0] img_plain [0:NPIX-1];
  reg [PIX_BITS-1:0] img_enc   [0:NPIX-1];
  reg [PIX_BITS-1:0] img_dec   [0:NPIX-1];

  // ---- Loop vars / counters ----
  integer i;
  integer r;
  integer c;
  integer errs;

  // ---- Clock ----
  initial begin
    clk = 1'b0;
    forever #5 clk = ~clk;      // 100 MHz
  end

  // ---- Reset ----
  initial begin
    rstn = 1'b0;
    #50;
    rstn = 1'b1;
  end

  // ---- DUTs ----
  channel_encryptor #(
    .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
    .FP_W(FP_W), .FP_Q(FP_Q)
  ) ENC (
    .clk(clk), .rstn(rstn),
    .key(key),
    .in_valid(in_valid_e),
    .in_pix(in_pix_e),
    .out_valid(out_valid_e),
    .out_pix(out_pix_e),
    .done(done_e)
  );

  channel_decryptor #(
    .IMG_W(IMG_W), .IMG_H(IMG_H), .PIX_BITS(PIX_BITS),
    .FP_W(FP_W), .FP_Q(FP_Q)
  ) DEC (
    .clk(clk), .rstn(rstn),
    .key(key),
    .in_valid(in_valid_d),
    .in_pix(in_pix_d),
    .out_valid(out_valid_d),
    .out_pix(out_pix_d),
    .done(done_d)
  );

  // ---- Test sequence (single initial, no tasks) ----
  initial begin
    // Waveforms
    $dumpfile("tb_channel_encryptor_decryption.vcd");
    $dumpvars(0, tb_channel_encryptor_decryption);

    // Defaults
    key        = 32'hA5C3_9F1D;
    in_valid_e = 1'b0;
    in_pix_e   = {PIX_BITS{1'b0}};
    in_valid_d = 1'b0;
    in_pix_d   = {PIX_BITS{1'b0}};

    // Prepare a simple gradient image
    for (r = 0; r < IMG_H; r = r + 1) begin
      for (c = 0; c < IMG_W; c = c + 1) begin
        img_plain[r*IMG_W + c] = (r*16 + c*4) & 8'hFF;
      end
    end

    // Wait for reset release
    @(posedge rstn);
    repeat (5) @(posedge clk);

    // ================= ENCRYPT =================
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      in_valid_e <= 1'b1;
      in_pix_e   <= img_plain[i];
      i = i + 1;
    end
    @(posedge clk);
    in_valid_e <= 1'b0;

    // Collect ciphertext
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      if (out_valid_e) begin
        img_enc[i] = out_pix_e;
        i = i + 1;
      end
    end

    // ================= DECRYPT =================
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      in_valid_d <= 1'b1;
      in_pix_d   <= img_enc[i];
      i = i + 1;
    end
    @(posedge clk);
    in_valid_d <= 1'b0;

    // Collect decrypted plaintext
    i = 0;
    while (i < NPIX) begin
      @(posedge clk);
      if (out_valid_d) begin
        img_dec[i] = out_pix_d;
        i = i + 1;
      end
    end

    

    // ================= COMPARE =================
    errs = 0;
    for (i = 0; i < NPIX; i = i + 1) begin
      if (img_dec[i] !== img_plain[i]) begin
        $display("MISCOMPARE idx=%0d enc=%0d plain=%0d", i, img_enc[i], img_plain[i]);
        $display("MISCOMPARE idx=%0d dec=%0d plain=%0d", i, img_dec[i], img_plain[i]);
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

endmodule
