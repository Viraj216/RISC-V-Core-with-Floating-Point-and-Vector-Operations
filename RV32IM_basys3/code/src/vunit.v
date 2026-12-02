// Four-lane integer vector unit.
// vadd.vv is combinational. vld.v and vst.v take 6 cycles in EX:
// the first cycle only captures operands (the instruction already in MEM
// may still own the data port), then four memory beats, then a completion
// cycle on which `done` is high.
module vunit (
    input             clk,
    input             reset,
    input             start,
    input             is_load,
    input      [31:0] addr,
    input      [127:0] vs1,
    input      [127:0] vs2,
    input      [31:0] mem_rdata,
    output     [127:0] add_result,
    output     [127:0] load_result,
    output            done,
    output            owns,
    output     [31:0] mem_addr,
    output     [31:0] mem_wdata,
    output     [3:0]  mem_wmask,
    output            mem_read
);
   assign add_result = {
      vs1[127:96] + vs2[127:96],
      vs1[ 95:64] + vs2[ 95:64],
      vs1[ 63:32] + vs2[ 63:32],
      vs1[ 31: 0] + vs2[ 31: 0]
   };

   reg        active;
   reg        load_q;
   reg  [2:0] phase;
   reg [31:0] base;
   reg [127:0] src;
   reg [31:0] lane0, lane1, lane2;

   always @(posedge clk) begin
      if (reset) begin
         active <= 1'b0;
         phase  <= 3'd0;
      end else if (start && !active) begin
         active <= 1'b1;
         phase  <= 3'd1;
         load_q <= is_load;
         base   <= {addr[31:2], 2'b0};
         src    <= vs2;
      end else if (active) begin
         if (phase == 3'd5) begin
            active <= 1'b0;
            phase  <= 3'd0;
         end else begin
            phase <= phase + 3'd1;
            if (load_q && phase == 3'd2) lane0 <= mem_rdata;
            if (load_q && phase == 3'd3) lane1 <= mem_rdata;
            if (load_q && phase == 3'd4) lane2 <= mem_rdata;
         end
      end
   end

   assign done = active && (phase == 3'd5);
   assign owns = active && (phase >= 3'd1) && (phase <= 3'd4);

   wire [31:0] beat = (phase == 3'd1) ? 32'd0  :
                      (phase == 3'd2) ? 32'd4  :
                      (phase == 3'd3) ? 32'd8  : 32'd12;
   assign mem_addr  = base + beat;
   assign mem_read  = owns && load_q;
   assign mem_wmask = (owns && !load_q) ? 4'b1111 : 4'b0000;
   assign mem_wdata = (phase == 3'd1) ? src[31:0] :
                      (phase == 3'd2) ? src[63:32] :
                      (phase == 3'd3) ? src[95:64] : src[127:96];
   // Lane 3 is the word the memory is returning during the completion cycle.
   assign load_result = {mem_rdata, lane2, lane1, lane0};
endmodule
