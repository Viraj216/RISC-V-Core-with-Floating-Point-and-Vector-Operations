// Binary32 multiply. The 24x24 significand product is exact; rounding happens
// once, in the shared rounder.
module fp_mul (
    input  [31:0] a,
    input  [31:0] b,
    input  [2:0]  rm,
    output [31:0] result,
    output [4:0]  flags
);
`include "fp_pkg.vh"

    wire               a_sign, b_sign;
    wire signed [15:0] a_exp, b_exp;
    wire [23:0]        a_sig, b_sig;
    wire               a_zero, b_zero, a_inf, b_inf, a_nan, b_nan, a_snan, b_snan;

    fp_unpack ua (
        .x(a), .sign(a_sign), .exp(a_exp), .sig(a_sig),
        .is_zero(a_zero), .is_inf(a_inf), .is_nan(a_nan), .is_snan(a_snan)
    );
    fp_unpack ub (
        .x(b), .sign(b_sign), .exp(b_exp), .sig(b_sig),
        .is_zero(b_zero), .is_inf(b_inf), .is_nan(b_nan), .is_snan(b_snan)
    );

    wire sgn = a_sign ^ b_sign;

    reg               spec;
    reg [31:0]        spec_y;
    reg [4:0]         spec_f;
    reg signed [15:0] rexp;
    reg [23:0]        rsig;
    reg               rg, rr, rs;
    reg [47:0]        prod;

    always @(*) begin
        spec   = 1'b1;
        spec_y = FP_CANON_NAN;
        spec_f = 5'b0;
        rexp   = 16'sd0;
        rsig   = 24'b0;
        rg = 1'b0; rr = 1'b0; rs = 1'b0;
        prod   = 48'b0;

        if (a_nan || b_nan) begin
            spec_f = (a_snan || b_snan) ? FP_NV : 5'b0;
        end else if ((a_inf && b_zero) || (b_inf && a_zero)) begin
            spec_f = FP_NV;
        end else if (a_inf || b_inf) begin
            spec_y = {sgn, 8'hff, 23'b0};
        end else if (a_zero || b_zero) begin
            spec_y = {sgn, 31'b0};
        end else begin
            spec = 1'b0;
            prod = a_sig * b_sig;
            if (prod[47]) begin
                rexp = a_exp + b_exp + 16'sd1;
                rsig = prod[47:24];
                rg   = prod[23];
                rr   = prod[22];
                rs   = |prod[21:0];
            end else begin
                rexp = a_exp + b_exp;
                rsig = prod[46:23];
                rg   = prod[22];
                rr   = prod[21];
                rs   = |prod[20:0];
            end
        end
    end

    wire [31:0] rnd_y;
    wire [4:0]  rnd_f;
    fp_round u_rnd (
        .sign(sgn), .exp(rexp), .sig(rsig),
        .g(rg), .rbit(rr), .sbit(rs), .rm(rm),
        .result(rnd_y), .flags(rnd_f)
    );

    assign result = spec ? spec_y : rnd_y;
    assign flags  = spec ? spec_f : rnd_f;
endmodule
