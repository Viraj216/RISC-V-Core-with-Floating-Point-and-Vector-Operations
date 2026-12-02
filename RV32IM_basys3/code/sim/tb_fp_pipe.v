`timescale 1ns / 1ps
// Pipeline checks: FLW/FADD/FSW, a load-use stall, FP forwarding,
// sticky fflags, and dynamic versus static rounding.
module tb_fp_pipe;
    reg clk = 0;
    reg reset = 1;
    always #5 clk = ~clk;

    wire [31:0] imem_addr, mem_addr, mem_wdata, imem_rdata, mem_rdata;
    wire        imem_en, mem_read_signal, halted;
    wire [3:0]  mem_wmask;

    Processor dut (
        .clk(clk), .reset(reset),
        .imem_addr(imem_addr), .imem_en(imem_en), .imem_rdata(imem_rdata),
        .mem_addr(mem_addr), .mem_rdata(mem_rdata), .mem_read_signal(mem_read_signal),
        .mem_wdata(mem_wdata), .mem_wmask(mem_wmask), .halted(halted)
    );

    reg [31:0] mem [0:255];
    reg [31:0] imem_q, dmem_q;
    assign imem_rdata = imem_q;
    assign mem_rdata  = dmem_q;

    integer k;
    initial begin
        for (k = 0; k < 256; k = k + 1) mem[k] = 32'b0;
        // code
        mem[ 0] = 32'h10000093; // addi x1, x0, 0x100
        mem[ 1] = 32'h0000a087; // flw  f1, 0(x1)
        mem[ 2] = 32'h0040a107; // flw  f2, 4(x1)
        mem[ 3] = 32'h002081d3; // fadd.s f3, f1, f2
        mem[ 4] = 32'h0030a427; // fsw  f3, 8(x1)
        mem[ 5] = 32'h0000a207; // flw  f4, 0(x1)
        mem[ 6] = 32'h004202d3; // fadd.s f5, f4, f4   load-use
        mem[ 7] = 32'h0050a627; // fsw  f5, 12(x1)
        mem[ 8] = 32'h00208353; // fadd.s f6, f1, f2
        mem[ 9] = 32'h001303d3; // fadd.s f7, f6, f1   forward f6
        mem[10] = 32'h0070a827; // fsw  f7, 16(x1)
        mem[11] = 32'h7f8001b7; // lui  x3, 0x7f800    +inf
        mem[12] = 32'hf0018453; // fmv.w.x f8, x3
        mem[13] = 32'h088404d3; // fsub.s f9, f8, f8   invalid
        mem[14] = 32'hf0000553; // fmv.w.x f10, x0
        mem[15] = 32'h108505d3; // fmul.s f11, f10, f8 invalid
        mem[16] = 32'h00102273; // csrrs x4, fflags, x0
        mem[17] = 32'h00300293; // addi x5, x0, 3      RUP
        mem[18] = 32'h00229073; // csrrw x0, frm, x5
        mem[19] = 32'h01c0a607; // flw  f12, 28(x1)    2^-24
        mem[20] = 32'h00c0f6d3; // fadd.s f13, f1, f12, dyn
        mem[21] = 32'h00d0aa27; // fsw  f13, 20(x1)
        mem[22] = 32'h00c08753; // fadd.s f14, f1, f12, rne
        mem[23] = 32'h00e0ac27; // fsw  f14, 24(x1)
        mem[24] = 32'h00100073; // ebreak
        mem[64] = 32'h3f800000; // 1.0
        mem[65] = 32'h40000000; // 2.0
        mem[71] = 32'h33800000; // 2^-24
    end

    always @(posedge clk) begin
        if (imem_en) imem_q <= mem[imem_addr[9:2]];
        if (mem_read_signal) dmem_q <= mem[mem_addr[9:2]];
        if (mem_wmask[0]) mem[mem_addr[9:2]][ 7: 0] <= mem_wdata[ 7: 0];
        if (mem_wmask[1]) mem[mem_addr[9:2]][15: 8] <= mem_wdata[15: 8];
        if (mem_wmask[2]) mem[mem_addr[9:2]][23:16] <= mem_wdata[23:16];
        if (mem_wmask[3]) mem[mem_addr[9:2]][31:24] <= mem_wdata[31:24];
    end

    integer guard;
    initial begin
        repeat (4) @(posedge clk);
        reset = 0;
        guard = 0;
        while (!halted && guard < 400) begin
            @(posedge clk);
            guard = guard + 1;
        end
        if (!halted) begin
            $display("FAIL pipeline did not halt");
            $finish;
        end
        // one more edge so the ebreak's predecessor store is visible
        @(posedge clk);
        if (mem[66] !== 32'h40400000) $display("FAIL fadd 1+2 got %h", mem[66]);
        else if (mem[67] !== 32'h40000000) $display("FAIL load-use got %h", mem[67]);
        else if (mem[68] !== 32'h40800000) $display("FAIL forward got %h", mem[68]);
        else if (dut.RegisterBank[4] !== 32'h00000010) $display("FAIL fflags x4=%h", dut.RegisterBank[4]);
        else if (mem[69] !== 32'h3f800001) $display("FAIL dynamic rup got %h", mem[69]);
        else if (mem[70] !== 32'h3f800000) $display("FAIL static rne got %h", mem[70]);
        else if (dut.fcsr !== 8'h71) $display("FAIL fcsr=%h", dut.fcsr);
        else $display("tb_fp_pipe PASS");
        $finish;
    end
endmodule
