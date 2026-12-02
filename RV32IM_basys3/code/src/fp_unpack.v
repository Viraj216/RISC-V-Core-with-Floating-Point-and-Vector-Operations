// Classify a binary32 value and present subnormals in normalized form.
// sig[23] is the hidden 1. exp is the unbiased exponent of that bit.
module fp_unpack (
    input  [31:0]        x,
    output               sign,
    output signed [15:0] exp,
    output [23:0]        sig,
    output               is_zero,
    output               is_inf,
    output               is_nan,
    output               is_snan
);
    wire [7:0]  e = x[30:23];
    wire [22:0] f = x[22:0];

    assign sign    = x[31];
    assign is_zero = (e == 8'h00) && (f == 23'b0);
    assign is_inf  = (e == 8'hff) && (f == 23'b0);
    assign is_nan  = (e == 8'hff) && (f != 23'b0);
    assign is_snan = is_nan && !f[22];

    function [4:0] clz23;
        input [22:0] v;
        integer i;
        begin
            clz23 = 5'd23;
            for (i = 22; i >= 0; i = i - 1)
                if (v[i] && (clz23 == 5'd23))
                    clz23 = 5'd22 - i[4:0];
        end
    endfunction

    reg signed [15:0] exp_r;
    reg [23:0]        sig_r;
    reg [4:0]         lz;
    reg [22:0]        shifted;

    always @(*) begin
        exp_r = 16'sd0;
        sig_r = 24'b0;
        if (e != 8'h00 && e != 8'hff) begin
            exp_r = {8'b0, e} - 16'sd127;
            sig_r = {1'b1, f};
        end else if (e == 8'h00 && f != 23'b0) begin
            lz      = clz23(f);
            shifted = f << lz;
            sig_r   = {1'b1, shifted[21:0], 1'b0};
            exp_r   = -16'sd127 - {11'b0, lz};
        end
    end

    assign exp = exp_r;
    assign sig = sig_r;
endmodule
