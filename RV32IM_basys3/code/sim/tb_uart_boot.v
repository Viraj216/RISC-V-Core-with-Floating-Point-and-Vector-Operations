`timescale 1ns / 1ps
// UART_BOOT = 1. Bit-bang a length-prefixed image into RXD.
// A bad checksum must leave the CPU in reset. A good frame, fetched from
// address 0, writes the LEDs and executes ebreak.
module tb_uart_boot;
   reg CLK = 0, RESET = 1, RXD = 1;
   wire [15:0] LEDS; wire TXD;
   wire [3:0] VGA_R, VGA_G, VGA_B; wire VGA_HS, VGA_VS;
   wire SD_CS, SD_MOSI, SD_SCK;

   SOC #(
      .BOOT_FROM_SD(0),
      .UART_BOOT(1),
      .RAM_INIT("")
   ) dut (
      .CLK(CLK), .RESET(RESET), .LEDS(LEDS), .SW(16'h0), .BTN(4'h0), .RXD(RXD), .TXD(TXD),
      .VGA_R(VGA_R), .VGA_G(VGA_G), .VGA_B(VGA_B), .VGA_HS(VGA_HS), .VGA_VS(VGA_VS),
      .SD_CS(SD_CS), .SD_MOSI(SD_MOSI), .SD_MISO(1'b1), .SD_SCK(SD_SCK));

   always #20 CLK = ~CLK;

   localparam integer BIT = 217; // 25 MHz / 115200

   reg [31:0] prog [0:3];
   reg [7:0]  image [0:15];
   integer i, b, errs;
   reg [7:0] sum;
   reg [31:0] first_fetch;

   task uart_byte;
      input [7:0] data;
      integer k;
      begin
         RXD = 0;
         repeat (BIT) @(posedge CLK);
         for (k = 0; k < 8; k = k + 1) begin
            RXD = data[k];
            repeat (BIT) @(posedge CLK);
         end
         RXD = 1;
         repeat (BIT) @(posedge CLK);
      end
   endtask

   task send_frame;
      input [7:0] csum;
      begin
         uart_byte(8'h4C);
         uart_byte(8'd16);
         uart_byte(8'd0);
         uart_byte(8'd0);
         uart_byte(8'd0);
         for (b = 0; b < 16; b = b + 1) uart_byte(image[b]);
         uart_byte(csum);
      end
   endtask

   initial begin
      errs = 0;
      prog[0] = 32'h004000B7; // lui  x1, 0x400
      prog[1] = 32'h00500113; // addi x2, x0, 5
      prog[2] = 32'h0020A223; // sw   x2, 4(x1)   -> LEDs at 0x400004
      prog[3] = 32'h00100073; // ebreak
      sum = 0;
      for (i = 0; i < 4; i = i + 1) begin
         image[4*i+0] = prog[i][7:0];
         image[4*i+1] = prog[i][15:8];
         image[4*i+2] = prog[i][23:16];
         image[4*i+3] = prog[i][31:24];
         sum = sum ^ prog[i][7:0] ^ prog[i][15:8] ^ prog[i][23:16] ^ prog[i][31:24];
      end

      #130 RESET = 0;
      repeat (40) @(posedge CLK);
      if (dut.cpu_reset !== 1'b1) begin
         $display("FAIL cpu not held before the image");
         errs = errs + 1;
      end

      send_frame(sum ^ 8'hFF);
      repeat (2000) @(posedge CLK);
      if (dut.halted !== 1'b0 || dut.cpu_reset !== 1'b1) begin
         $display("FAIL bad checksum released the CPU halted=%b reset=%b leds=%h",
                  dut.halted, dut.cpu_reset, LEDS);
         errs = errs + 1;
      end
      if (LEDS !== 16'h00E0) begin
         $display("FAIL error status leds=%h", LEDS);
         errs = errs + 1;
      end

      first_fetch = 32'hFFFFFFFF;
      fork
         begin
            send_frame(sum);
         end
         begin : watch
            @(negedge dut.cpu_reset);
            @(posedge CLK);
            first_fetch = dut.imem_addr;
         end
         begin
            repeat (22 * 10 * BIT) @(posedge CLK);
            disable watch;
         end
      join

      repeat (100) @(posedge CLK);
      if (first_fetch !== 32'h0) begin
         $display("FAIL first fetch %h", first_fetch);
         errs = errs + 1;
      end
      if (dut.halted !== 1'b1 || LEDS !== 16'h0005) begin
         $display("FAIL good frame halted=%b leds=%h state=%h", dut.halted, LEDS, dut.ld_state);
         errs = errs + 1;
      end

      if (errs == 0) $display("tb_uart_boot PASS");
      else $display("tb_uart_boot FAIL %0d", errs);
      $finish;
   end
endmodule
