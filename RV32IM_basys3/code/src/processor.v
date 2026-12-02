// RV32IMF processor, 5-stage pipeline (IF, ID, EX, MEM, WB).
// The F subset is single-precision add, subtract, multiply, compare,
// integer/float conversion, FLW/FSW, and FMV, plus fcsr/frm/fflags.
// custom-0 adds four-lane integer vectors: vadd.vv, vld.v, vst.v, vmv.x.v.
//
// The decoder, immediates, ALU, branch comparator and the
// load / store alignment are the scaffold's own expressions, moved into the
// stage where they are needed; what is new is the pipeline around them:
//
//   IF   F_pc addresses the instruction memory (synchronous read)
//   ID   FD_*: instruction word on imem_rdata, register read, hazard check
//   EX   DE_*: ALU, branch/jump decision, multiply/divide, CSR read
//   MEM  EM_*: data memory / IO request (synchronous read)
//   WB   MW_*: load alignment, register write
//
// Hazards
//   - data: results are forwarded to EX from MEM (EM_result) and from WB
//     (W_data); the register file is bypassed in ID for the value being
//     written in the same cycle.
//   - load-use: load data only exists in WB, so an instruction that needs the
//     result of the load directly ahead of it waits one cycle in ID.
//   - control: branches and jumps are decided in EX (predict not-taken). A
//     taken one redirects the fetch in the same cycle and kills the one
//     wrong-path instruction in ID: 1 cycle penalty.
//   - multiply (3 cycles in EX) and divide (35 cycles in EX) hold IF/ID/EX
//     until the result is ready.
//
// Memory interface: two ports with the scaffold's signal names. Both are
// "address now, data next clock" (block RAM); there are no wait states.
//   instruction port: imem_addr / imem_en / imem_rdata
//                     (imem_rdata must hold its value while imem_en = 0)
//   data port:        mem_addr / mem_read_signal / mem_rdata,
//                     mem_wdata / mem_wmask (byte lanes already aligned)
//
// SYSTEM instructions: ECALL / EBREAK stop the processor (as in the scaffold;
// `halted` goes high). CSR instructions read the cycle and instret counters
// (rdcycle[h], rdinstret[h], used by EXAMPLES/perf.S); other CSRs read 0 and
// CSR writes are ignored. FENCE is a no-op. There are no traps or interrupts.
module Processor #(
    parameter [31:0] RESET_ADDR = 32'h0
) (
    input         clk,
    input         reset,            // active high, synchronous
    // instruction port
    output [31:0] imem_addr,
    output        imem_en,
    input  [31:0] imem_rdata,
    // data port
    output [31:0] mem_addr,
    input  [31:0] mem_rdata,
    output        mem_read_signal,
    output [31:0] mem_wdata,
    output [3:0]  mem_wmask,
    output        halted
);

   localparam [31:0] NOP = 32'h00000013;   // addi x0,x0,0
`include "fp_pkg.vh"
`include "v_pkg.vh"

//---------------------------- pipeline control -------------------------------
   wire E_stall;        // EX is waiting for the multiplier / divider
   wire D_stall;        // ID is waiting for a load (load-use hazard)
   wire E_takeJump;     // EX redirects the fetch
   wire [31:0] E_jumpTarget;
   reg  halt_q;
   assign halted = halt_q;

   wire E_halt;         // ECALL / EBREAK in EX
   wire F_hold = E_stall | D_stall | halt_q;   // IF and ID keep their contents

//------------------------------- IF ------------------------------------------
   reg [31:0] F_pc;                 // address of the next sequential fetch
   reg [31:0] FD_pc;                // address of the instruction now in ID
   reg        FD_valid;

   assign imem_addr = E_takeJump ? E_jumpTarget : F_pc;
   assign imem_en   = !F_hold;

   always @(posedge clk) begin
      if (reset) begin
         F_pc     <= RESET_ADDR;
         FD_valid <= 1'b0;
      end else if (!F_hold) begin
         F_pc     <= imem_addr + 4;
         FD_pc    <= imem_addr;
         FD_valid <= 1'b1;
      end
   end

//------------------------------- ID ------------------------------------------
   wire [31:0] FD_instr = imem_rdata;

   wire [4:0] D_rs1Id = FD_instr[19:15];
   wire [4:0] D_rs2Id = FD_instr[24:20];

   // which source registers does this instruction really read?
   wire D_isReg    = (FD_instr[6:2] == 5'b01100);
   wire D_isBranch = (FD_instr[6:2] == 5'b11000);
   wire D_isStore  = (FD_instr[6:2] == 5'b01000);
   wire D_isJAL    = (FD_instr[6:2] == 5'b11011);
   wire D_isAUIPC  = (FD_instr[6:2] == 5'b00101);
   wire D_isLUI    = (FD_instr[6:2] == 5'b01101);
   wire D_isFpLoad = (FD_instr[6:2] == 5'b00001) && (FD_instr[14:12] == 3'b010);
   wire D_isFpStore= (FD_instr[6:2] == 5'b01001) && (FD_instr[14:12] == 3'b010);
   wire D_isOpFp   = (FD_instr[6:2] == 5'b10100);
   wire [6:0] D_f7 = FD_instr[31:25];
   // FCVT.S.* and FMV.W.X take an integer rs1. Other OP-FP ops do not.
   wire D_fpFromInt = D_isOpFp && (D_f7 == 7'b1101000 || D_f7 == 7'b1111000);
   // FCVT.* and FMV.* use rs2 as a format selector, not an FP register.
   wire D_fpNoRs2 = D_isOpFp && (D_f7 == 7'b1100000 || D_f7 == 7'b1101000 ||
                                 D_f7 == 7'b1110000 || D_f7 == 7'b1111000);
   wire D_isVec = (FD_instr[6:2] == 5'b00010);
   // vld.v and vst.v read an integer address. vadd.vv and vmv.x.v do not.
   wire D_vecIntRs1 = D_isVec && (FD_instr[14:12] == VOP_LD || FD_instr[14:12] == VOP_ST);
   wire D_readsRs1 = !(D_isJAL | D_isAUIPC | D_isLUI | (D_isOpFp & !D_fpFromInt) |
                       (D_isVec & !D_vecIntRs1));
   wire D_readsRs2 = D_isReg | D_isBranch | D_isStore;
   wire D_readsFpRs1 = D_isOpFp & !D_fpFromInt;
   wire D_readsFpRs2 = D_isFpStore | (D_isOpFp & !D_fpNoRs2);

   // register bank (32 x 32, asynchronous read -> distributed RAM)
   reg [31:0] RegisterBank [0:31];
   integer i;
   initial begin
      for (i = 0; i < 32; i = i + 1) RegisterBank[i] = 0;
   end

   wire        W_wen;
   wire [4:0]  W_rdId;
   wire [31:0] W_data;
   wire        W_fwen;
   wire [4:0]  W_frd;
   wire [31:0] W_fdata;
   wire        W_vwen;
   wire [2:0]  W_vrd;
   wire [127:0] W_vdata;

   // read, with bypass of the value WB writes in this same cycle
   wire [31:0] D_rs1 = (D_rs1Id == 0) ? 32'b0 :
                       (W_wen && W_rdId == D_rs1Id) ? W_data : RegisterBank[D_rs1Id];
   wire [31:0] D_rs2 = (D_rs2Id == 0) ? 32'b0 :
                       (W_wen && W_rdId == D_rs2Id) ? W_data : RegisterBank[D_rs2Id];

   always @(posedge clk) begin
      if (W_wen) RegisterBank[W_rdId] <= W_data;
   end

   // FP register file. f0 is a real register.
   reg [31:0] FRegisterBank [0:31];
   integer fi;
   initial begin
      for (fi = 0; fi < 32; fi = fi + 1) FRegisterBank[fi] = 0;
   end
   wire [31:0] D_frs1 = (W_fwen && W_frd == D_rs1Id) ? W_fdata : FRegisterBank[D_rs1Id];
   wire [31:0] D_frs2 = (W_fwen && W_frd == D_rs2Id) ? W_fdata : FRegisterBank[D_rs2Id];
   always @(posedge clk) begin
      if (W_fwen) FRegisterBank[W_frd] <= W_fdata;
   end

   // Eight vector registers, four 32-bit lanes each. Asynchronous read.
   reg [127:0] VRegisterBank [0:7];
   integer vi;
   initial begin
      for (vi = 0; vi < 8; vi = vi + 1) VRegisterBank[vi] = 0;
   end
   wire [2:0] D_vs1 = D_rs1Id[2:0];
   wire [2:0] D_vs2 = D_rs2Id[2:0];
   wire [127:0] D_vrs1 = (W_vwen && W_vrd == D_vs1) ? W_vdata : VRegisterBank[D_vs1];
   wire [127:0] D_vrs2 = (W_vwen && W_vrd == D_vs2) ? W_vdata : VRegisterBank[D_vs2];
   always @(posedge clk) begin
      if (W_vwen) VRegisterBank[W_vrd] <= W_vdata;
   end

   reg [31:0] DE_pc;
   reg [31:0] DE_instr;
   reg [31:0] DE_rs1;
   reg [31:0] DE_rs2;
   reg [31:0] DE_frs1;
   reg [31:0] DE_frs2;
   reg [127:0] DE_vrs1;
   reg [127:0] DE_vrs2;
   reg        DE_valid;

   // load-use hazard: the instruction in EX is a load whose result ID needs
   wire DE_isLoadW = DE_valid && (DE_instr[6:2] == 5'b00000) && (DE_instr[11:7] != 0);
   wire DE_isFpLoadW = DE_valid && (DE_instr[6:2] == 5'b00001) && (DE_instr[14:12] == 3'b010);
   assign D_stall = FD_valid && (
        (DE_isLoadW && ((D_readsRs1 && D_rs1Id == DE_instr[11:7]) ||
                        (D_readsRs2 && D_rs2Id == DE_instr[11:7]))) ||
        (DE_isFpLoadW && ((D_readsFpRs1 && D_rs1Id == DE_instr[11:7]) ||
                          (D_readsFpRs2 && D_rs2Id == DE_instr[11:7]))));

   always @(posedge clk) begin
      if (reset) begin
         DE_valid <= 1'b0;
         DE_instr <= NOP;
      end else if (!E_stall) begin
         // a bubble enters EX when ID is waiting, when the instruction in ID
         // is on the wrong path, or after the processor has halted
         DE_valid <= FD_valid && !D_stall && !E_takeJump && !halt_q && !E_halt;
         DE_instr <= FD_instr;
         DE_pc    <= FD_pc;
         DE_rs1   <= D_rs1;
         DE_rs2   <= D_rs2;
         DE_frs1  <= D_frs1;
         DE_frs2  <= D_frs2;
         DE_vrs1  <= D_vrs1;
         DE_vrs2  <= D_vrs2;
      end
   end

//------------------------------- EX ------------------------------------------
   wire [31:0] instr = DE_instr;

   //---------------------------DECODER (from the scaffold)---------------------
   wire isReg     =  (instr[6:2] == 5'b01100); // rd <- rs1 OP rs2
   wire isImm     =  (instr[6:2] == 5'b00100); // rd <- rs1 OP Iimm
   wire isBranch  =  (instr[6:2] == 5'b11000); // if(rs1 OP rs2) PC<-PC+Bimm
   wire isJALR    =  (instr[6:2] == 5'b11001); // rd <- PC+4; PC<-rs1+Iimm
   wire isJAL     =  (instr[6:2] == 5'b11011); // rd <- PC+4; PC<-PC+Jimm
   wire isAUIPC   =  (instr[6:2] == 5'b00101); // rd <- PC + Uimm
   wire isLUI     =  (instr[6:2] == 5'b01101); // rd <- Uimm
   wire isLoad    =  (instr[6:2] == 5'b00000); // rd <- mem[rs1+Iimm]
   wire isStore   =  (instr[6:2] == 5'b01000); // mem[rs1+Simm] <- rs2
   wire isSYSTEM  =  (instr[6:2] == 5'b11100); // ecall/ebreak/csr
   wire isFpLoad  =  (instr[6:2] == 5'b00001) && (instr[14:12] == 3'b010);
   wire isFpStore =  (instr[6:2] == 5'b01001) && (instr[14:12] == 3'b010);
   wire isOpFp    =  (instr[6:2] == 5'b10100);
   wire isVec     =  (instr[6:2] == 5'b00010);

   wire [31:0] Uimm={instr[31:12], {12{1'b0}}};
   wire [31:0] Iimm={{21{instr[31]}}, instr[30:20]};
   wire [31:0] Simm={{21{instr[31]}}, instr[30:25],instr[11:7]};
   wire [31:0] Bimm={{20{instr[31]}}, instr[7],instr[30:25],instr[11:8],1'b0};
   wire [31:0] Jimm={{12{instr[31]}}, instr[19:12],instr[20],instr[30:21],1'b0};

   wire [4:0] rs1Id = instr[19:15];
   wire [4:0] rs2Id = instr[24:20];
   wire [4:0] rdId  = instr[11:7];
   wire [2:0] funct3 = instr[14:12];
   wire [6:0] funct7 = instr[31:25];

   wire isMulDiv = isReg & (funct7 == 7'b0000001);   // RV32M
   wire isCSR    = isSYSTEM & (funct3 != 3'b000);
   wire isEBREAK = isSYSTEM & (funct3 == 3'b000);    // ecall / ebreak: halt
   assign E_halt = DE_valid & isEBREAK;

   //--------------------------- forwarding -------------------------------------
   reg [31:0] EM_instr;
   reg [31:0] EM_result;
   reg [31:0] EM_fresult;
   reg [127:0] EM_vresult;
   reg        EM_valid;
   reg        EM_wen;
   reg        EM_fwen;
   reg        EM_vwen;

   wire [4:0] EM_rdId = EM_instr[11:7];
   wire [31:0] rs1 = (EM_wen && EM_rdId == rs1Id) ? EM_result :
                     (W_wen  && W_rdId  == rs1Id) ? W_data    : DE_rs1;
   wire [31:0] rs2 = (EM_wen && EM_rdId == rs2Id) ? EM_result :
                     (W_wen  && W_rdId  == rs2Id) ? W_data    : DE_rs2;
   // A load's memory data is not in EM_fresult; that result is forwarded from WB.
   wire EM_fpLoadFwd = (EM_instr[6:2] == 5'b00001);
   wire [31:0] frs1 = (EM_fwen && !EM_fpLoadFwd && EM_rdId == rs1Id) ? EM_fresult :
                      (W_fwen && W_frd == rs1Id) ? W_fdata : DE_frs1;
   wire [31:0] frs2 = (EM_fwen && !EM_fpLoadFwd && EM_rdId == rs2Id) ? EM_fresult :
                      (W_fwen && W_frd == rs2Id) ? W_fdata : DE_frs2;
   // Vector indexes stay in their own file: never match them against x or f.
   wire [2:0] vs1 = rs1Id[2:0];
   wire [2:0] vs2 = rs2Id[2:0];
   wire [2:0] EM_vrd = EM_instr[9:7];
   wire [127:0] vrs1 = (EM_vwen && EM_vrd == vs1) ? EM_vresult :
                       (W_vwen && W_vrd == vs1) ? W_vdata : DE_vrs1;
   wire [127:0] vrs2 = (EM_vwen && EM_vrd == vs2) ? EM_vresult :
                       (W_vwen && W_vrd == vs2) ? W_vdata : DE_vrs2;

   //-------------------------------ALU------------------------------------------
   wire [31:0] aluIn1 = rs1;
   wire [31:0] aluIn2 = isReg ? rs2 : Iimm;
   reg  [31:0] aluOut;
   wire [4:0]  shamt = isReg ? rs2[4:0] : instr[24:20];
   // one shifter for srl / sra: the 33rd bit is the sign for sra, 0 for srl
   wire [32:0] shiftR = $signed({funct7[5] & aluIn1[31], aluIn1}) >>> shamt;

   always @(*) begin
      case(funct3)
        3'b000: aluOut = (funct7[5] & instr[5]) ? (aluIn1 - aluIn2) : (aluIn1 + aluIn2);
        3'b001: aluOut = aluIn1 << shamt;
        3'b010: aluOut = {31'b0, ($signed(aluIn1) < $signed(aluIn2))};
        3'b011: aluOut = {31'b0, (aluIn1 < aluIn2)};
        3'b100: aluOut = (aluIn1 ^ aluIn2);
        3'b101: aluOut = shiftR[31:0];
        3'b110: aluOut = (aluIn1 | aluIn2);
        3'b111: aluOut = (aluIn1 & aluIn2);
      endcase
   end

   //--------------------------------Branch--------------------------------------
   reg yesBranch;
   always @(*) begin
      case(funct3)
        3'b000: yesBranch = (rs1 == rs2);
        3'b001: yesBranch = (rs1 != rs2);
        3'b100: yesBranch = ($signed(rs1) < $signed(rs2));
        3'b101: yesBranch = ($signed(rs1) >= $signed(rs2));
        3'b110: yesBranch = (rs1 < rs2);
        3'b111: yesBranch = (rs1 >= rs2);
        default: yesBranch = 1'b0;
      endcase
   end

   wire [31:0] jalrTarget = rs1 + Iimm;
   assign E_jumpTarget = isJALR ? {jalrTarget[31:1], 1'b0} :
                                  DE_pc + (isJAL ? Jimm : Bimm);
   assign E_takeJump   = DE_valid & ((isBranch & yesBranch) | isJAL | isJALR);

   //--------------------------- multiply / divide -------------------------------
   // The operands are captured in the first EX cycle of the instruction,
   // because the stages ahead keep moving while EX waits and the forwarded
   // values are only there for that one cycle.
   //   mul*: operands registered, then the 33x33 signed product registered
   //   div*/rem*: restoring division on magnitudes, 1 bit per cycle
   reg         md_busy, md_done;
   reg  [5:0]  md_count;
   reg  [2:0]  md_op;
   reg  [31:0] md_a, md_b;             // operands (magnitudes for division)
   reg         md_negQ, md_negR;
   reg  [31:0] md_quot, md_rem;
   reg  [31:0] md_result;

   wire md_start = DE_valid & isMulDiv & !md_busy & !md_done;
   wire md_stall = DE_valid & isMulDiv & !md_done;

   wire        md_isDiv = md_op[2];
   wire signed [32:0] mul_a = {(md_op[1:0] != 2'b11) & md_a[31], md_a};  // mulhu: unsigned a
   wire signed [32:0] mul_b = {(md_op[1:0] == 2'b01) & md_b[31], md_b};  // mulh: signed b
   wire signed [65:0] product = mul_a * mul_b;

   wire        divSigned = !funct3[0];                    // div, rem
   wire [31:0] rs1Abs = (divSigned & rs1[31]) ? -rs1 : rs1;
   wire [31:0] rs2Abs = (divSigned & rs2[31]) ? -rs2 : rs2;
   // one restoring-division step
   wire [32:0] div_trial = {md_rem[30:0], md_quot[31]} - {1'b0, md_b};
   wire [31:0] div_remNext  = div_trial[32] ? {md_rem[30:0], md_quot[31]} : div_trial[31:0];
   wire [31:0] div_quotNext = {md_quot[30:0], !div_trial[32]};

   always @(posedge clk) begin
      if (reset) begin
         md_busy <= 1'b0;
         md_done <= 1'b0;
      end else begin
         md_done <= 1'b0;
         if (md_start) begin
            md_busy  <= 1'b1;
            md_op    <= funct3;
            md_count <= 6'd0;
            if (funct3[2]) begin                  // division: work on magnitudes
               md_a    <= rs1;
               md_b    <= rs2Abs;
               md_quot <= rs1Abs;                 // dividend shifts out of here
               md_rem  <= 32'b0;
               // x / 0 = all ones (never negated), x % 0 = x
               md_negQ <= divSigned & (rs1[31] ^ rs2[31]) & (rs2 != 0);
               md_negR <= divSigned & rs1[31];
            end else begin
               md_a    <= rs1;
               md_b    <= rs2;
            end
         end else if (md_busy) begin
            if (!md_isDiv) begin
               md_result <= (md_op[1:0] == 2'b00) ? product[31:0] : product[63:32];
               md_busy   <= 1'b0;
               md_done   <= 1'b1;
            end else if (md_count != 6'd32) begin
               md_rem   <= div_remNext;
               md_quot  <= div_quotNext;
               md_count <= md_count + 6'd1;
            end else begin
               md_result <= md_op[1] ? (md_negR ? -md_rem  : md_rem)      // rem, remu
                                     : (md_negQ ? -md_quot : md_quot);    // div, divu
               md_busy   <= 1'b0;
               md_done   <= 1'b1;
            end
         end
      end
   end

   //------------------------------- CSR / fcsr ---------------------------------
   reg [63:0] cycle_q, instret_q;
   reg [7:0]  fcsr;                 // [7:5] frm, [4:0] fflags
   reg [31:0] csrData;
   wire [11:0] csr_addr = instr[31:20];
   always @(*) begin
      case (csr_addr)
        12'hC00, 12'hB00: csrData = cycle_q[31:0];      // cycle,   mcycle
        12'hC80, 12'hB80: csrData = cycle_q[63:32];     // cycleh,  mcycleh
        12'hC02, 12'hB02: csrData = instret_q[31:0];    // instret, minstret
        12'hC82, 12'hB82: csrData = instret_q[63:32];
        12'h001:          csrData = {27'b0, fcsr[4:0]}; // fflags
        12'h002:          csrData = {29'b0, fcsr[7:5]}; // frm
        12'h003:          csrData = {24'b0, fcsr};      // fcsr
        default:          csrData = 32'b0;
      endcase
   end

   wire isFadd   = isOpFp && (funct7 == 7'b0000000);
   wire isFsub   = isOpFp && (funct7 == 7'b0000100);
   wire isFmul   = isOpFp && (funct7 == 7'b0001000);
   wire isFcmp   = isOpFp && (funct7 == 7'b1010000) && (funct3 <= 3'b010);
   wire isFcvtWS = isOpFp && (funct7 == 7'b1100000) && (rs2Id <= 5'd1);
   wire isFcvtSW = isOpFp && (funct7 == 7'b1101000) && (rs2Id <= 5'd1);
   wire isFmvXW  = isOpFp && (funct7 == 7'b1110000) && (funct3 == 3'b000) && (rs2Id == 5'd0);
   wire isFmvWX  = isOpFp && (funct7 == 7'b1111000) && (funct3 == 3'b000) && (rs2Id == 5'd0);
   wire fp_from_int = isFcvtSW | isFmvWX;
   wire fp_slow = isFadd | isFsub | isFmul | isFcvtWS | isFcvtSW;
   wire [2:0] rm_use = (funct3 == 3'b111) ? fcsr[7:5] : funct3;
   wire rm_bad = fp_slow && (funct3 == 3'b101 || funct3 == 3'b110 ||
                             (funct3 == 3'b111 && fcsr[7:5] >= 3'd5));
   wire fp_slow_ok = DE_valid & fp_slow & !rm_bad;
   wire [4:0] fpu_op = isFadd   ? FPOP_ADD :
                       isFsub   ? FPOP_SUB :
                       isFmul   ? FPOP_MUL :
                       isFcmp   ? ((funct3 == 3'b010) ? FPOP_EQ :
                                   (funct3 == 3'b001) ? FPOP_LT : FPOP_LE) :
                       isFmvXW  ? FPOP_MV_XW :
                       isFmvWX  ? FPOP_MV_WX :
                       isFcvtWS ? ((rs2Id == 5'd1) ? FPOP_WU_S : FPOP_W_S) :
                                  ((rs2Id == 5'd1) ? FPOP_S_WU : FPOP_S_W);
   wire [31:0] fpu_a = fp_from_int ? rs1 : frs1;
   wire [31:0] fpu_result, fpu_fast_result;
   wire [4:0]  fpu_flags, fpu_fast_flags;
   wire        fpu_done;
   fpu FPU (
      .clk(clk), .reset(reset), .start(fp_slow_ok),
      .a(fpu_a), .b(frs2), .op(fpu_op), .rm(rm_use),
      .result(fpu_result), .flags(fpu_flags), .done(fpu_done),
      .fast_result(fpu_fast_result), .fast_flags(fpu_fast_flags)
   );
   wire fpu_stall = fp_slow_ok & !fpu_done;

   wire isVadd = isVec && (funct3 == VOP_ADD);
   wire isVld  = isVec && (funct3 == VOP_LD);
   wire isVst  = isVec && (funct3 == VOP_ST);
   wire isVmv  = isVec && (funct3 == VOP_MV);
   wire [127:0] v_add_result, v_load_result;
   wire         v_done, v_owns;
   wire [31:0]  v_mem_addr, v_mem_wdata;
   wire [3:0]   v_mem_wmask;
   wire         v_mem_read;
   vunit VUNIT (
      .clk(clk), .reset(reset),
      .start(DE_valid & (isVld | isVst)),
      .is_load(isVld),
      .addr(rs1),
      .vs1(vrs1), .vs2(vrs2),
      .mem_rdata(mem_rdata),
      .add_result(v_add_result),
      .load_result(v_load_result),
      .done(v_done),
      .owns(v_owns),
      .mem_addr(v_mem_addr),
      .mem_wdata(v_mem_wdata),
      .mem_wmask(v_mem_wmask),
      .mem_read(v_mem_read)
   );
   wire v_stall = DE_valid & (isVld | isVst) & !v_done;
   assign E_stall = md_stall | fpu_stall | v_stall;

   wire [31:0] fp_y     = fp_slow ? fpu_result : fpu_fast_result;
   wire [4:0]  fp_flags = fp_slow ? fpu_flags  : fpu_fast_flags;
   wire fp_flag_op = (isFadd | isFsub | isFmul | isFcvtWS | isFcvtSW | isFcmp) & !rm_bad;
   wire fp_int_write = (isFcmp | isFcvtWS | isFmvXW) & !rm_bad;

   wire [31:0] csr_src = funct3[2] ? {27'b0, rs1Id} : rs1;
   wire csr_is_fp = (csr_addr == 12'h001) || (csr_addr == 12'h002) || (csr_addr == 12'h003);
   // CSRRW always writes. CSRRS/CSRRC write only when the source is not zero.
   wire csr_do_write = isCSR & csr_is_fp &
                       ((funct3[1:0] == 2'b01) || (csr_src != 32'b0));
   reg [7:0] fcsr_next;
   always @(*) begin
      fcsr_next = fcsr;
      if (csr_do_write) begin
         case (csr_addr)
            12'h001: begin
               case (funct3[1:0])
                  2'b01: fcsr_next[4:0] = csr_src[4:0];
                  2'b10: fcsr_next[4:0] = fcsr[4:0] | csr_src[4:0];
                  2'b11: fcsr_next[4:0] = fcsr[4:0] & ~csr_src[4:0];
                  default: fcsr_next = fcsr;
               endcase
            end
            12'h002: begin
               case (funct3[1:0])
                  2'b01: fcsr_next[7:5] = csr_src[2:0];
                  2'b10: fcsr_next[7:5] = fcsr[7:5] | csr_src[2:0];
                  2'b11: fcsr_next[7:5] = fcsr[7:5] & ~csr_src[2:0];
                  default: fcsr_next = fcsr;
               endcase
            end
            default: begin
               case (funct3[1:0])
                  2'b01: fcsr_next = csr_src[7:0];
                  2'b10: fcsr_next = fcsr | csr_src[7:0];
                  2'b11: fcsr_next = fcsr & ~csr_src[7:0];
                  default: fcsr_next = fcsr;
               endcase
            end
         endcase
      end
   end

   //------------------------------ EX result ------------------------------------
   wire fp_to_int = isFcmp | isFcvtWS | isFmvXW;
   wire [31:0] E_result = (isJAL | isJALR) ? (DE_pc + 4)     :
                          isLUI            ? Uimm            :
                          isAUIPC          ? (DE_pc + Uimm)  :
                          isMulDiv         ? md_result       :
                          isCSR            ? csrData         :
                          fp_to_int        ? fp_y            :
                          isVmv            ? vrs2[31:0]      :
                                             aluOut;
   wire [127:0] E_vresult = isVld ? v_load_result : v_add_result;
   wire [31:0] E_addr   = rs1 + ((isStore | isFpStore) ? Simm : Iimm);
   wire        E_wen    = (isReg | isImm | isJAL | isJALR | isLUI | isAUIPC | isLoad | isCSR | fp_int_write | isVmv)
                          & (rdId != 0);
   wire        E_fwen   = (isFadd | isFsub | isFmul | isFcvtSW | isFmvWX | isFpLoad) & !rm_bad;
   wire        E_vwen   = isVadd | isVld;
   wire [31:0] E_store  = isFpStore ? frs2 : rs2;

   reg [31:0] EM_addr;
   reg [31:0] EM_rs2;

   always @(posedge clk) begin
      if (reset) begin
         EM_valid  <= 1'b0;
         EM_wen    <= 1'b0;
         EM_fwen   <= 1'b0;
         EM_vwen   <= 1'b0;
         EM_instr  <= NOP;
         halt_q    <= 1'b0;
         fcsr      <= 8'b0;
      end else begin
         EM_valid   <= DE_valid & !E_stall;         // bubble while EX waits
         EM_wen     <= DE_valid & !E_stall & E_wen;
         EM_fwen    <= DE_valid & !E_stall & E_fwen;
         EM_vwen    <= DE_valid & !E_stall & E_vwen;
         EM_instr   <= instr;
         EM_result  <= E_result;
         EM_fresult <= fp_y;
         EM_vresult <= E_vresult;
         EM_addr    <= E_addr;
         EM_rs2     <= E_store;
         if (E_halt) halt_q <= 1'b1;
         if (DE_valid && !E_stall && csr_do_write)
            fcsr <= fcsr_next;
         else if (DE_valid && !E_stall && fp_flag_op)
            fcsr[4:0] <= fcsr[4:0] | fp_flags;
`ifdef TB
         if (E_halt & !halt_q) $display("EBREAK at pc=%h", DE_pc);
`endif
      end
   end

//------------------------------- MEM -----------------------------------------
   wire EM_isLoad   = (EM_instr[6:2] == 5'b00000);
   wire EM_isStore  = (EM_instr[6:2] == 5'b01000);
   wire EM_isFpLoad = (EM_instr[6:2] == 5'b00001) && (EM_instr[14:12] == 3'b010);
   wire EM_isFpStore= (EM_instr[6:2] == 5'b01001) && (EM_instr[14:12] == 3'b010);
   wire [2:0] EM_funct3 = EM_instr[14:12];
   wire EM_byteAccess     = EM_funct3[1:0] == 2'b00;
   wire EM_halfwordAccess = EM_funct3[1:0] == 2'b01;

   //----------------------------------Store-----------------
   wire [31:0] scalar_wdata;
   assign scalar_wdata[ 7: 0] = EM_rs2[7:0];
   assign scalar_wdata[15: 8] = EM_addr[0] ? EM_rs2[7:0]  : EM_rs2[15: 8];
   assign scalar_wdata[23:16] = EM_addr[1] ? EM_rs2[7:0]  : EM_rs2[23:16];
   assign scalar_wdata[31:24] = EM_addr[0] ? EM_rs2[7:0]  : EM_addr[1] ? EM_rs2[15:8] : EM_rs2[31:24];

   wire [3:0] STORE_wmask = EM_byteAccess ? (EM_addr[1] ? (EM_addr[0] ? 4'b1000 : 4'b0100)
                                                        : (EM_addr[0] ? 4'b0010 : 4'b0001)) :
                            EM_halfwordAccess ? (EM_addr[1] ? 4'b1100 : 4'b0011) : 4'b1111;

   wire [31:0] scalar_addr  = EM_addr;
   wire        scalar_read  = EM_valid & (EM_isLoad | EM_isFpLoad);
   wire [3:0]  scalar_wmask = {4{EM_valid & (EM_isStore | EM_isFpStore)}} & STORE_wmask;

   // While a vector load or store is in its memory beats, it owns the data port.
   assign mem_addr        = v_owns ? v_mem_addr  : scalar_addr;
   assign mem_wdata       = v_owns ? v_mem_wdata : scalar_wdata;
   assign mem_wmask       = v_owns ? v_mem_wmask : scalar_wmask;
   assign mem_read_signal = v_owns ? v_mem_read  : scalar_read;

   reg [31:0] MW_instr;
   reg [31:0] MW_result;
   reg [31:0] MW_fresult;
   reg [127:0] MW_vresult;
   reg [1:0]  MW_addr;
   reg        MW_valid;
   reg        MW_wen;
   reg        MW_fwen;
   reg        MW_vwen;

   always @(posedge clk) begin
      if (reset) begin
         MW_valid <= 1'b0;
         MW_wen   <= 1'b0;
         MW_fwen  <= 1'b0;
         MW_vwen  <= 1'b0;
         MW_instr <= NOP;
      end else begin
         MW_valid   <= EM_valid;
         MW_wen     <= EM_wen;
         MW_fwen    <= EM_fwen;
         MW_vwen    <= EM_vwen;
         MW_instr   <= EM_instr;
         MW_result  <= EM_result;
         MW_fresult <= EM_fresult;
         MW_vresult <= EM_vresult;
         MW_addr    <= EM_addr[1:0];
      end
   end

//------------------------------- WB ------------------------------------------
   //------------------------------Load (from the scaffold)----------------------
   wire MW_isLoad   = (MW_instr[6:2] == 5'b00000);
   wire MW_isFpLoad = (MW_instr[6:2] == 5'b00001) && (MW_instr[14:12] == 3'b010);
   wire [2:0] MW_funct3 = MW_instr[14:12];
   wire MW_byteAccess     = MW_funct3[1:0] == 2'b00;
   wire MW_halfwordAccess = MW_funct3[1:0] == 2'b01;

   wire [15:0] LOAD_halfword = MW_addr[1] ? mem_rdata[31:16] : mem_rdata[15:0];
   wire  [7:0] LOAD_byte     = MW_addr[0] ? LOAD_halfword[15:8] : LOAD_halfword[7:0];
   wire LOAD_sign = !MW_funct3[2] & (MW_byteAccess ? LOAD_byte[7] : LOAD_halfword[15]);
   wire [31:0] LOAD_data = MW_byteAccess     ? {{24{LOAD_sign}}, LOAD_byte} :
                           MW_halfwordAccess ? {{16{LOAD_sign}}, LOAD_halfword} : mem_rdata;

   assign W_wen  = MW_wen;
   assign W_rdId = MW_instr[11:7];
   assign W_data = MW_isLoad ? LOAD_data : MW_result;
   assign W_fwen = MW_fwen;
   assign W_frd  = MW_instr[11:7];
   assign W_fdata = MW_isFpLoad ? LOAD_data : MW_fresult;
   assign W_vwen = MW_vwen;
   assign W_vrd  = MW_instr[9:7];
   assign W_vdata = MW_vresult;

   always @(posedge clk) begin
      if (reset) begin
         cycle_q   <= 64'b0;
         instret_q <= 64'b0;
      end else begin
         cycle_q <= cycle_q + 64'd1;
         if (MW_valid) instret_q <= instret_q + 64'd1;
      end
   end

endmodule
