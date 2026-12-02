// Compare, bit moves, and integer/float conversion for the RV32F subset.
// Conversions are combinational; the FPU wrapper holds them for the
// architectural latency.
module fp_cvt (
    input  [31:0] a,
    input  [31:0] b,
    input  [4:0]  op,
    input  [2:0]  rm,
    output reg [31:0] result,
    output reg [4:0]  flags
);
`include "fp_pkg.vh"

    wire               a_sign;
    wire signed [15:0] a_exp;
    wire [23:0]        a_sig;
    wire               a_zero, a_inf, a_nan, a_snan;
    wire               b_sign;
    wire signed [15:0] b_exp;
    wire [23:0]        b_sig;
    wire               b_zero, b_inf, b_nan, b_snan;

    fp_unpack ua (
        .x(a), .sign(a_sign), .exp(a_exp), .sig(a_sig),
        .is_zero(a_zero), .is_inf(a_inf), .is_nan(a_nan), .is_snan(a_snan)
    );
    fp_unpack ub (
        .x(b), .sign(b_sign), .exp(b_exp), .sig(b_sig),
        .is_zero(b_zero), .is_inf(b_inf), .is_nan(b_nan), .is_snan(b_snan)
    );

    wire both_zero = a_zero && b_zero;
    wire eq_mag    = a[30:0] == b[30:0];
    wire a_smaller =
        both_zero ? 1'b0 :
        (a_sign != b_sign) ? a_sign :
        a_sign ? (a[30:0] > b[30:0]) :
                 (a[30:0] < b[30:0]);
    wire eq = !a_nan && !b_nan && (both_zero || (a_sign == b_sign && eq_mag));
    wire lt = !a_nan && !b_nan && a_smaller;
    wire any_snan = a_snan || b_snan;
    wire any_nan  = a_nan || b_nan;

    // Integer -> float
    wire        i_sign = (op == FPOP_S_W) && a[31];
    wire [31:0] i_mag  = (op == FPOP_S_WU) ? a :
                         (a == 32'h80000000) ? 32'h80000000 :
                         i_sign ? (~a + 32'd1) : a;
    wire        i_neg_min = (op == FPOP_S_W) && (a == 32'h80000000);

    function [4:0] clz32;
        input [31:0] v;
        integer i;
        begin
            clz32 = 5'd31;
            for (i = 31; i >= 0; i = i - 1)
                if (v[i] && (clz32 == 5'd31) && (i != 31 || v[31]))
                    clz32 = 5'd31 - i[4:0];
        end
    endfunction

    reg [4:0]         ilz;
    reg [31:0]        inorm;
    reg signed [15:0] iexp;
    reg [23:0]        isig;
    reg               ig, ir, isb;

    always @(*) begin
        ilz   = 5'd0;
        inorm = 32'b0;
        iexp  = 16'sd0;
        isig  = 24'b0;
        ig = 1'b0; ir = 1'b0; isb = 1'b0;
        if (!i_neg_min && i_mag != 32'b0) begin
            ilz   = clz32(i_mag);
            inorm = i_mag << ilz;
            iexp  = 16'sd31 - {11'b0, ilz};
            isig  = inorm[31:8];
            ig    = inorm[7];
            ir    = inorm[6];
            isb   = |inorm[5:0];
        end
    end

    wire [31:0] i2f_y;
    wire [4:0]  i2f_f;
    fp_round u_i2f (
        .sign(i_neg_min ? 1'b1 : i_sign),
        .exp(i_neg_min ? 16'sd31 : iexp),
        .sig(i_neg_min ? 24'h800000 : isig),
        .g(i_neg_min ? 1'b0 : ig),
        .rbit(i_neg_min ? 1'b0 : ir),
        .sbit(i_neg_min ? 1'b0 : isb),
        .rm(rm),
        .result(i2f_y),
        .flags(i2f_f)
    );

    // Float -> integer. Bit 64 of the shifter has weight 2^0.
    reg [127:0] wide;
    reg [33:0]  mag;
    reg         fg, fr, fs;
    reg         huge;
    reg         round_up;
    reg [33:0]  mag_r;
    reg         inexact;
    integer     k;
    integer     shift_l;
    integer     shift_r;

    always @(*) begin
        result  = 32'b0;
        flags   = 5'b0;
        wide    = 128'b0;
        mag     = 34'b0;
        fg = 1'b0; fr = 1'b0; fs = 1'b0;
        huge    = 1'b0;
        round_up = 1'b0;
        mag_r   = 34'b0;
        inexact = 1'b0;

        if (op == FPOP_EQ || op == FPOP_LT || op == FPOP_LE) begin
            if (op == FPOP_EQ) begin
                result = {31'b0, eq};
                flags  = any_snan ? FP_NV : 5'b0;
            end else if (op == FPOP_LT) begin
                result = {31'b0, lt};
                flags  = any_nan ? FP_NV : 5'b0;
            end else begin
                result = {31'b0, eq | lt};
                flags  = any_nan ? FP_NV : 5'b0;
            end
        end else if (op == FPOP_MV_XW || op == FPOP_MV_WX) begin
            result = a;
            flags  = 5'b0;
        end else if (op == FPOP_S_W || op == FPOP_S_WU) begin
            if (i_mag == 32'b0 && !i_neg_min) begin
                result = 32'b0;
                flags  = 5'b0;
            end else begin
                result = i2f_y;
                flags  = i2f_f;
            end
        end else if (op == FPOP_W_S || op == FPOP_WU_S) begin
            if (a_nan || (a_inf && !a_sign)) begin
                result = (op == FPOP_W_S) ? 32'h7fffffff : 32'hffffffff;
                flags  = FP_NV;
            end else if (a_inf && a_sign) begin
                result = (op == FPOP_W_S) ? 32'h80000000 : 32'h00000000;
                flags  = FP_NV;
            end else if (a_zero) begin
                result = 32'b0;
                flags  = 5'b0;
            end else if (a_exp >= 16'sd64) begin
                result = a_sign ? ((op == FPOP_W_S) ? 32'h80000000 : 32'h00000000)
                                : ((op == FPOP_W_S) ? 32'h7fffffff : 32'hffffffff);
                flags  = FP_NV;
            end else begin
                // Bit 64 has weight 2^0. sig[23] belongs on bit (64 + exp),
                // which is a left shift of (exp + 41) from bit 23.
                shift_l = a_exp + 41;
                wide = {104'b0, a_sig};
                fs   = 1'b0;
                if (shift_l >= 0) begin
                    for (k = 0; k < 105; k = k + 1)
                        if (k < shift_l)
                            wide = {wide[126:0], 1'b0};
                    huge = |wide[127:97];
                    mag  = {1'b0, wide[96:64]};
                    fg   = wide[63];
                    fr   = wide[62];
                    fs   = |wide[61:0];
                end else begin
                    shift_r = -shift_l;
                    if (shift_r >= 48) begin
                        mag  = 34'b0;
                        fg   = 1'b0;
                        fr   = 1'b0;
                        fs   = |a_sig;
                        huge = 1'b0;
                    end else begin
                        for (k = 0; k < 48; k = k + 1)
                            if (k < shift_r) begin
                                fs   = fs | wide[0];
                                wide = {1'b0, wide[127:1]};
                            end
                        huge = 1'b0;
                        mag  = {1'b0, wide[96:64]};
                        fg   = wide[63];
                        fr   = wide[62];
                        fs   = fs | (|wide[61:0]);
                    end
                end
                inexact  = fg | fr | fs;
                round_up = 1'b0;
                case (rm)
                    RM_RNE: round_up = fg & (fr | fs | mag[0]);
                    RM_RTZ: round_up = 1'b0;
                    RM_RDN: round_up = a_sign & inexact;
                    RM_RUP: round_up = ~a_sign & inexact;
                    RM_RMM: round_up = fg;
                    default: round_up = 1'b0;
                endcase
                mag_r = mag + {33'b0, round_up};
                if (huge || mag_r[33] || (|wide[127:97])) begin
                    // >= 2^33, or the add overflowed a 33-bit magnitude past 2^32.
                    if (a_sign) begin
                        result = (op == FPOP_W_S) ? 32'h80000000 : 32'h00000000;
                        flags  = FP_NV;
                    end else begin
                        result = (op == FPOP_W_S) ? 32'h7fffffff : 32'hffffffff;
                        flags  = FP_NV;
                    end
                end else if (op == FPOP_WU_S && a_sign && (mag_r != 34'b0)) begin
                    result = 32'h00000000;
                    flags  = FP_NV;
                end else if (op == FPOP_WU_S && !a_sign && mag_r[32]) begin
                    result = 32'hffffffff;
                    flags  = FP_NV;
                end else if (op == FPOP_W_S && !a_sign && (mag_r > 34'h07fffffff)) begin
                    result = 32'h7fffffff;
                    flags  = FP_NV;
                end else if (op == FPOP_W_S && a_sign && (mag_r > 34'h080000000)) begin
                    result = 32'h80000000;
                    flags  = FP_NV;
                end else if (op == FPOP_W_S && a_sign) begin
                    result = ~mag_r[31:0] + 32'd1;
                    flags  = inexact ? FP_NX : 5'b0;
                end else begin
                    result = mag_r[31:0];
                    flags  = inexact ? FP_NX : 5'b0;
                end
            end
        end
    end

endmodule
