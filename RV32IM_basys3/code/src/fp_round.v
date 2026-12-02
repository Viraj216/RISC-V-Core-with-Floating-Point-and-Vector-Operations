// Round a normalized binary32 significand and pack it.
// sig[23] is the hidden 1, exp is its unbiased exponent, and g/rbit/sbit
// are the bits below sig[0]. Subnormals are shifted into place before rounding
// so tininess is decided after rounding.
module fp_round (
    input                    sign,
    input signed [15:0]      exp,
    input [23:0]             sig,
    input                    g,
    input                    rbit,
    input                    sbit,
    input [2:0]              rm,
    output reg [31:0]        result,
    output reg [4:0]         flags
);
`include "fp_pkg.vh"

    function [31:0] ovf_result;
        input sgn;
        input [2:0] mode;
        reg to_inf;
        begin
            case (mode)
                RM_RNE, RM_RMM: to_inf = 1'b1;
                RM_RTZ:         to_inf = 1'b0;
                RM_RDN:         to_inf = sgn;
                RM_RUP:         to_inf = ~sgn;
                default:        to_inf = 1'b1;
            endcase
            ovf_result = to_inf ? {sgn, 8'hff, 23'b0}
                                : {sgn, 8'hfe, 23'h7fffff};
        end
    endfunction

    reg               round_up;
    reg               inexact;
    reg [24:0]        bumped;
    reg signed [15:0] exp_r;
    reg [23:0]        sig_r;
    reg               g_r, r_r, s_r;
    reg [26:0]        field;
    reg               sticky;
    integer           sh, i;

    always @(*) begin
        result = {sign, 31'b0};
        flags  = 5'b0;
        if (sig == 24'b0 && !g && !rbit && !sbit) begin
            result = {sign, 31'b0};
            flags  = 5'b0;
        end else if (exp >= 16'sd128) begin
            result = ovf_result(sign, rm);
            flags  = FP_OF | FP_NX;
        end else if (exp < -16'sd126) begin
            sh     = -126 - exp;
            sig_r  = sig;
            g_r    = g;
            r_r    = rbit;
            s_r    = sbit;
            if (sh >= 26) begin
                sig_r = 24'b0;
                g_r   = 1'b0;
                r_r   = 1'b0;
                s_r   = |sig | g | rbit | sbit;
            end else begin
                field  = {sig, g, rbit, 1'b0};
                sticky = sbit;
                for (i = 0; i < 25; i = i + 1) begin
                    if (i < sh) begin
                        sticky = sticky | field[0];
                        field  = {1'b0, field[26:1]};
                    end
                end
                sig_r = field[26:3];
                g_r   = field[2];
                r_r   = field[1];
                s_r   = sticky | field[0];
            end
            inexact  = g_r | r_r | s_r;
            round_up = 1'b0;
            case (rm)
                RM_RNE: round_up = g_r & (r_r | s_r | sig_r[0]);
                RM_RTZ: round_up = 1'b0;
                RM_RDN: round_up = sign & inexact;
                RM_RUP: round_up = ~sign & inexact;
                RM_RMM: round_up = g_r;
                default: round_up = 1'b0;
            endcase
            bumped = {1'b0, sig_r} + {24'b0, round_up};
            if (bumped[23]) begin
                // Rounded up into the smallest normal. Not tiny after rounding.
                result = {sign, 8'h01, 23'b0};
                flags  = inexact ? FP_NX : 5'b0;
            end else begin
                result = {sign, 8'h00, bumped[22:0]};
                flags  = inexact ? (FP_UF | FP_NX) : 5'b0;
            end
        end else begin
            inexact  = g | rbit | sbit;
            round_up = 1'b0;
            case (rm)
                RM_RNE: round_up = g & (rbit | sbit | sig[0]);
                RM_RTZ: round_up = 1'b0;
                RM_RDN: round_up = sign & inexact;
                RM_RUP: round_up = ~sign & inexact;
                RM_RMM: round_up = g;
                default: round_up = 1'b0;
            endcase
            bumped = {1'b0, sig} + {24'b0, round_up};
            exp_r  = exp;
            if (bumped[24]) begin
                bumped = {1'b0, bumped[24:1]};
                exp_r  = exp + 16'sd1;
            end
            if (exp_r >= 16'sd128) begin
                result = ovf_result(sign, rm);
                flags  = FP_OF | FP_NX;
            end else begin
                result = {sign, exp_r[7:0] + 8'd127, bumped[22:0]};
                flags  = inexact ? FP_NX : 5'b0;
            end
        end
    end
endmodule
