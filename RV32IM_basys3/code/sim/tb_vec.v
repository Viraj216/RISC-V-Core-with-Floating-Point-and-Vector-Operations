`timescale 1ns / 1ps
// Vector checks: lane add, a 4-word load and store, forwarding from a load
// into vadd.vv, integer registers left intact, and cycle counts.
// One vadd.vv must take fewer cycles than four scalar adds, and
// vld/vld/vadd/vmv must take fewer cycles than four scalar load-add pairs.
module tb_vec;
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

   always @(posedge clk) begin
      if (imem_en) imem_q <= mem[imem_addr[9:2]];
      if (mem_read_signal) dmem_q <= mem[mem_addr[9:2]];
      if (mem_wmask[0]) mem[mem_addr[9:2]][ 7: 0] <= mem_wdata[ 7: 0];
      if (mem_wmask[1]) mem[mem_addr[9:2]][15: 8] <= mem_wdata[15: 8];
      if (mem_wmask[2]) mem[mem_addr[9:2]][23:16] <= mem_wdata[23:16];
      if (mem_wmask[3]) mem[mem_addr[9:2]][31:24] <= mem_wdata[31:24];
   end

   function [31:0] rtype;
      input [6:0] f7;
      input [4:0] rs2, rs1, rd;
      input [2:0] f3;
      input [6:0] op;
      begin
         rtype = {f7, rs2, rs1, f3, rd, op};
      end
   endfunction

   function [31:0] itype;
      input [11:0] imm;
      input [4:0] rs1, rd;
      input [2:0] f3;
      input [6:0] op;
      begin
         itype = {imm, rs1, f3, rd, op};
      end
   endfunction

   localparam [6:0] OP     = 7'b0110011;
   localparam [6:0] OPIMM  = 7'b0010011;
   localparam [6:0] LOAD   = 7'b0000011;
   localparam [6:0] SYSTEM = 7'b1110011;
   localparam [6:0] CUSTOM = 7'b0001011;

   integer pc, guard, errs;
   initial begin
      for (pc = 0; pc < 256; pc = pc + 1) mem[pc] = 32'b0;
      mem[64] = 32'd1;  mem[65] = 32'd2;  mem[66] = 32'd3;  mem[67] = 32'd4;
      mem[68] = 32'd10; mem[69] = 32'd20; mem[70] = 32'd30; mem[71] = 32'd40;
      pc = 0;
      // x1, x2, x3 point at A, B, and the store destination
      mem[pc] = itype(12'h100, 5'd0, 5'd1, 3'b000, OPIMM); pc = pc + 1;
      mem[pc] = itype(12'h110, 5'd0, 5'd2, 3'b000, OPIMM); pc = pc + 1;
      mem[pc] = itype(12'h120, 5'd0, 5'd3, 3'b000, OPIMM); pc = pc + 1;
      // four scalar adds
      mem[pc] = itype(12'hC00, 5'd0, 5'd10, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd9, 5'd8, 5'd8, 3'b000, OP); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd9, 5'd8, 5'd8, 3'b000, OP); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd9, 5'd8, 5'd8, 3'b000, OP); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd9, 5'd8, 5'd8, 3'b000, OP); pc = pc + 1;
      mem[pc] = itype(12'hC00, 5'd0, 5'd11, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0100000, 5'd10, 5'd11, 5'd12, 3'b000, OP); pc = pc + 1;
      // vld / vld / vadd / vmv
      mem[pc] = itype(12'hC00, 5'd0, 5'd13, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd0, 5'd1, 5'd1, 3'b001, CUSTOM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd0, 5'd2, 5'd2, 3'b001, CUSTOM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd2, 5'd1, 5'd3, 3'b000, CUSTOM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd3, 5'd0, 5'd4, 3'b011, CUSTOM); pc = pc + 1;
      mem[pc] = itype(12'hC00, 5'd0, 5'd14, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0100000, 5'd13, 5'd14, 5'd15, 3'b000, OP); pc = pc + 1;
      // one vadd, then a use of its result
      mem[pc] = itype(12'hC00, 5'd0, 5'd16, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd2, 5'd1, 5'd4, 3'b000, CUSTOM); pc = pc + 1;
      mem[pc] = itype(12'hC00, 5'd0, 5'd17, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0100000, 5'd16, 5'd17, 5'd18, 3'b000, OP); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd4, 5'd4, 5'd5, 3'b000, CUSTOM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd5, 5'd0, 5'd29, 3'b011, CUSTOM); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd3, 5'd3, 5'd0, 3'b010, CUSTOM); pc = pc + 1;
      // four scalar load-add pairs, the same eight words
      mem[pc] = itype(12'hC00, 5'd0, 5'd19, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = itype(12'h000, 5'd1, 5'd21, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = itype(12'h000, 5'd2, 5'd22, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd22, 5'd21, 5'd23, 3'b000, OP); pc = pc + 1;
      mem[pc] = itype(12'h004, 5'd1, 5'd21, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = itype(12'h004, 5'd2, 5'd22, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd22, 5'd21, 5'd24, 3'b000, OP); pc = pc + 1;
      mem[pc] = itype(12'h008, 5'd1, 5'd21, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = itype(12'h008, 5'd2, 5'd22, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd22, 5'd21, 5'd25, 3'b000, OP); pc = pc + 1;
      mem[pc] = itype(12'h00C, 5'd1, 5'd21, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = itype(12'h00C, 5'd2, 5'd22, 3'b010, LOAD); pc = pc + 1;
      mem[pc] = rtype(7'b0, 5'd22, 5'd21, 5'd26, 3'b000, OP); pc = pc + 1;
      mem[pc] = itype(12'hC00, 5'd0, 5'd27, 3'b010, SYSTEM); pc = pc + 1;
      mem[pc] = rtype(7'b0100000, 5'd19, 5'd27, 5'd28, 3'b000, OP); pc = pc + 1;
      mem[pc] = itype(12'h001, 5'd1, 5'd5, 3'b000, OPIMM); pc = pc + 1;
      mem[pc] = 32'h00100073; // ebreak

      repeat (4) @(posedge clk);
      reset = 0;
      guard = 0;
      while (!halted && guard < 800) begin
         @(posedge clk);
         guard = guard + 1;
      end
      @(posedge clk);
      errs = 0;
      if (!halted) begin
         $display("FAIL did not halt");
         errs = errs + 1;
      end
      if (mem[72] !== 32'd11 || mem[73] !== 32'd22 || mem[74] !== 32'd33 || mem[75] !== 32'd44) begin
         $display("FAIL store %0d %0d %0d %0d", mem[72], mem[73], mem[74], mem[75]);
         errs = errs + 1;
      end
      if (dut.RegisterBank[4] !== 32'd11) begin
         $display("FAIL vmv lane0 %0d", dut.RegisterBank[4]);
         errs = errs + 1;
      end
      if (dut.RegisterBank[29] !== 32'd22) begin
         $display("FAIL forward vadd %0d", dut.RegisterBank[29]);
         errs = errs + 1;
      end
      if (dut.RegisterBank[23] !== 32'd11 || dut.RegisterBank[24] !== 32'd22 ||
          dut.RegisterBank[25] !== 32'd33 || dut.RegisterBank[26] !== 32'd44) begin
         $display("FAIL scalar pairs %0d %0d %0d %0d", dut.RegisterBank[23], dut.RegisterBank[24],
                  dut.RegisterBank[25], dut.RegisterBank[26]);
         errs = errs + 1;
      end
      if (dut.RegisterBank[1] !== 32'h100 || dut.RegisterBank[2] !== 32'h110 ||
          dut.RegisterBank[3] !== 32'h120 || dut.RegisterBank[5] !== 32'h101) begin
         $display("FAIL integer regs x1=%h x2=%h x3=%h x5=%h", dut.RegisterBank[1],
                  dut.RegisterBank[2], dut.RegisterBank[3], dut.RegisterBank[5]);
         errs = errs + 1;
      end
      if (!(dut.RegisterBank[18] < dut.RegisterBank[12])) begin
         $display("FAIL vadd cycles %0d not below four adds %0d",
                  dut.RegisterBank[18], dut.RegisterBank[12]);
         errs = errs + 1;
      end
      if (!(dut.RegisterBank[15] < dut.RegisterBank[28])) begin
         $display("FAIL vector sequence %0d not below scalar pairs %0d",
                  dut.RegisterBank[15], dut.RegisterBank[28]);
         errs = errs + 1;
      end
      if (errs == 0) begin
         $display("tb_vec PASS  vadd=%0d four_adds=%0d  vec_seq=%0d scalar_pairs=%0d",
                  dut.RegisterBank[18], dut.RegisterBank[12],
                  dut.RegisterBank[15], dut.RegisterBank[28]);
      end else $display("tb_vec FAIL %0d", errs);
      $finish;
   end
endmodule
