// ============================================================================
// Channel Encryptor (Pure Verilog-2001)
// ----------------------------------------------------------------------------
// • Collects a full image frame into RAM.
// • Performs mirror-XOR bit shuffling (i <-> N-1-i).
// • XORs each pixel with a chaotic keystream byte for diffusion.
// ----------------------------------------------------------------------------

`timescale 1ns/1ps
`include "chaotic_mask_stream.v"
module channel_encryptor #(
    parameter IMG_W    = 128,  // Image width
    parameter IMG_H    = 128,  // Image height
    parameter PIX_BITS = 8,    // Bits per pixel (8-bit grayscale)
    parameter FP_W     = 24,   // Fixed-point word width (for chaotic core)
    parameter FP_Q     = 20    // Fractional bits for chaotic core (Q20)
)(
    input  wire                clk,        // Clock
    input  wire                rstn,       // Active-low reset
    input  wire [31:0]         key,        // 32-bit key for chaotic generator

    input  wire                in_valid,   // High when pixel input is valid
    input  wire [PIX_BITS-1:0] in_pix,     // Input pixel value
    output wire                in_ready,   // High only during collection phase

    output wire                out_valid,  // High when output pixel is valid
    output wire [PIX_BITS-1:0] out_pix,    // Encrypted output pixel

    output wire                done        // High when full frame encryption done
);

    // ------------------------------------------------------------------------
    // Derived constant
    // ------------------------------------------------------------------------
    localparam integer NPIX = IMG_W * IMG_H;  // Total pixels per frame

    // ------------------------------------------------------------------------
    // Memory for storing frame pixels
    // ------------------------------------------------------------------------
    reg [PIX_BITS-1:0] ram [0:NPIX-1];  // Simple on-chip buffer for one frame

    // ------------------------------------------------------------------------
    // FSM state encoding
    // ------------------------------------------------------------------------
    localparam S_IDLE    = 2'd0;  // Waiting state (reset/default)
    localparam S_COLLECT = 2'd1;  // Collect pixels into RAM
    localparam S_SHUFFLE = 2'd2;  // Mirror-XOR shuffle phase
    localparam S_EMIT    = 2'd3;  // Emit encrypted pixels

    reg [1:0] state;   // Present FSM state
    reg [1:0] nstate;  // Next FSM state

    // ------------------------------------------------------------------------
    // Indices and flags
    // ------------------------------------------------------------------------
    reg [31:0] wr_idx;     // Write index during collection
    reg [31:0] sh_idx;     // Index during shuffle phase
    reg [31:0] rd_idx;     // Read index during emission
    reg        collecting; // High while collecting pixels
    reg        shuffling;  // High while mirror-XOR is running
    reg        emitting;   // High while outputting ciphertext

    // ------------------------------------------------------------------------
    // Temporary registers used during mirror-XOR operation
    // ------------------------------------------------------------------------
    reg [31:0]         mirror_idx; // Complementary pixel index (N-1-i)
    reg [PIX_BITS-1:0] a_reg;      // Temp pixel A (current index)
    reg [PIX_BITS-1:0] b_reg;      // Temp pixel B (mirror index)

    // ------------------------------------------------------------------------
    // Chaotic keystream generator I/O
    // ------------------------------------------------------------------------
    wire        ks_valid;  // High when a new keystream byte is available
    wire [7:0]  ks_byte;   // Chaotic keystream byte output
    reg         ks_req;    // Request pulse to generate next byte

    // ------------------------------------------------------------------------
    // Output registers
    // ------------------------------------------------------------------------
    reg                  out_v_q;  // Registered output valid
    reg [PIX_BITS-1:0]   out_p_q;  // Registered output pixel (encrypted)

    // ------------------------------------------------------------------------
    // Output assignments
    // ------------------------------------------------------------------------
    assign in_ready  = collecting;                  // Accept pixels only in collect phase
    assign out_valid = out_v_q;                     // Output valid flag
    assign out_pix   = out_p_q;                     // Output pixel data
    assign done      = (state == S_EMIT) && (rd_idx == NPIX); // One-frame done flag

    // initial
    // $display("Encryption");
    // ------------------------------------------------------------------------
    // Instantiate chaotic keystream generator
    // ------------------------------------------------------------------------
    chaotic_mask_stream #(.FP_W(FP_W), .FP_Q(FP_Q)) U_KS (
        .clk(clk),
        .rstn(rstn),
        .key(key),
        .next_byte(ks_req),
        .byte_valid(ks_valid),
        .byte_out(ks_byte)
    );

    // ------------------------------------------------------------------------
    // FSM state register
    // ------------------------------------------------------------------------
    always @(posedge clk or negedge rstn) begin
        if (!rstn)
            state <= S_IDLE;   // Reset state
        else
            state <= nstate;   // Update state each clock
    end

    // ------------------------------------------------------------------------
    // FSM next-state combinational logic
    // ------------------------------------------------------------------------
    always @* begin
        nstate = state;
        case (state)
            S_IDLE:    nstate = S_COLLECT;                         // Start collecting
            S_COLLECT: if (wr_idx == NPIX) nstate = S_SHUFFLE;     // Done collecting
            S_SHUFFLE: if (sh_idx == NPIX) nstate = S_EMIT;        // Done shuffling
            S_EMIT:    if (rd_idx == NPIX) nstate = S_IDLE;        // Done emitting
            default:   nstate = S_IDLE;
        endcase
    end

    // ------------------------------------------------------------------------
    // Sequential logic for data path and control
    // ------------------------------------------------------------------------
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            // Reset all registers
            wr_idx <= 0;
            sh_idx <= 0;
            rd_idx <= 0;
            collecting <= 1'b0;
            shuffling  <= 1'b0;
            emitting   <= 1'b0;
            ks_req     <= 1'b0;
            out_v_q    <= 1'b0;
            out_p_q    <= {PIX_BITS{1'b0}};
            mirror_idx <= 32'd0;
            a_reg      <= {PIX_BITS{1'b0}};
            b_reg      <= {PIX_BITS{1'b0}};
        end else begin
            // Default behavior each cycle
            ks_req  <= 1'b0;    // No keystream request by default
            out_v_q <= 1'b0;    // No valid output by default

            // Phase control flags
            collecting <= (state == S_COLLECT);
            shuffling  <= (state == S_SHUFFLE);
            emitting   <= (state == S_EMIT);

            case (state)
                // ------------------------------------------------------------
                // IDLE STATE — Reset indices
                // ------------------------------------------------------------
                S_IDLE: begin
                    wr_idx <= 0;
                    sh_idx <= 0;
                    rd_idx <= 0;
                end

                // ------------------------------------------------------------
                // COLLECT STATE — Store incoming pixels sequentially
                // ------------------------------------------------------------
                S_COLLECT: begin
                    if (in_valid && (wr_idx < NPIX)) begin
                        // $display("Collecting pixel %d: %d", wr_idx, in_pix);
                        ram[wr_idx] <= in_pix; // Write input pixel to memory
                        wr_idx      <= wr_idx + 1;
                    end
                end

                // ------------------------------------------------------------
                // SHUFFLE STATE — Mirror-XOR each pixel with its complement
                // ------------------------------------------------------------
                S_SHUFFLE: begin
                    if (sh_idx < NPIX) begin
                        mirror_idx = (NPIX - 1) - sh_idx; // Compute mirror index
                        if (sh_idx <= mirror_idx) begin
                            // $display("Shuffling idx=%d with mirror_idx=%d", sh_idx, mirror_idx);
                            a_reg = ram[sh_idx];          // Pixel A
                            b_reg = ram[mirror_idx];      // Pixel B (mirror)
                            // $display("A=%d, B=%d", a_reg, b_reg);
                            ram[sh_idx]      <= a_reg ^ b_reg;   // XOR mirror operation
                            // ram[mirror_idx]  <= b_reg ^ a_reg;   // Symmetric update
                            // $display("After XOR: ram[%d]=%d, ram[%d]=%d", sh_idx, ram[sh_idx], mirror_idx, ram[mirror_idx]);
                        end
                        sh_idx <= sh_idx + 1;
                    end
                end

                // ------------------------------------------------------------
                // EMIT STATE — XOR each pixel with chaotic keystream byte
                // ------------------------------------------------------------
                S_EMIT: begin
                    if (rd_idx < NPIX) begin
                        ks_req <= 1'b1;                   // Request next chaotic byte
                        if (ks_valid) begin
                            out_p_q <= ram[rd_idx] ^ ks_byte[PIX_BITS-1:0]; // Diffusion
                            // $display("%d ^ %d = %d", ram[rd_idx], ks_byte[PIX_BITS-1:0], out_p_q);
                            out_v_q <= 1'b1;              // Output valid flag
                            rd_idx  <= rd_idx + 1;        // Move to next pixel
                        end
                    end
                end

                default: begin
                    wr_idx <= 0;
                    sh_idx <= 0;
                    rd_idx <= 0;
                end
            endcase

            // Reset counters when transitioning between FSM states
            if (nstate != state) begin
                if (nstate == S_SHUFFLE) sh_idx <= 0;     // Reset shuffle index
                if (nstate == S_EMIT)    rd_idx <= 0;     // Reset emit index
            end
        end
    end
endmodule
