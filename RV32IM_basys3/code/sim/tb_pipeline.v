`timescale 1ns / 1ps
// Testbench for the pipeline ALONE: the Processor (processor.v) and one
// Memory (memory.v), nothing else of the SoC. It runs the riscv-tests suites
// rv32ui (base integer instructions) and rv32um (multiply / divide), one test
// after another in a single simulation, and prints PASS or FAIL for each.
//
// The tests come from one data file, riscv_tests.hex (made by build_suite.py
// from the official riscv-tests sources): a slot of SLOT_WORDS words per test
// holding its name, its size and the program. For every test the bench
//   1. holds reset, clears the registers and the RAM, copies the program to
//      address 0
//   2. releases reset and waits until the processor halts (each test ends
//      with ECALL) or a timeout expires
//   3. reads the verdict from register gp (x3), as in the standard riscv-tests
//      environment: 1 = pass, otherwise (failing test case << 1) | 1
//
// Signals worth putting in the waveform window:
//   test_name   the running test, shown as text (radix: ASCII)
//   test_index, tests_passed, tests_failed, test_cycles
//   dut.F_pc, dut.FD_valid, dut.DE_valid, dut.EM_valid, dut.MW_valid
//   dut.D_stall, dut.E_stall, dut.E_takeJump     (the three hazard controls)
//   dut.W_wen, dut.W_rdId, dut.W_data            (register write-back)
//
// Vivado: set tb_pipeline as the simulation top and run; riscv_tests.hex must
// be a simulation source (setup.tcl adds it). Icarus Verilog:
//   iverilog -g2012 -o tb.vvp tb_pipeline.v ../../DESIGN/processor.v ../../DESIGN/memory.v
//   vvp tb.vvp            (in the folder that holds riscv_tests.hex)
module tb_pipeline;
   parameter SUITE_FILE  = "riscv_tests.hex";
   parameter SLOT_WORDS  = 2048;        // must match build_suite.py
   parameter HDR_WORDS   = 16;
   parameter MAX_TESTS   = 64;
   parameter RAM_WORDS   = 16384;       // 64 kB
   parameter TIMEOUT     = 200000;      // clocks per test

   // ---------------- clock, reset, device under test -------------------------
   reg clk = 1'b0, reset = 1'b1;
   always #20 clk = ~clk;               // 25 MHz, as on the board

   wire [31:0] imem_addr, imem_rdata, mem_addr, mem_rdata, mem_wdata;
   wire        imem_en, mem_read_signal, halted;
   wire [3:0]  mem_wmask;

   Processor #(.RESET_ADDR(32'h0)) dut (
      .clk(clk), .reset(reset),
      .imem_addr(imem_addr), .imem_en(imem_en), .imem_rdata(imem_rdata),
      .mem_addr(mem_addr), .mem_rdata(mem_rdata), .mem_read_signal(mem_read_signal),
      .mem_wdata(mem_wdata), .mem_wmask(mem_wmask),
      .halted(halted)
   );

   Memory #(.WORDS(RAM_WORDS), .INIT_FILE("")) ram (
      .clk(clk),
      .imem_addr(imem_addr), .imem_en(imem_en), .imem_rdata(imem_rdata),
      .mem_addr(mem_addr), .mem_rdata(mem_rdata), .mem_read_signal(mem_read_signal),
      .mem_wdata(mem_wdata), .mem_wmask(mem_wmask)
   );

   // ---------------- the packed test suite ------------------------------------
   reg [31:0] suite [0:MAX_TESTS*SLOT_WORDS-1];

   // ---------------- status, for the log and the waveform ---------------------
   reg [255:0] test_name = {32{8'h20}};
   integer     test_index = 0, tests_passed = 0, tests_failed = 0;
   integer     test_cycles = 0, total_cycles = 0, total_instr = 0;
   reg         test_running = 1'b0;
   reg [31:0]  gp;
   integer     i, base, size, n;

   always @(posedge clk) if (test_running) test_cycles <= test_cycles + 1;

   task run_test(input integer t);
      begin
         base = t * SLOT_WORDS;
         size = suite[base + 8];
         test_name = {suite[base], suite[base+1], suite[base+2], suite[base+3],
                      suite[base+4], suite[base+5], suite[base+6], suite[base+7]};
         test_index = t;

         // reset, clean registers and memory, load the program
         reset = 1'b1;
         @(negedge clk);
         for (i = 0; i < 32; i = i + 1) dut.RegisterBank[i] = 32'h0;
         for (i = 0; i < RAM_WORDS; i = i + 1) ram.MEM[i] = (i < size) ? suite[base + HDR_WORDS + i] : 32'h0;
         repeat (4) @(negedge clk);
         reset = 1'b0;
         test_cycles = 0;
         test_running = 1'b1;

         // run until ECALL halts the processor
         while (!halted && test_cycles < TIMEOUT) @(negedge clk);
         repeat (4) @(negedge clk);                 // let the last writes reach the registers
         test_running = 1'b0;
         gp = dut.RegisterBank[3];
         total_cycles = total_cycles + test_cycles;
         total_instr  = total_instr + dut.instret_q[31:0];

         if (!halted) begin
            tests_failed = tests_failed + 1;
            $display("FAIL  %s  TIMEOUT after %0d clocks, pc = 0x%08h, gp = %0d", test_name, test_cycles, dut.F_pc, gp);
         end else if (gp === 32'd1) begin
            tests_passed = tests_passed + 1;
            $display("PASS  %s  %6d clocks, %6d instructions", test_name, test_cycles, dut.instret_q[31:0]);
         end else begin
            tests_failed = tests_failed + 1;
            $display("FAIL  %s  test case %0d (gp = 0x%08h)", test_name, gp >> 1, gp);
         end
      end
   endtask

   initial begin
`ifdef DUMP
      $dumpfile("tb_pipeline.vcd"); $dumpvars(0, tb_pipeline);
`endif
      for (i = 0; i < MAX_TESTS * SLOT_WORDS; i = i + 1) suite[i] = 32'h0;
      $readmemh(SUITE_FILE, suite);
      if (suite[8] === 32'h0) begin
         $display("ERROR: %0s is missing or empty", SUITE_FILE);
         $finish;
      end
      $display("riscv-tests on the stand-alone pipeline (rv32ui + rv32um)");
      $display("---------------------------------------------------------------");
      n = 0;
      while (n < MAX_TESTS && suite[n * SLOT_WORDS + 8] !== 32'h0) begin
         run_test(n);
         n = n + 1;
      end
      $display("---------------------------------------------------------------");
      $display("%0d tests: %0d passed, %0d failed    (%0d clocks, %0d instructions)",
               n, tests_passed, tests_failed, total_cycles, total_instr);
      if (tests_failed == 0) $display("ALL TESTS PASSED");
      else                   $display("SOME TESTS FAILED");
      $finish;
   end
endmodule
