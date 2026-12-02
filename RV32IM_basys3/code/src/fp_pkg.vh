// Shared constants for the RV32F subset. Include inside a module.
localparam [31:0] FP_CANON_NAN = 32'h7fc00000;

localparam [4:0] FP_NV = 5'b10000;
localparam [4:0] FP_DZ = 5'b01000;
localparam [4:0] FP_OF = 5'b00100;
localparam [4:0] FP_UF = 5'b00010;
localparam [4:0] FP_NX = 5'b00001;

localparam [2:0] RM_RNE = 3'b000;
localparam [2:0] RM_RTZ = 3'b001;
localparam [2:0] RM_RDN = 3'b010;
localparam [2:0] RM_RUP = 3'b011;
localparam [2:0] RM_RMM = 3'b100;

localparam [4:0] FPOP_ADD   = 5'd0;
localparam [4:0] FPOP_SUB   = 5'd1;
localparam [4:0] FPOP_MUL   = 5'd2;
localparam [4:0] FPOP_EQ    = 5'd3;
localparam [4:0] FPOP_LT    = 5'd4;
localparam [4:0] FPOP_LE    = 5'd5;
localparam [4:0] FPOP_MV_XW = 5'd6; // FMV.X.W
localparam [4:0] FPOP_MV_WX = 5'd7; // FMV.W.X
localparam [4:0] FPOP_W_S   = 5'd8; // FCVT.W.S
localparam [4:0] FPOP_WU_S  = 5'd9; // FCVT.WU.S
localparam [4:0] FPOP_S_W   = 5'd10; // FCVT.S.W
localparam [4:0] FPOP_S_WU  = 5'd11; // FCVT.S.WU
