`timescale 1ns / 1ps
// Direct checks of the FPU against vectors in fp_vectors.txt.
// Line: op rm a b result flags check_flags
module tb_fpu;
    reg clk = 0;
    reg reset = 1;
    reg start = 0;
    reg [31:0] a, b;
    reg [4:0] op;
    reg [2:0] rm;
    wire [31:0] result, fast_result;
    wire [4:0] flags, fast_flags;
    wire done;

    fpu dut (
        .clk(clk), .reset(reset), .start(start),
        .a(a), .b(b), .op(op), .rm(rm),
        .result(result), .flags(flags), .done(done),
        .fast_result(fast_result), .fast_flags(fast_flags)
    );

    always #5 clk = ~clk;

    integer fd, r, n, fails, code;
    reg [31:0] va, vb, vres;
    reg [31:0] vflags;
    reg [31:0] vop, vrm, vcheck;
    reg slow;

    task run_slow;
        begin
            // Hold start through the capturing edge. The FPU samples it there.
            @(negedge clk);
            start = 1;
            @(posedge clk);
            @(negedge clk);
            start = 0;
            // add/sub: two more rising edges until done; mul/cvt: one.
            if (op == 5'd0 || op == 5'd1) begin
                @(posedge clk);
                @(posedge clk);
            end else begin
                @(posedge clk);
            end
            @(negedge clk);
            if (!done) begin
                $display("FAIL op %0d not done a=%h b=%h lat=%0d", op, a, b, dut.lat);
                fails = fails + 1;
            end else if (result !== vres || ((vcheck != 0) && (flags !== vflags[4:0]))) begin
                $display("FAIL slow op %0d rm %0d a=%h b=%h got %h flags %h exp %h flags %h",
                         op, rm, a, b, result, flags, vres, vflags[4:0]);
                fails = fails + 1;
            end
            @(posedge clk); // lat returns to 0
        end
    endtask

    initial begin
        fails = 0;
        n = 0;
        a = 0; b = 0; op = 0; rm = 0;
        repeat (4) @(posedge clk);
        reset = 0;
        @(posedge clk);
        fd = $fopen("fp_vectors.txt", "r");
        if (fd == 0) begin
            $display("FAIL cannot open fp_vectors.txt");
            $finish;
        end
        code = $fscanf(fd, "%h %h %h %h %h %h %h\n", vop, vrm, va, vb, vres, vflags, vcheck);
        while (code == 7) begin
                n = n + 1;
                op = vop[4:0];
                rm = vrm[2:0];
                a  = va;
                b  = vb;
                slow = (op <= 5'd2) || (op >= 5'd8);
                if (slow) run_slow;
                else begin
                    #1;
                    if (fast_result !== vres || ((vcheck != 0) && (fast_flags !== vflags[4:0]))) begin
                        $display("FAIL fast op %0d a=%h b=%h got %h/%h exp %h/%h",
                                 op, a, b, fast_result, fast_flags, vres, vflags[4:0]);
                        fails = fails + 1;
                    end
                end
            code = $fscanf(fd, "%h %h %h %h %h %h %h\n", vop, vrm, va, vb, vres, vflags, vcheck);
        end
        $fclose(fd);
        if (fails == 0)
            $display("tb_fpu PASS %0d vectors", n);
        else
            $display("tb_fpu_unit FAIL %0d / %0d", fails, n);
        $finish;
    end
endmodule
