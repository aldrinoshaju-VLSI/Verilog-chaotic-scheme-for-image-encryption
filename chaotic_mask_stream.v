// ============================================================================
// chaotic_mask_stream_nodither.v  (Pure Verilog-2001)
// ----------------------------------------------------------------------------
// • 2-D Henon-style chaotic map (hardware-friendly form)
// • Fixed-point Q20 on 24-bit signed
// • One 8-bit keystream byte emitted per 'next_byte' pulse
// • No functions/tasks/includes/SystemVerilog
// • NO TINY DITHERS: seeds are EXACTLY the four presets from the paper
// ----------------------------------------------------------------------------
`timescale 1ns/1ps

module chaotic_mask_stream #(
    parameter FP_W = 24,   // fixed-point total bits (signed)
    parameter FP_Q = 20    // fractional bits (Q20)
)(
    input  wire        clk,        // clock
    input  wire        rstn,       // active-low reset
    input  wire [31:0] key,        // 32-bit key (only key[1:0] used to pick seed)

    input  wire        next_byte,  // pulse high for 1 clk to request next byte
    output reg         byte_valid, // high for 1 clk when byte_out is valid
    output reg  [7:0]  byte_out    // chaotic keystream byte
);
    // ---------------- Fixed-point constants (Q20) -----------------
    localparam signed [FP_W-1:0] ONE_Q = 24'sd1048576; // 1 << 20

    // ---------------- Initial seeds (Q20, rounded) ----------------
    // EXACTLY as in the paper (no extra dithers)
    localparam signed [FP_W-1:0] X0_S1 = 24'sd629146;   // +0.60
    localparam signed [FP_W-1:0] Y0_S1 = 24'sd524288;   // +0.50
    localparam signed [FP_W-1:0] X0_S2 = 24'sd734003;   // +0.70
    localparam signed [FP_W-1:0] Y0_S2 = -24'sd419430;  // -0.40
    localparam signed [FP_W-1:0] X0_S3 = -24'sd576717;  // -0.55
    localparam signed [FP_W-1:0] Y0_S3 = 24'sd734003;   // +0.70
    localparam signed [FP_W-1:0] X0_S4 = -24'sd471859;  // -0.45
    localparam signed [FP_W-1:0] Y0_S4 = -24'sd681574;  // -0.65

    // ---------------- Map parameters (Q20) ------------------------
    // alpha = 0.5 is applied as >>1 on (|x| + x^2)
    localparam signed [FP_W-1:0] A_Q = 24'sd1048576; // 1.0
    localparam signed [FP_W-1:0] B_Q = 24'sd314573;  // 0.3

    // Logistic parameters (Q20) for Z equation
    localparam signed [FP_W-1:0] R_Q  = 24'sd4182503; // ~3.99
    localparam signed [FP_W-1:0] MU_Q = 24'sd262144;  // 0.25
    localparam signed [FP_W-1:0] NU_Q = 24'sd131072;  // 0.125

    // ---------------- Chaotic state -------------------------------
    reg signed [FP_W-1:0] x;   // current x[n] in Q20
    reg signed [FP_W-1:0] y;   // current y[n] in Q20

    // ---------------- Intermediates (all regs) --------------------
    reg signed [FP_W-1:0]   absx;      // |x|
    reg signed [2*FP_W-1:0] x2_full;   // x*x (wide)
    reg signed [FP_W-1:0]   x2_q;      // (x*x)>>FP_Q
    reg signed [FP_W-1:0]   t_half;    // (|x| + x^2)>>1 (alpha=0.5)
    reg signed [2*FP_W-1:0] mulA_full; // A * t_half
    reg signed [FP_W-1:0]   u_q;       // (A*t_half)>>FP_Q
    reg signed [2*FP_W-1:0] by_full;   // b * x
    reg signed [FP_W-1:0]   y_next;    // next y
    reg signed [FP_W-1:0]   x_next;    // next x
    reg signed [FP_W-1:0]   x_off;     // x_next + 1.0
    reg [15:0]              scaled16;  // ((x_off * 256)>>FP_Q), take upper 8

    // New state for logistic map for z generation
    reg signed [FP_W-1:0] z;       // current z[n] in Q20
    reg signed [FP_W-1:0] z_next;
    reg signed [2*FP_W-1:0] rz_full, z1mz_full, rz1mz_full, nux_full;


                // ---------- local wires for THIS cycle computations (Q20 unless noted) ----------
                reg  signed [FP_W-1:0] absx_w, x2_q_w, t_half_w, u_q_w;
                reg  signed [FP_W-1:0] y_next_w, x_next_w, z_next_w;
                reg  signed [FP_W-1:0] z1mz_w, r_z_q_w, r_z_1mz_q_w, nu_x_q_w, mu_z_q_w;

                // wide temporaries
                reg  signed [2*FP_W-1:0] x2_full_w, mulA_full_w, by_full_w;
                reg  signed [2*FP_W-1:0] mu_z_full_w, r_z_full_w, r_z1mz_full_w, nu_x_full_w;


    // ---------------- Dynamic Key Evolution (DKE) --------------------
    // Enable/disable DKE
    parameter DYNKEY_EN   = 1;     // 1=enable, 0=disable

    // 0 = evolve every byte; 1 = evolve every block of 2^BLOCK_LOG2 bytes
    parameter DYN_MODE    = 1;     // default: per-block (friendlier on timing)
    parameter BLOCK_LOG2  = 8;     // 256-byte blocks when DYN_MODE=1

    // Bounded jitter strength (power-of-two divisors): keep map stable
    parameter JITTER_A_SH = 12;    // A_eff jitter step = +/- (val / 2^JITTER_A_SH)
    parameter JITTER_B_SH = 13;    // B_eff jitter step = +/- (val / 2^JITTER_B_SH)

    // Base parameters (copies, so we can select eff/base without changing old names)
    localparam signed [FP_W-1:0] A_Q0 = A_Q; // 1.0
    localparam signed [FP_W-1:0] B_Q0 = B_Q; // 0.3

    // Effective parameters (may jitter at runtime)
    reg signed [FP_W-1:0] A_eff, B_eff;

    // DKE digest & counters
    reg [7:0]  digest8;           // running digest of emitted keystream
    reg [15:0] ctr16;             // free-running counter
    reg [BLOCK_LOG2-1:0] blk_ctr; // byte count inside the block

    // muxed params actually used in math (base vs effective)
    wire signed [FP_W-1:0] A_use = (DYNKEY_EN ? A_eff : A_Q0);
    wire signed [FP_W-1:0] B_use = (DYNKEY_EN ? B_eff : B_Q0);


    // ---------------- Update / Output -----------------------------
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            // Pick seed ONLY from key[1:0], NO dithers added
            case (key[1:0])
              2'b00: begin x <= X0_S1; y <= Y0_S1; end
              2'b01: begin x <= X0_S2; y <= Y0_S2; end
              2'b10: begin x <= X0_S3; y <= Y0_S3; end
              default: begin x <= X0_S4; y <= Y0_S4; end
            endcase

            z <= 24'sd393216; // ~0.375 in Q20; any (0,1) fixed-point

            // DKE init (deterministic from key)
            digest8 <= 8'hA7 ^ key[7:0] ^ key[15:8] ^ key[23:16] ^ key[31:24];
            ctr16   <= 16'd0;
            blk_ctr <= {BLOCK_LOG2{1'b0}};
            A_eff   <= A_Q0;
            B_eff   <= B_Q0;

            byte_valid <= 1'b0;
            byte_out   <= 8'h00;

            absx      <= {FP_W{1'b0}};
            x2_full   <= {2*FP_W{1'b0}};
            x2_q      <= {FP_W{1'b0}};
            t_half    <= {FP_W{1'b0}};
            mulA_full <= {2*FP_W{1'b0}};
            u_q       <= {FP_W{1'b0}};
            by_full   <= {2*FP_W{1'b0}};
            y_next    <= {FP_W{1'b0}};
            x_next    <= {FP_W{1'b0}};
            x_off     <= {FP_W{1'b0}};
            scaled16  <= 16'd0;

        end else begin
            byte_valid <= 1'b0;

            if (next_byte) begin

                // ----- |x| -----
                absx_w     = x[FP_W-1] ? -x : x;

                // ----- x^2 (Q20) -----
                x2_full_w  = x * x;                 // Q20*Q20 = Q40
                x2_q_w     = x2_full_w >>> FP_Q;    // back to Q20

                // ----- alpha=0.5 -> >>1 -----
                t_half_w   = (absx_w + x2_q_w) >>> 1;  // Q20

                // ----- u = A * t_half >> Q -----
                mulA_full_w= A_use * t_half_w;        // Q40
                u_q_w      = mulA_full_w >>> FP_Q;   // Q20

                // ----- y_{n+1} = b * x >> Q -----
                by_full_w  = B_use * x;               // Q40
                y_next_w   = by_full_w >>> FP_Q;     // Q20

                // ----- x_{n+1} base Henon -----
                x_next_w   = ONE_Q - u_q_w + y;     // Q20

                // ===== Logistic path z_{n+1} = r*z*(1 - z) + nu*x =====
                z1mz_w     = ONE_Q - z;             // (1 - z) in Q20

                // r*z  (downscale once)
                r_z_full_w = R_Q * z;               // Q40
                r_z_q_w    = r_z_full_w >>> FP_Q;   // Q20

                // (r*z_q) * (1 - z)   (downscale second time)
                r_z1mz_full_w  = r_z_q_w * z1mz_w;        // Q40
                r_z_1mz_q_w    = r_z1mz_full_w >>> FP_Q;  // Q20

                // nu*x  (downscale)
                nu_x_full_w    = NU_Q * x;          // Q40
                nu_x_q_w       = nu_x_full_w >>> FP_Q;     // Q20

                // final logistic update
                z_next_w   = r_z_1mz_q_w + nu_x_q_w; // Q20 (optional: saturate)

                // ===== Henon–Logistic coupling: x_{n+1} += mu * z =====
                mu_z_full_w = MU_Q * z;                 // Q40
                mu_z_q_w    = mu_z_full_w >>> FP_Q;     // Q20
                x_next_w    = x_next_w + mu_z_q_w;      // Q20 (optional: saturate)

                // ---------- commit state (1-cycle latency) ----------
                x <= sat_q20(x_next_w);
                y <= sat_q20(y_next_w);
                z <= sat_q20(z_next_w);

                // ---------- byte from "new" x (x_next_w) ----------
                x_off    <= x_next_w + ONE_Q;
                scaled16 <= (x_off <<< 8) >>> FP_Q;
                byte_out <= scaled16[15:8];
                byte_valid <= 1'b1;

                // ---------------- DKE: evolve parameters deterministically ----------------
                ctr16   <= ctr16 + 16'd1;
                blk_ctr <= blk_ctr + {{(BLOCK_LOG2-1){1'b0}}, 1'b1};

                // Update digest with emitted byte (self-keying)
                digest8 <= digest8 ^ byte_out;

                // Build tiny signed jitter terms from digest nibbles
                // A_eff = 1.0 + ((signed(digest[3:0]) - 8) / 2^JITTER_A_SH)
                // B_eff = 0.3 + ((signed(digest[7:4]) - 8) / 2^JITTER_B_SH)
                begin : dke_update
                reg signed [FP_W-1:0] jitter_a, jitter_b;
                reg signed [7:0] nib_lo_s, nib_hi_s;

                nib_lo_s = {4'b0, digest8[3:0]} - 8'sd8; // range [-8..+7]
                nib_hi_s = {4'b0, digest8[7:4]} - 8'sd8; // range [-8..+7]

                // scale into Q20 by left shift, then divide by 2^JITTER_* via right shift
                jitter_a = ( {{(FP_W-8){nib_lo_s[7]}}, nib_lo_s} <<< (FP_Q - 0) ) >>> JITTER_A_SH;
                jitter_b = ( {{(FP_W-8){nib_hi_s[7]}}, nib_hi_s} <<< (FP_Q - 0) ) >>> JITTER_B_SH;

                if (DYNKEY_EN) begin
                    if (DYN_MODE == 1) begin
                    // Per-BLOCK: only on wrap (every 2^BLOCK_LOG2 bytes)
                    if (blk_ctr == {BLOCK_LOG2{1'b1}}) begin
                        A_eff <= A_Q0 + jitter_a;
                        B_eff <= B_Q0 + jitter_b;

                        // Optional: reseed z to break long-range patterns (deterministic)
                        // Mix digest & counter; keep in ~[0,1) by taking abs and masking
                        z <= ( ( { {8{1'b0}}, digest8, 8'h00 } ) & (ONE_Q - 1) ); // cheap tame reseed
                    end
                    end else begin
                    // Per-BYTE evolution
                    A_eff <= A_Q0 + jitter_a;
                    B_eff <= B_Q0 + jitter_b;
                    end
                end
                end


            end
        end
    end

    function [FP_W-1:0] sat_q20;
        input signed [FP_W-1:0] v;
        reg   signed [FP_W-1:0] maxq, minq;
        begin
            maxq =  (24'sd1572864); // +1.5 in Q20
            minq = -(24'sd1572864); // -1.5 in Q20
            sat_q20 = (v > maxq) ? maxq : (v < minq) ? minq : v;
        end
    endfunction

endmodule
