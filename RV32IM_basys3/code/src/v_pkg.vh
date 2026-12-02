// Custom-0 vector ops. The register number is the low 3 bits of rd/rs1/rs2.
localparam [2:0] VOP_ADD = 3'b000; // vadd.vv vd, vs1, vs2
localparam [2:0] VOP_LD  = 3'b001; // vld.v   vd, (rs1)
localparam [2:0] VOP_ST  = 3'b010; // vst.v   vs2, (rs1)
localparam [2:0] VOP_MV  = 3'b011; // vmv.x.v rd, vs2
