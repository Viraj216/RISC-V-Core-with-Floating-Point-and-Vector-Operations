// EX-stage floating-point unit for the RV32F subset.
// Compare and bit moves are combinational. Add, subtract, multiply, and
// integer/float conversion take several cycles: the wrapper captures the
// operands on `start` and raises `done` on the completion cycle, matching
// the integer multiplier (the result is stable while `done` is high).
//   add / sub : 4 cycles in EX, including the completion cycle
//   mul / cvt : 3 cycles in EX, including the completion cycle
module fpu (
    input             clk,
    input             reset,
    input             start,
    input      [31:0] a,
    input      [31:0] b,
    input      [4:0]  op,
    input      [2:0]  rm,
    output reg [31:0] result,
    output reg [4:0]  flags,
    output            done,
    output     [31:0] fast_result,
    output     [4:0]  fast_flags
);
`include "fp_pkg.vh"

    reg [31:0] a_q, b_q;
    reg [4:0]  op_q;
    reg [2:0]  rm_q;
    reg [2:0]  lat;

    wire add_op = (op == FPOP_ADD) || (op == FPOP_SUB);
    wire [31:0] ax = (lat == 3'd0) ? a : a_q;
    wire [31:0] bx = (lat == 3'd0) ? b : b_q;
    wire [4:0]  ox = (lat == 3'd0) ? op : op_q;
    wire [2:0]  rx = (lat == 3'd0) ? rm : rm_q;

    wire [31:0] add_y, mul_y, cvt_y;
    wire [4:0]  add_f, mul_f, cvt_f;

    fp_add u_add (
        .a(ax), .b(bx), .sub(ox == FPOP_SUB), .rm(rx),
        .result(add_y), .flags(add_f)
    );
    fp_mul u_mul (
        .a(ax), .b(bx), .rm(rx),
        .result(mul_y), .flags(mul_f)
    );
    fp_cvt u_cvt (
        .a(ax), .b(bx), .op(ox), .rm(rx),
        .result(cvt_y), .flags(cvt_f)
    );

    wire [31:0] combo_y = (ox == FPOP_ADD || ox == FPOP_SUB) ? add_y :
                          (ox == FPOP_MUL) ? mul_y : cvt_y;
    wire [4:0]  combo_f = (ox == FPOP_ADD || ox == FPOP_SUB) ? add_f :
                          (ox == FPOP_MUL) ? mul_f : cvt_f;

    assign fast_result = cvt_y;
    assign fast_flags  = cvt_f;
    assign done        = (lat == 3'd1);

    always @(posedge clk) begin
        if (reset) begin
            lat    <= 3'd0;
            result <= 32'b0;
            flags  <= 5'b0;
        end else if (start && lat == 3'd0) begin
            a_q    <= a;
            b_q    <= b;
            op_q   <= op;
            rm_q   <= rm;
            lat    <= add_op ? 3'd3 : 3'd2;
        end else if (lat > 3'd1) begin
            result <= combo_y;
            flags  <= combo_f;
            lat    <= lat - 3'd1;
        end else begin
            lat <= 3'd0;
        end
    end
endmodule
