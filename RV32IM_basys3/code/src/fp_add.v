// Binary32 add and subtract. `sub` flips the sign of b, which is how FSUB.S
// is defined. The numeric path is one alignment, one add, one normalize,
// then the shared rounder.
module fp_add (
    input  [31:0] a,
    input  [31:0] b,
    input         sub,
    input  [2:0]  rm,
    output [31:0] result,
    output [4:0]  flags
);
`include "fp_pkg.vh"

    wire               a_sign, b_sign_raw;
    wire signed [15:0] a_exp, b_exp;
    wire [23:0]        a_sig, b_sig;
    wire               a_zero, b_zero, a_inf, b_inf, a_nan, b_nan, a_snan, b_snan;

    fp_unpack ua (
        .x(a), .sign(a_sign), .exp(a_exp), .sig(a_sig),
        .is_zero(a_zero), .is_inf(a_inf), .is_nan(a_nan), .is_snan(a_snan)
    );
    fp_unpack ub (
        .x(b), .sign(b_sign_raw), .exp(b_exp), .sig(b_sig),
        .is_zero(b_zero), .is_inf(b_inf), .is_nan(b_nan), .is_snan(b_snan)
    );

    wire b_sign = b_sign_raw ^ sub;

    function [5:0] clz56;
        input [55:0] v;
        integer i;
        begin
            clz56 = 6'd56;
            for (i = 55; i >= 0; i = i - 1)
                if (v[i] && (clz56 == 6'd56))
                    clz56 = 6'd55 - i[5:0];
        end
    endfunction

    reg               spec;
    reg [31:0]        spec_y;
    reg [4:0]         spec_f;
    reg               rsign;
    reg signed [15:0] rexp;
    reg [23:0]        rsig;
    reg               rg, rr, rs;

    reg               s1, s2;
    reg signed [15:0] e1, e2;
    reg [23:0]        m1, m2;
    reg signed [15:0] diff;
    reg [55:0]        ext1, ext2;
    reg               lost;
    reg [56:0]        sum;
    reg [55:0]        norm;
    reg [5:0]         lz;

    always @(*) begin
        spec   = 1'b1;
        spec_y = FP_CANON_NAN;
        spec_f = 5'b0;
        rsign  = 1'b0;
        rexp   = 16'sd0;
        rsig   = 24'b0;
        rg = 1'b0; rr = 1'b0; rs = 1'b0;

        if (a_nan || b_nan) begin
            spec_y = FP_CANON_NAN;
            spec_f = (a_snan || b_snan) ? FP_NV : 5'b0;
        end else if (a_inf || b_inf) begin
            if (a_inf && b_inf && (a_sign != b_sign)) begin
                spec_y = FP_CANON_NAN;
                spec_f = FP_NV;
            end else if (a_inf) begin
                spec_y = {a_sign, 8'hff, 23'b0};
            end else begin
                spec_y = {b_sign, 8'hff, 23'b0};
            end
        end else if (a_zero && b_zero) begin
            spec_y = {(a_sign == b_sign) ? a_sign : (rm == RM_RDN), 31'b0};
        end else if (a_zero) begin
            spec_y = {b_sign, b[30:0]};
        end else if (b_zero) begin
            spec_y = a;
        end else begin
            spec = 1'b0;
            // Larger magnitude in operand 1 so a difference cannot go negative.
            if ((b_exp > a_exp) || ((b_exp == a_exp) && (b_sig > a_sig))) begin
                s1 = b_sign; e1 = b_exp; m1 = b_sig;
                s2 = a_sign; e2 = a_exp; m2 = a_sig;
            end else begin
                s1 = a_sign; e1 = a_exp; m1 = a_sig;
                s2 = b_sign; e2 = b_exp; m2 = b_sig;
            end
            diff = e1 - e2;
            ext1 = {m1, 32'b0};
            if (diff >= 16'sd56) begin
                ext2 = 56'b0;
                lost = |m2;
            end else begin
                ext2 = ({m2, 32'b0} >> diff[5:0]);
                lost = 1'b0;
            end
            if (s1 == s2)
                sum = {1'b0, ext1} + {1'b0, ext2};
            else
                sum = {1'b0, ext1} - {1'b0, ext2};

            if (sum == 57'b0) begin
                spec   = 1'b1;
                spec_y = {(rm == RM_RDN), 31'b0};
                spec_f = 5'b0;
            end else if (sum[56]) begin
                rsign = s1;
                rexp  = e1 + 16'sd1;
                rsig  = sum[56:33];
                rg    = sum[32];
                rr    = sum[31];
                rs    = |sum[30:0] | lost;
            end else begin
                lz    = clz56(sum[55:0]);
                norm  = sum[55:0] << lz;
                rsign = s1;
                rexp  = e1 - {10'b0, lz};
                rsig  = norm[55:32];
                rg    = norm[31];
                rr    = norm[30];
                rs    = |norm[29:0] | lost;
            end
        end
    end

    wire [31:0] rnd_y;
    wire [4:0]  rnd_f;
    fp_round u_rnd (
        .sign(rsign), .exp(rexp), .sig(rsig),
        .g(rg), .rbit(rr), .sbit(rs), .rm(rm),
        .result(rnd_y), .flags(rnd_f)
    );

    assign result = spec ? spec_y : rnd_y;
    assign flags  = spec ? spec_f : rnd_f;
endmodule
