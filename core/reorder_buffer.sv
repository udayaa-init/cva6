

module reorder_buffer #(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
    parameter type exception_t = logic,
    parameter type scoreboard_entry_t = logic,
    parameter type bp_resolve_t = logic,
    parameter type forwarding_t = logic,
    parameter type writeback_t = logic
) (
    input logic clk_i,
    input logic rst_ni,

    //from ctrl
    input logic flush_i,
    output logic [CVA6Cfg.NR_SB_ENTRIES-1:0]                  flush_ics_transID_structure_o,
    input  logic                                                  flush_misbranch_instr_i,
    // Entry about the instruction to issue - ISSUE_READ_OPERANDS
    input scoreboard_entry_t [CVA6Cfg.NrIssuePorts-1:0]       issue_instr_i,
    // input  logic [CVA6Cfg.NrIssuePorts-1:0][CVA6Cfg.TRANS_ID_BITS-1:0] issued_instr_trans_id_i,
    // input  logic [CVA6Cfg.NrIssuePorts-1:0] issue_instr_valid_i,
    // Instructions to commit - COMMIT_STAGE
    output scoreboard_entry_t [CVA6Cfg.NrCommitPorts-1:0] commit_instr_o,
    // output logic [CVA6Cfg.NrCommitPorts-1:0][CVA6Cfg.TRANS_ID_BITS-1:0] commit_trans_id_o,
    // Instruction is cancelled - COMMIT_STAGE
    // Commit acknowledge - COMMIT_STAGE
    input  logic              [CVA6Cfg.NrCommitPorts-1:0] commit_ack_i,
    // output logic [CVA6Cfg.NrCommitPorts-1:0] commit_drop_o,

    //WB ports
    // write-back port

    input logic [CVA6Cfg.NrWbPorts-1:0][CVA6Cfg.TRANS_ID_BITS-1:0]  trans_id_i,  // transaction ID at which to write the result back
    input logic [CVA6Cfg.NrWbPorts-1:0][CVA6Cfg.XLEN-1:0]                           wbdata_i,    // write data in
    input exception_t [CVA6Cfg.NrWbPorts-1:0]               ex_i,        // exception from a functional unit (e.g.: ld/st exception)
    input logic [CVA6Cfg.NrWbPorts-1:0]                                 wt_valid_i,   // data in is valid
    input bp_resolve_t branch_prediction_i ,
    input logic [ CVA6Cfg.NrIssuePorts-1:0] issue_instr_valid_i ,
    output forwarding_t fwd_o,
    input [CVA6Cfg.NrIssuePorts:0][CVA6Cfg.TRANS_ID_BITS-1:0] issue_pointer_i,
    output logic              [CVA6Cfg.NrCommitPorts-1:0] commit_drop_o,
    // Commit pointer - RVFI
    output logic [CVA6Cfg.NrCommitPorts-1:0][CVA6Cfg.TRANS_ID_BITS-1:0] rvfi_commit_pointer_o
    //TODO the commit instruction to the scoreboard, as it needs to be removed/invalidated in the SCB
);

typedef struct packed {
    logic issued;  // this bit indicates whether we issued this instruction e.g.: if it is valid
    logic cancelled;  // this instruction was cancelled (speculative scoreboard)
    logic is_rd_fpr_flag;  // redundant meta info, added for speed
    scoreboard_entry_t rob_e;  // this is the score board entry we will send to ex
  } sb_mem_t;
  sb_mem_t [CVA6Cfg.NR_SB_ENTRIES-1:0] rob_mem_q, rob_mem_n;

logic [$clog2(CVA6Cfg.NrCommitPorts):0] num_commit;
logic [CVA6Cfg.NrCommitPorts-1:0][CVA6Cfg.TRANS_ID_BITS-1:0] commit_pointer_n, commit_pointer_q;
logic [CVA6Cfg.NR_SB_ENTRIES-1:0] flush_ics_transID_structure; 
logic [CVA6Cfg.NR_SB_ENTRIES-1:0] still_issued;
logic bmiss;
logic [CVA6Cfg.TRANS_ID_BITS-1:0] after_flu_wb;
  if (CVA6Cfg.NrCommitPorts == 2) begin : gen_commit_ports
    assign num_commit = commit_ack_i[1] + commit_ack_i[0];
  end else begin : gen_one_commit_port
    assign num_commit = commit_ack_i[0];
  end
assign commit_pointer_n[0] = (flush_i) ? '0 : commit_pointer_q[0] + num_commit;

// precompute offsets for commit slots
for (genvar k=1; k < CVA6Cfg.NrCommitPorts; k++) begin : gen_cnt_incr
  assign commit_pointer_n[k] = (flush_i) ? '0 : commit_pointer_n[0] + unsigned'(k);
end

assign flush_ics_transID_structure_o = flush_ics_transID_structure; 
assign bmiss = branch_prediction_i.valid && branch_prediction_i.is_mispredict;
assign rvfi_commit_pointer_o = commit_pointer_q;
  assign after_flu_wb = trans_id_i[ariane_pkg::FLU_WB] + 'd1;
for (genvar i = 0; i < CVA6Cfg.NR_SB_ENTRIES; i++) begin
    assign still_issued[i] = rob_mem_q[i].issued & ~rob_mem_q[i].cancelled;
  end

  always_comb begin : commit_ports
    for (int unsigned i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin
      commit_instr_o[i] = rob_mem_q[commit_pointer_q[i]].rob_e;
      // commit_instr_o[i].valid = rob_mem_q[commit_pointer_q[i]].issued & rob_mem_q[commit_pointer_q[i]].rob_e.valid; 
      commit_drop_o[i] = rob_mem_q[commit_pointer_q[i]].cancelled;
    //   commit_trans_id_o[i] = commit_pointer_q[i];
    end
  end

  always_comb begin
    rob_mem_n = rob_mem_q;
    flush_ics_transID_structure = '0;
    for(int unsigned i = 0 ;  i < CVA6Cfg.NrIssuePorts ; i++) begin
        if(issue_instr_valid_i[i] & ~flush_misbranch_instr_i) begin
            rob_mem_n[issue_instr_i[i].trans_id].issued = 1;
            rob_mem_n[issue_instr_i[i].trans_id].rob_e = issue_instr_i[i];
            // rob_mem_n[issue_instr_i[i].trans_id].is_rd_fpr_flag =issue_instr_i[i].is_rd_fpr;
        end
        // if(flush_misbranch_instr_i) begin
        //   rob_mem_n[issue_instr_i[i].trans_id].issued = 0;
        //     rob_mem_n[issue_instr_i[i].trans_id].rob_e.valid = 0;
        // end
    end



  // Write Back
    // ------------
    for (int unsigned i = 0; i < CVA6Cfg.NrWbPorts; i++) begin   // can also be that we have a write back on a transid with "issued" == 0, but in that case the issue information will arrive 

      // check if this instruction was issued (e.g.: it could happen after a flush that there is still
      // something in the pipeline e.g. an incomplete memory operation)
      if (wt_valid_i[i] ) begin// only writes if the tr id is really associated to the wb instruction 
        if (rob_mem_q[trans_id_i[i]].rob_e.is_double_rd_macro_instr && rob_mem_q[trans_id_i[i]].rob_e.is_macro_instr) begin
          if (rob_mem_q[trans_id_i[i]].rob_e.is_last_macro_instr) begin
            rob_mem_n[trans_id_i[i]].rob_e.valid = 1'b1;
            rob_mem_n[8'(trans_id_i[i])-1].rob_e.valid = 1'b1;
          end else begin
            rob_mem_n[trans_id_i[i]].rob_e.valid = 1'b0;
          end
        end else begin
          rob_mem_n[trans_id_i[i]].rob_e.valid = 1'b1;
        end

        rob_mem_n[trans_id_i[i]].rob_e.result = wbdata_i[i];
        if (CVA6Cfg.DebugEn) begin
          rob_mem_n[trans_id_i[i]].rob_e.bp.predict_address = branch_prediction_i.target_address;
        end
        // if (rob_mem_n[trans_id_i[i]].rob_e.fu == ariane_pkg::CVXIF) begin
        //   if (x_we_i) rob_mem_n[trans_id_i[i]].rob_e.rd = x_rd_i;
        //   else rob_mem_n[trans_id_i[i]].rob_e.rd = 5'b0;
        // end
        // write the exception back if it is valid
        if (ex_i[i].valid)
          rob_mem_n[trans_id_i[i]].rob_e.ex = ex_i[i];
        // write the fflags back from the FPU (exception valid is never set), leave tval intact
        else if (rob_mem_q[trans_id_i[i]].rob_e.fu inside {ariane_pkg::FPU, ariane_pkg::FPU_VEC})
          rob_mem_n[trans_id_i[i]].rob_e.ex.cause = ex_i[i].cause;
      end
    end

    // FU NONE
    // ------------
    for (int unsigned i = 0; i < CVA6Cfg.NR_SB_ENTRIES; i++) begin
      // The FU is NONE -> this instruction is valid immediately
      if (rob_mem_q[i].rob_e.fu == ariane_pkg::NONE && rob_mem_q[i].issued)
        rob_mem_n[i].rob_e.valid = 1'b1;
    end

    // Commit Port
    // ------------
    // we've got an acknowledge from commit
    for (logic [CVA6Cfg.TRANS_ID_BITS-1:0] i = 0; i < CVA6Cfg.NrCommitPorts; i++) begin
      if (commit_ack_i[i]) begin
        // this instruction is no longer in issue e.g.: it is considered finished
        flush_ics_transID_structure[rob_mem_q[commit_pointer_q[i]].rob_e.trans_id] = 1'b1; 
        rob_mem_n[commit_pointer_q[i]].issued     = 1'b0;
        rob_mem_n[commit_pointer_q[i]].rob_e.valid  = 1'b0;
        rob_mem_n[commit_pointer_q[i]].cancelled = 1'b0;

      end
    end

    // ------------
    // Cancel
    // ------------
    if (CVA6Cfg.SpeculativeSb) begin
      if (bmiss) begin
        if (after_flu_wb != issue_pointer_i[0]) begin
          rob_mem_n[after_flu_wb].cancelled = 1'b1;
        end
      end
    end

    // Flush
    // ------
    if (flush_i) begin
      for (int unsigned i = 0; i < CVA6Cfg.NR_SB_ENTRIES; i++) begin
        // set all valid flags for all entries to zero
        rob_mem_n[i].issued       = 1'b0;
        rob_mem_n[i].rob_e.valid    = 1'b0;
        rob_mem_n[i].rob_e.ex.valid = 1'b0;
        
      end
    end



 end
 writeback_t [CVA6Cfg.NrWbPorts-1:0] wb;
  for (genvar i = 0; i < CVA6Cfg.NrWbPorts; i++) begin
    assign wb[i].valid = wt_valid_i[i];
    assign wb[i].data = wbdata_i[i];
    assign wb[i].ex_valid = ex_i[i].valid;
    assign wb[i].trans_id = trans_id_i[i];
  end
  assign fwd_o.issue_pointer = issue_pointer_i[0];
  assign fwd_o.still_issued = still_issued;
 assign fwd_o.wb = wb;
  for (genvar i = 0; i < CVA6Cfg.NR_SB_ENTRIES; i++) begin
    assign fwd_o.sbe[i] = rob_mem_q[i].rob_e;
  end

  


// popcount #(
//   .INPUT_WIDTH(CVA6Cfg.NrCommitPorts)
// ) i_popcount (
//   .data_i(commit_ack_i),
//   .popcount_o(num_commit)
// );



 always_ff @(posedge clk_i or negedge rst_ni) begin : regs
    if(~rst_ni) begin
     
      rob_mem_q                 <= '{default: 0};
      commit_pointer_q      <= '0;
      
    end else begin
     
      rob_mem_q                 <= rob_mem_n;
      commit_pointer_q      <= commit_pointer_n;
    
    end
  end

endmodule