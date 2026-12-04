`timescale 1ns / 1ps
// Testbench for the VGA controller ALONE (VgaText.sv + FontRom.sv): measures
// what a monitor sees on the connector and checks it against the 640x480
// timing the design is built for.
//
//   pixel clock           25.000 MHz   (40 ns)
//   horizontal            800 clocks per line = 640 visible + 16 front porch
//                         + 96 sync + 48 back porch  -> 31.250 kHz
//   vertical              525 lines per frame = 480 visible + 10 front porch
//                         + 2 sync + 33 back porch   -> 59.52 Hz
//   both sync pulses      active low
//   colour                black whenever outside the visible area
//
// The industry-standard 640x480@60 mode uses the same counts with a
// 25.175 MHz clock (31.469 kHz, 59.94 Hz). This design runs 0.7 % slower
// because 25.000 MHz is what the PLL makes from the board's 100 MHz; the
// report prints that difference.
//
// The whole screen is filled with white cells, so "visible"
// is simply "RGB is not black". Everything else is counted from the three
// outputs a monitor gets - hsync, vsync, RGB - in pixel clocks and in
// simulation time.
//
// Pixel clock source
//   Vivado simulator: the same PLLE2_BASE settings as clockworks.v, fed with
//     100 MHz, so the measured pixel clock is the PLL model's output.
//     (Define TB_IDEAL_CLOCK to use a plain 40 ns clock instead.)
//   other simulators: a plain 40 ns clock.
//
// Signals for the waveform window (the first six are real numbers; in Vivado
// they show their value directly):
//   pixel_clk_MHz, hsync_kHz, vsync_Hz, pixel_period_ns, hsync_period_us, vsync_period_ms
//   pix_clk, vga_hs, vga_vs, vga_r, vga_g, vga_b, visible
//   h_pos   (pixel clocks since the start of the hsync pulse)
//   line_no (lines since the start of the vsync pulse)
//   h_total, h_sync, h_back, h_active, h_front    (pixel clocks)
//   v_total, v_sync, v_back, v_active, v_front    (lines)
//
// Runs for a little over three frames (about 55 ms of simulated time), prints
// a report and PASS / FAIL, then stops.
module tb_vga;

   // ------------------------------ pixel clock ---------------------------------
   wire pix_clk;
   wire pll_locked;
`ifdef XILINX_SIMULATOR
 `ifndef TB_IDEAL_CLOCK
  `define TB_USE_PLL
 `endif
`endif

`ifdef TB_USE_PLL
   reg  clk100 = 1'b0;
   always #5 clk100 = ~clk100;                       // board oscillator, 100 MHz
   wire clk_fb, clk_pll;
   // same settings as DESIGN/clockworks.v: VCO = 100 MHz * 8, output = VCO / 32
   PLLE2_BASE #(
      .BANDWIDTH("OPTIMIZED"),
      .CLKIN1_PERIOD(10.0),
      .DIVCLK_DIVIDE(1),
      .CLKFBOUT_MULT(8),
      .CLKOUT0_DIVIDE(32),
      .CLKOUT0_DUTY_CYCLE(0.5),
      .CLKOUT0_PHASE(0.0),
      .STARTUP_WAIT("FALSE")
   ) pll (
      .CLKIN1(clk100),
      .CLKFBIN(clk_fb),
      .CLKFBOUT(clk_fb),
      .CLKOUT0(clk_pll),
      .CLKOUT1(), .CLKOUT2(), .CLKOUT3(), .CLKOUT4(), .CLKOUT5(),
      .LOCKED(pll_locked),
      .PWRDWN(1'b0),
      .RST(1'b0)
   );
   BUFG bufg (.I(clk_pll), .O(pix_clk));
`else
   reg clk25 = 1'b0;
   always #20 clk25 = ~clk25;                        // 25 MHz
   assign pix_clk    = clk25;
   assign pll_locked = 1'b1;
`endif

   // reset until the clock is stable, then for 8 more pixel clocks
   reg [3:0] rst_cnt = 4'd0;
   wire      rst = (rst_cnt != 4'd8);
   always @(posedge pix_clk or negedge pll_locked) begin
      if (!pll_locked)  rst_cnt <= 4'd0;
      else if (rst)     rst_cnt <= rst_cnt + 4'd1;
   end

   // ------------------------------ device under test ---------------------------
   wire       vga_hs, vga_vs;
   wire [3:0] vga_r, vga_g, vga_b;
   wire [31:0] unused_rdata;

   VgaText dut (
      .clk_cpu(pix_clk), .rst_cpu(rst),
      .io_sel(1'b0), .io_offset(13'h0), .io_wrData(32'h0),
      .io_memRead(1'b0), .io_memWrite(1'b0), .io_mask(4'h0), .io_rdData(unused_rdata),
      .clk_vga(pix_clk), .rst_vga(rst), .vga_en(1'b1),
      .vga_hs(vga_hs), .vga_vs(vga_vs), .vga_r(vga_r), .vga_g(vga_g), .vga_b(vga_b)
   );

   // every cell = a space on a white background: the visible area is all white
   integer k;
   initial begin
      #1;
      for (k = 0; k < 2048; k = k + 1) dut.cells[k] = 32'hF020F020;
   end

   wire visible = (vga_r != 4'h0) || (vga_g != 4'h0) || (vga_b != 4'h0);

   // ------------------------------ time measurements ---------------------------
   real    pixel_period_ns = 0.0, hsync_period_us = 0.0, vsync_period_ms = 0.0;
   real    pixel_clk_MHz = 0.0, hsync_kHz = 0.0, vsync_Hz = 0.0;
   real    t_clk = 0.0, t_hs = 0.0, t_vs = 0.0;
   real    pix_min_ns = 1.0e9, pix_max_ns = 0.0;
   integer n_hs = 0, n_vs = 0;

   always @(posedge pix_clk) begin
      if (!rst) begin
         if (t_clk > 0.0) begin
            pixel_period_ns = $realtime - t_clk;
            pixel_clk_MHz   = 1000.0 / pixel_period_ns;
            if (pixel_period_ns < pix_min_ns) pix_min_ns = pixel_period_ns;
            if (pixel_period_ns > pix_max_ns) pix_max_ns = pixel_period_ns;
         end
         t_clk = $realtime;
      end
   end

   always @(negedge vga_hs) begin
      if (!rst) begin
         if (n_hs > 0) begin
            hsync_period_us = ($realtime - t_hs) / 1000.0;
            hsync_kHz       = 1000.0 / hsync_period_us;
         end
         t_hs = $realtime;
         n_hs = n_hs + 1;
      end
   end

   always @(negedge vga_vs) begin
      if (!rst) begin
         if (n_vs > 0) begin
            vsync_period_ms = ($realtime - t_vs) / 1.0e6;
            vsync_Hz        = 1000.0 / vsync_period_ms;
         end
         t_vs = $realtime;
         n_vs = n_vs + 1;
      end
   end

   // ------------------------------ counts in pixel clocks ----------------------
   reg     hs_q = 1'b1, vs_q = 1'b1, vis_q = 1'b0;
   integer clk_n = 0;                       // pixel clocks since reset
   integer h_pos = 0, line_no = 0;          // position, for the waveform
   // horizontal, measured on every line
   integer n_hs_fall = 0, n_hs_rise = 0, n_vis_start = 0, n_vis_end = 0;
   integer h_total = 0, h_sync = 0, h_back = 0, h_active = 0, h_front = 0;
   integer h_errors = 0, lines_checked = 0;
   // vertical, measured on every frame
   integer n_vs_fall = 0, n_vs_rise = 0, n_first_vis = 0, n_last_vis_end = 0;
   integer v_total = 0, v_sync = 0, v_back = 0, v_active = 0, v_front = 0;
   integer vis_lines = 0, frames_measured = 0, v_errors = 0;
   integer blank_errors = 0;                // colour seen while a sync pulse is active
   reg     line_has_vis = 1'b0, first_vis_seen = 1'b0;

   always @(posedge pix_clk) begin
      if (rst) begin
         clk_n <= 0;
      end else begin
         clk_n <= clk_n + 1;
         hs_q  <= vga_hs;
         vs_q  <= vga_vs;
         vis_q <= visible;
         h_pos <= (hs_q && !vga_hs) ? 0 : h_pos + 1;
         if (hs_q && !vga_hs) line_no <= line_no + 1;
         if (vs_q && !vga_vs) line_no <= 0;

         if (visible && (!vga_hs || !vga_vs)) blank_errors = blank_errors + 1;

         // ---- start of a visible run
         if (visible && !vis_q) begin
            n_vis_start = clk_n;
            h_back      = clk_n - n_hs_rise;
            line_has_vis = 1'b1;
            if (!first_vis_seen) begin
               first_vis_seen = 1'b1;
               n_first_vis    = clk_n;
            end
         end
         // ---- end of a visible run
         if (!visible && vis_q) begin
            n_vis_end      = clk_n;
            n_last_vis_end = clk_n;
            h_active       = clk_n - n_vis_start;
         end
         // ---- hsync
         if (!hs_q && vga_hs) begin                      // end of the pulse
            n_hs_rise = clk_n;
            h_sync    = clk_n - n_hs_fall;
         end
         if (hs_q && !vga_hs) begin                      // start of the pulse = end of a line
            if (n_hs_fall != 0) begin
               h_total = clk_n - n_hs_fall;
               if (line_has_vis) begin
                  h_front = clk_n - n_vis_end;
                  vis_lines = vis_lines + 1;
                  // check every visible line once the first full frame has started
                  if (frames_measured > 0 || n_vs_fall != 0) begin
                     lines_checked = lines_checked + 1;
                     if (h_total != 800 || h_sync != 96 || h_back != 48 || h_active != 640 || h_front != 16)
                        h_errors = h_errors + 1;
                  end
               end
            end
            n_hs_fall    = clk_n;
            line_has_vis = 1'b0;
         end
         // ---- vsync
         if (!vs_q && vga_vs) begin                      // end of the pulse
            n_vs_rise      = clk_n;
            first_vis_seen = 1'b0;
            vis_lines      = 0;
         end
         if (vs_q && !vga_vs) begin                      // start of the pulse = end of a frame
            if (n_vs_fall != 0 && h_total != 0) begin
               // vertical timing is in whole lines: divide the clock counts by the line length
               v_total  = (clk_n - n_vs_fall) / h_total;
               v_sync   = (n_vs_rise - n_vs_fall) / h_total;
               v_back   = (n_first_vis - n_vs_rise) / h_total;
               v_active = vis_lines;
               v_front  = (clk_n - n_last_vis_end) / h_total;
               frames_measured = frames_measured + 1;
               if (v_total != 525 || v_sync != 2 || v_back != 33 || v_active != 480 || v_front != 10)
                  v_errors = v_errors + 1;
            end
            n_vs_fall = clk_n;
         end
      end
   end

   // ------------------------------ report ----------------------------------------
   integer errors = 0;
   real    dev;

   task check_real(input [8*22:1] what, input real got, input real want, input real tol_percent);
      begin
         dev = (got - want) / want * 100.0;
         if (dev > tol_percent || dev < -tol_percent) begin
            errors = errors + 1;
            $display("  %s %10.4f   expected %10.4f   FAIL (%0.3f %%)", what, got, want, dev);
         end else
            $display("  %s %10.4f   expected %10.4f   ok", what, got, want);
      end
   endtask

   task check_int(input [8*22:1] what, input integer got, input integer want);
      begin
         if (got != want) begin
            errors = errors + 1;
            $display("  %s %10d   expected %10d   FAIL", what, got, want);
         end else
            $display("  %s %10d   expected %10d   ok", what, got, want);
      end
   endtask

   initial begin
`ifdef DUMP
      $dumpfile("tb_vga.vcd"); $dumpvars(1, tb_vga);
`endif
      wait (frames_measured == 2);                   // two complete frames measured
      repeat (4) @(posedge pix_clk);
      $display("VGA controller timing, measured at the connector");
`ifdef TB_USE_PLL
      $display("pixel clock source: PLLE2_BASE model, 100 MHz in");
`else
      $display("pixel clock source: ideal 40 ns clock");
`endif
      $display("--------------------------------------------------------------------");
      $display("Frequencies");
      check_real("pixel clock      [MHz]", pixel_clk_MHz,   25.0,          0.01);
      check_real("pixel period      [ns]", pixel_period_ns, 40.0,          0.01);
      check_real("horizontal       [kHz]", hsync_kHz,       31.25,         0.01);
      check_real("line period       [us]", hsync_period_us, 32.0,          0.01);
      check_real("vertical          [Hz]", vsync_Hz,        59.523809524,  0.01);
      check_real("frame period      [ms]", vsync_period_ms, 16.8,          0.01);
      $display("  pixel period min / max over the run: %0.4f / %0.4f ns", pix_min_ns, pix_max_ns);
      $display("Horizontal, in pixel clocks");
      check_int ("total per line        ", h_total,  800);
      check_int ("sync pulse (low)      ", h_sync,    96);
      check_int ("back porch            ", h_back,    48);
      check_int ("visible               ", h_active, 640);
      check_int ("front porch           ", h_front,   16);
      $display("Vertical, in lines");
      check_int ("total per frame       ", v_total,  525);
      check_int ("sync pulse (low)      ", v_sync,     2);
      check_int ("back porch            ", v_back,    33);
      check_int ("visible               ", v_active, 480);
      check_int ("front porch           ", v_front,   10);
      $display("Every line and frame");
      check_int ("visible lines checked ", lines_checked, 960);
      check_int ("lines, wrong timing   ", h_errors, 0);
      check_int ("frames, wrong timing  ", v_errors, 0);
      check_int ("colour during sync    ", blank_errors, 0);
      $display("--------------------------------------------------------------------");
      $display("Against the standard 640x480@60 mode (25.175 MHz, 31.469 kHz, 59.940 Hz):");
      $display("  pixel clock %0.2f %%, horizontal %0.2f %%, vertical %0.2f %%",
               (pixel_clk_MHz - 25.175) / 25.175 * 100.0,
               (hsync_kHz - 31.46875) / 31.46875 * 100.0,
               (vsync_Hz - 59.940476) / 59.940476 * 100.0);
      if (errors == 0) $display("VGA TIMING PASS");
      else             $display("VGA TIMING FAIL (%0d checks failed)", errors);
      $finish;
   end

   // safety net: stop if the frames never come
   initial begin
      #90_000_000;
      $display("VGA TIMING FAIL: no complete frames after 90 ms (frames_measured = %0d, hsync edges = %0d)", frames_measured, n_hs);
      $finish;
   end
endmodule
