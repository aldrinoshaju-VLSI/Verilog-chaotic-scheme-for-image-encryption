// ============================================================================
// Channel Decryptor (Pure Verilog-2001)
// ----------------------------------------------------------------------------
// • Collects a full encrypted frame into RAM.
// • DIFFUSE: XOR each pixel with the chaotic keystream to remove diffusion.
// • UNSHUFFLE: mirror-XOR (i <-> N-1-i) to invert the shuffle.
// • Emits the recovered plaintext pixels.
// ----------------------------------------------------------------------------

`timescale 1ns/1ps
// `include "chaotic_mask_stream.v"

module channel_decryptor #(
    parameter IMG_W    = 128,  // Image width
    parameter IMG_H    = 128,  // Image height
    parameter PIX_BITS = 8,    // Bits per pixel
    parameter FP_W     = 24,   // Fixed-point word width (for chaotic core)
    parameter FP_Q     = 20    // Fractional bits for chaotic core (Q20)
)(
    input  wire                clk,        // Clock
    input  wire                rstn,       // Active-low reset
    input  wire [31:0]         key,        // 32-bit key (must match encryptor)

    input  wire                in_valid,   // Encrypted pixel is valid
    input  wire [PIX_BITS-1:0] in_pix,     // Encrypted input pixel
    output wire                in_ready,   // High during collection

    output wire                out_valid,  // Plain pixel valid
    output wire [PIX_BITS-1:0] out_pix,    // Plain (decrypted) pixel
    output wire                done        // High when full frame output done
);
    // ------------------------------------------------------------------------
    // Derived constant
    // ------------------------------------------------------------------------
    localparam integer NPIX = IMG_W * IMG_H;

    // ------------------------------------------------------------------------
    // Frame buffer (stores encrypted, then diffused, then unshuffled/plain)
    // ------------------------------------------------------------------------
    reg [PIX_BITS-1:0] ram [0:NPIX-1];

    // ------------------------------------------------------------------------
    // FSM states
    // ------------------------------------------------------------------------
    localparam S_IDLE     = 3'd0;
    localparam S_COLLECT  = 3'd1;  // collect ciphertext
    localparam S_DIFFUSE  = 3'd2;  // XOR with chaotic keystream (invert diffusion)
    localparam S_UNSHUF   = 3'd3;  // mirror-XOR to invert shuffle
    localparam S_EMIT     = 3'd4;  // emit plaintext

    reg [2:0] state;
    reg [2:0] nstate;

    // ------------------------------------------------------------------------
    // Indices and flags
    // ------------------------------------------------------------------------
    reg [31:0] wr_idx;       // write index during collection
    reg [31:0] df_idx;       // index during diffusion removal
    reg [31:0] sh_idx;       // index during unshuffle
    reg [31:0] rd_idx;       // read index during emission

    reg        collecting;   // in_ready flag
    reg        diffusing;    // removing diffusion
    reg        unshuffling;  // unshuffle phase
    reg        emitting;     // emit phase

    // Mirror-XOR temporaries
    reg [31:0]         mirror_idx;
    reg [PIX_BITS-1:0] a_reg;
    reg [PIX_BITS-1:0] b_reg;

    // ------------------------------------------------------------------------
    // Chaotic keystream generator
    // ------------------------------------------------------------------------
    wire       ks_valid;
    wire [7:0] ks_byte;
    reg        ks_req;

    chaotic_mask_stream #(.FP_W(FP_W), .FP_Q(FP_Q)) U_KS (
        .clk(clk),
        .rstn(rstn),
        .key(key),
        .next_byte(ks_req),
        .byte_valid(ks_valid),
        .byte_out(ks_byte)
    );

    // ------------------------------------------------------------------------
    // Output regs
    // ------------------------------------------------------------------------
    reg                out_v_q;
    reg [PIX_BITS-1:0] out_p_q;

    assign in_ready  = collecting;
    assign out_valid = out_v_q;
    assign out_pix   = out_p_q;
    assign done      = (state == S_EMIT) && (rd_idx == NPIX);

    // initial
    // $display("Decryption");
    // ------------------------------------------------------------------------
    // State register
    // ------------------------------------------------------------------------
    always @(posedge clk or negedge rstn) begin
        if (!rstn)
            state <= S_IDLE;
        else
            state <= nstate;
    end

    // ------------------------------------------------------------------------
    // Next-state logic
    // ------------------------------------------------------------------------
    always @* begin
        nstate = state;
        case (state)
            S_IDLE:     nstate = S_COLLECT;
            S_COLLECT:  if (wr_idx == NPIX)  nstate = S_DIFFUSE;
            S_DIFFUSE:  if (df_idx == NPIX)  nstate = S_UNSHUF;
            S_UNSHUF:   if (sh_idx == NPIX)  nstate = S_EMIT;
            S_EMIT:     if (rd_idx == NPIX)  nstate = S_IDLE;
            default:    nstate = S_IDLE;
        endcase
    end

    // ------------------------------------------------------------------------
    // Sequential (datapath + control)
    // ------------------------------------------------------------------------
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            wr_idx <= 0; df_idx <= 0; sh_idx <= 0; rd_idx <= 0;
            collecting <= 1'b0; diffusing <= 1'b0; unshuffling <= 1'b0; emitting <= 1'b0;
            ks_req <= 1'b0;
            out_v_q <= 1'b0; out_p_q <= {PIX_BITS{1'b0}};
            mirror_idx <= 32'd0; a_reg <= {PIX_BITS{1'b0}}; b_reg <= {PIX_BITS{1'b0}};
        end else begin
            // defaults each cycle
            ks_req   <= 1'b0;
            out_v_q  <= 1'b0;

            // phase flags
            collecting  <= (state == S_COLLECT);
            diffusing   <= (state == S_DIFFUSE);
            unshuffling <= (state == S_UNSHUF);
            emitting    <= (state == S_EMIT);

            case (state)
                // ------------------------------------------------------------
                // IDLE: clear indices for a new frame
                // ------------------------------------------------------------
                S_IDLE: begin
                    wr_idx <= 0;
                    df_idx <= 0;
                    sh_idx <= 0;
                    rd_idx <= 0;
                end

                // ------------------------------------------------------------
                // COLLECT: store incoming encrypted pixels into RAM
                // ------------------------------------------------------------
                S_COLLECT: begin
                    if (in_valid && (wr_idx < NPIX)) begin
                        ram[wr_idx] <= in_pix;
                        wr_idx      <= wr_idx + 1;
                    end
                end

                // ------------------------------------------------------------
                // DIFFUSE: remove diffusion (XOR with chaotic keystream)
                //   Must generate keystream in the SAME order as encryption
                //   applied it (raster order 0..NPIX-1).
                // ------------------------------------------------------------
                S_DIFFUSE: begin
                    if (df_idx < NPIX) begin
                        ks_req <= 1'b1;  // request one byte per pixel
                        if (ks_valid) begin
                            // CIPH XOR K → recovers bit-shuffled pixel
                            ram[df_idx] <= ram[df_idx] ^ ks_byte[PIX_BITS-1:0];
                            // $display("%d ^ %d = %d", ram[df_idx], ks_byte[PIX_BITS-1:0], ram[df_idx]);
                            df_idx      <= df_idx + 1;
                        end
                    end
                end

                // ------------------------------------------------------------
                // UNSHUFFLE: invert mirror-XOR by applying the same operation
                //   again on pairs (i <-> N-1-i).
                // ------------------------------------------------------------
                S_UNSHUF: begin
                    if (sh_idx < NPIX) begin
                        mirror_idx = (NPIX - 1) - sh_idx;
                        if (sh_idx <= mirror_idx) begin
                            a_reg = ram[sh_idx];
                            b_reg = ram[mirror_idx];
                            // XOR again (self-inverse) to restore original values
                            ram[sh_idx]     <= a_reg ^ b_reg;
                            // ram[mirror_idx] <= b_reg ^ a_reg;
                        end
                        sh_idx <= sh_idx + 1;
                    end
                end

                // ------------------------------------------------------------
                // EMIT: output the recovered plaintext pixels in-order
                // ------------------------------------------------------------
                S_EMIT: begin
                    if (rd_idx < NPIX) begin
                        out_p_q <= ram[rd_idx];
                        out_v_q <= 1'b1;
                        rd_idx  <= rd_idx + 1;
                    end
                end

                default: begin
                    wr_idx <= 0; df_idx <= 0; sh_idx <= 0; rd_idx <= 0;
                end
            endcase

            // Index resets on stage transitions
            if (nstate != state) begin
                if (nstate == S_DIFFUSE) df_idx <= 0;
                if (nstate == S_UNSHUF)  sh_idx <= 0;
                if (nstate == S_EMIT)    rd_idx <= 0;
            end
        end
    end

endmodule
