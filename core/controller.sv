// Copyright 2018 ETH Zurich and University of Bologna.
// Copyright and related rights are licensed under the Solderpad Hardware
// License, Version 0.51 (the "License"); you may not use this file except in
// compliance with the License.  You may obtain a copy of the License at
// http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
// or agreed to in writing, software, hardware and materials distributed under
// this License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR
// CONDITIONS OF ANY KIND, either express or implied. See the License for the
// specific language governing permissions and limitations under the License.
//
// Author: Florian Zaruba, ETH Zurich
// Date: 08.05.2017
// Description: Flush controller


module controller
  import ariane_pkg::*;
#(
    parameter config_pkg::cva6_cfg_t CVA6Cfg = config_pkg::cva6_cfg_empty,
    parameter type bp_resolve_t = logic
) (
    // Subsystem Clock - SUBSYSTEM
    input logic clk_i,
    // Asynchronous reset active low - SUBSYSTEM
    input logic rst_ni,
    // Virtualization mode - CSR_REGFILE
    input logic v_i,
    // Set PC om PC Gen - FRONTEND
    output logic set_pc_commit_o,
    // Flush the IF stage - FRONTEND
    output logic flush_if_o,
    // Flush un-issued instructions of the scoreboard - FRONTEND
    output logic flush_unissued_instr_o,
    // Flush ID stage - ID_STAGE
    output logic flush_id_o,
    // Flush EX stage - EX_STAGE
    output logic flush_ex_o,
    output logic flush_re_order_buffer_o,
    // Flush branch predictors - FRONTEND
    output logic flush_bp_o,
    // Flush ICache - CACHE
    output logic flush_icache_o,
    // Flush DCache - CACHE
    output logic flush_dcache_o,
    // Acknowledge the whole DCache Flush - CACHE
    input logic flush_dcache_ack_i,
    // Flush TLBs - EX_STAGE
    output logic flush_tlb_o,
    // TO_BE_COMPLETED - TO_BE_COMPLETED
    output logic flush_tlb_vvma_o,
    // TO_BE_COMPLETED - TO_BE_COMPLETED
    output logic flush_tlb_gvma_o,
    // Halt request from CSR (WFI instruction) - CSR_REGFILE
    input logic halt_csr_i,
    // Halt request from accelerator dispatcher - ACC_DISPATCHER
    input logic halt_acc_i,
    // Halt frontend during fence.i to prevent fetching stale instructions
    output logic halt_frontend_o,
    // Halt signal to commit stage - COMMIT_STAGE
    output logic halt_o,
    // Return from exception - CSR_REGFILE
    input logic eret_i,
    // We got an exception, flush the pipeline - FRONTEND
    input logic ex_valid_i,
    // set the debug pc from CSR - FRONTEND
    input logic set_debug_pc_i,
    // We got a resolved branch, check if we need to flush the front-end - EX_STAGE
    input bp_resolve_t resolved_branch_i,
    // We got an instruction which altered the CSR, flush the pipeline - CSR_REGFILE
    input logic flush_csr_i,
    // fence.i in - ACC_DISPATCH
    input logic fence_i_i,
    // fence in - ACC_DISPATCH
    input logic fence_i,
    // We got an instruction to flush the TLBs and pipeline - COMMIT_STAGE
    input logic sfence_vma_i,
    // TO_BE_COMPLETED - TO_BE_COMPLETED
    input logic hfence_vvma_i,
    // TO_BE_COMPLETED - TO_BE_COMPLETED
    input logic hfence_gvma_i,
    // Flush request from commit stage - COMMIT_STAGE
    input logic flush_commit_i,
    // Flush request from accelerator - ACC_DISPATCHER
    input logic flush_acc_i,

    input  logic[CVA6Cfg.VLEN-1:0] pc_commit_i,
    output logic[CVA6Cfg.VLEN-1:0] pc_o,
    input logic [CVA6Cfg.VLEN-1:0] epc_i,
    output logic[CVA6Cfg.VLEN-1:0]  epc_o,
    output logic eret_o,
    output logic set_debug_pc_o,
    bp_resolve_t resolved_branch_o,
    output logic ex_valid_o,
    output logic flush_misbranch_instr_o,
    input logic [CVA6Cfg.VLEN-1:0] trap_vector_base_i,
    output logic [CVA6Cfg.VLEN-1:0] trap_vector_base_o
);


    logic [CVA6Cfg.VLEN-1:0] epc_d, epc_q;
    logic [CVA6Cfg.VLEN-1:0] commit_pc_d, commit_pc_q;
    bp_resolve_t    resolved_branch_q;
    logic [CVA6Cfg.VLEN-1:0] trap_vector_d, trap_vector_q;
    
    enum logic [3:0] { PREINIT, INIT,IDLE, MISBRANCH, FENCE, FENCE_I, FENCE_T, SFENCE_VMA, FLUSHCSRorCOMMIT, EXCEPTION, DEBUG, ERET, WFI_FLUSH } state_d, state_q;
    logic halt_fsm; 
    logic sample_commit_pc;
    logic fence_t_state;  // this signal has no utility, is just to support the fence_t rtl test... it will be simplified by the synthetizer 

    assign resolved_branch_o.valid = resolved_branch_q.valid;
    assign resolved_branch_o.pc = resolved_branch_q.pc;
    assign resolved_branch_o.target_address = resolved_branch_q.target_address;
    assign resolved_branch_o.is_taken = resolved_branch_q.is_taken;
    assign resolved_branch_o.cf_type = resolved_branch_q.cf_type;
    // assign resolved_branch_o.trans_id = resolved_branch_q.trans_id;
    assign trap_vector_base_o = trap_vector_q;
       

    assign halt_o = halt_fsm; 
    assign epc_o = epc_q;

    assign sample_commit_pc = (state_q == IDLE);     
    assign commit_pc_d = (sample_commit_pc)? pc_commit_i : commit_pc_q; 
    assign pc_o = commit_pc_q;

    
    always_comb begin
        
        state_d = state_q;
        set_pc_commit_o        = 1'b0;
        set_debug_pc_o = 1'b0;
        flush_if_o             = 1'b0;
        flush_unissued_instr_o = 1'b0;
        flush_misbranch_instr_o = 1'b0;
        flush_id_o             = 1'b0;
        // flush_issue_o = 1'b0; 
        flush_ex_o             = 1'b0;
        flush_re_order_buffer_o = 1'b0; 
        flush_dcache_o           = 1'b0;
        flush_icache_o         = 1'b0;
        // flush_tlb_command_o            = 1'b0;
        flush_bp_o             = 1'b0;
        // flush_caches_and_internal_states_o    = 1'b0;
        flush_tlb_o = 1'b0;
        ex_valid_o             = 1'b0;  
        halt_fsm = 1'b0; 
        eret_o                 = 1'b0;
        epc_d = '0;
        resolved_branch_o.is_mispredict = 1'b0; 
        fence_t_state = 1'b0; 
        trap_vector_d = 'b0;
        

        case (state_q)
            PREINIT: 
            begin
                state_d = INIT; 
            end

            INIT:
            begin
                flush_if_o             = 1'b1;
                flush_id_o             = 1'b1;
                // flush_issue_o          = 1'b1; 
                flush_ex_o             = 1'b1;
                flush_re_order_buffer_o = 1'b1; 
                flush_tlb_o     = 1'b1;
                flush_bp_o             = 1'b1;
                flush_unissued_instr_o = 1'b1;
                //flush_caches_and_internal_states_o = 1'b1; // TODO: Marco Sabatano: when activating the cache resets upon INIT some test is failing... should we investigate why? the cache reset in INIT is not really needed, but could it be a syntomp that cache invalidation is not working properly? further test needed
                //if (flush_caches_ack_i)
                    state_d = IDLE;
		    end
            IDLE: 
            begin
                if (set_debug_pc_i) 
                begin
                    state_d = DEBUG;
                end
                else if (ex_valid_i) 
                begin
                    state_d = EXCEPTION;
                end
                else if (eret_i)
                begin
                    state_d = ERET;
                    epc_d = epc_i;
                end
                else 
                    begin 
                        if (flush_csr_i || flush_commit_i)
                        begin
                            state_d = FLUSHCSRorCOMMIT;
                        end
                        else 
                        begin

                            if (halt_csr_i)
                            begin
                                state_d = WFI_FLUSH;  
                            end

                            if (fence_i) 
                            begin
                                state_d = FENCE;
                            end 

                            if (fence_i_i)
                            begin
                                state_d = FENCE_I;
                            end 
                            if (sfence_vma_i)
                            begin
                                state_d = SFENCE_VMA;
                            end 

                            // if (fence_t_i)
                            // begin
                            //     state_d = FENCE_T;
                            // end 
                            
                            if (~(halt_csr_i|fence_i|fence_i_i|sfence_vma_i/*|fence_t_i*/) & resolved_branch_i.is_mispredict)
                            begin
                                state_d = MISBRANCH;
                            end 
                        
                        end
                    end   

            end

            FENCE: 
            begin
                halt_fsm = 1'b1;  
                set_pc_commit_o        = 1'b1;
                flush_if_o             = 1'b1;
                flush_id_o             = 1'b1;
                // flush_issue_o = 1'b1; 
                flush_unissued_instr_o = 1'b1;
                flush_re_order_buffer_o = 1'b1; 
                flush_ex_o             = 1'b1;
                flush_dcache_o = 1'b1;
                if (flush_dcache_ack_i)
                    state_d = IDLE;
                 
            end
          
            FENCE_I: 
            begin
                halt_fsm = 1'b1;  
                set_pc_commit_o        = 1'b1;
                flush_if_o             = 1'b1;
                flush_id_o             = 1'b1;
                // flush_issue_o = 1'b1; 
                flush_unissued_instr_o = 1'b1;
                flush_re_order_buffer_o = 1'b1; 
                flush_ex_o             = 1'b1;
                flush_icache_o         = 1'b1;
                flush_dcache_o = 1'b1;         // The DCACHE must be also flushed to enforce coherency between I$ and D$ 
                if (flush_dcache_ack_i)
                    state_d = IDLE;

            end
          
            // FENCE_T: 
            // begin
            //     halt_fsm = 1'b1;
            //     set_pc_commit_o        = 1'b1;
            //     flush_if_o             = 1'b1;
            //     flush_id_o             = 1'b1;
                // flush_issue_o = 1'b1; 
            //     flush_ex_o             = 1'b1;
            //     flush_re_order_buffer_o = 1'b1; 
            //     flush_bp_o             = 1'b1;
            //     flush_tlb_o = 1'b1; 
            //     flush_caches_and_internal_states_o = 1'b1;
            //     fence_t_state = 1'b1; 
            //     if (flush_dcache_ack_i)
            //         state_d = IDLE;
            // end
          
            SFENCE_VMA: 
            begin
              halt_fsm = 1'b1;
              set_pc_commit_o        = 1'b1;
              flush_if_o             = 1'b1;
              flush_id_o             = 1'b1;
              // flush_issue_o          = 1'b1; 
              flush_unissued_instr_o = 1'b1;
              flush_ex_o             = 1'b1;
              flush_tlb_o              =1'b1;
              // flush_tlb_command_o    = 1'b1;
              flush_re_order_buffer_o = 1'b1; 
              state_d = IDLE;  
            end
          
            FLUSHCSRorCOMMIT: 
            begin
                halt_fsm = 1'b1;
                set_pc_commit_o        = 1'b1;
                flush_if_o             = 1'b1;
                flush_id_o             = 1'b1;
                flush_ex_o             = 1'b1;
                // flush_issue_o = 1'b1; 
                flush_unissued_instr_o = 1'b1;
                flush_re_order_buffer_o = 1'b1; 
                state_d = IDLE;  
            end
          
            MISBRANCH: 
            begin
              flush_misbranch_instr_o = 1'b1;
              flush_unissued_instr_o = 1'b1; // flush speculative instructions due to the recognized misprediction
              flush_if_o             = 1'b1;
            //   flush_id_o             = 1'b1;
            //   flush_re_order_buffer_o = 1'b1;
              resolved_branch_o.is_mispredict = 1'b1;  // We send the misspredict outside only if i am serving the misbranch (otherwise it would be anyway flushed)

              // if there is an exception while processing a misbranch, serve it immediately
              // otherwise the exception_o signal generated by commit_stage could last too long and 
              // this could cause a double update of the mstatus.mpp register
              if (set_debug_pc_i) 
              begin
                  state_d = DEBUG;
              end
              else if (ex_valid_i) 
              begin
                state_d = EXCEPTION;
              end
              else begin
                state_d = IDLE; 
              end
            end

            ERET: 
            begin
              halt_fsm = 1'b1;
              flush_if_o             = 1'b1;
              flush_id_o             = 1'b1;
              flush_ex_o             = 1'b1;
              flush_unissued_instr_o = 1'b1;
              // flush_issue_o = 1'b1; 
              flush_re_order_buffer_o = 1'b1; 
              eret_o                 = 1'b1; 
              state_d = IDLE; 
            end

            EXCEPTION: 
            begin
              halt_fsm = 1'b1;
              flush_if_o             = 1'b1;
              flush_id_o             = 1'b1;
              // flush_issue_o = 1'b1; 
              flush_unissued_instr_o = 1'b1;
              flush_ex_o             = 1'b1;
              flush_re_order_buffer_o = 1'b1; 
              ex_valid_o             = 1'b1;  
              state_d = IDLE; 
            end

            DEBUG:
            begin
                set_debug_pc_o = 1'b1;
                halt_fsm = 1'b1;
                flush_if_o             = 1'b1;
                flush_id_o             = 1'b1;
                // flush_issue_o = 1'b1; 
                flush_unissued_instr_o = 1'b1;
                flush_ex_o             = 1'b1;
                flush_re_order_buffer_o = 1'b1; 
                ex_valid_o             = 1'b1;  
                state_d = IDLE; 
              end
  
            WFI_FLUSH: 
            begin 
                halt_fsm = 1'b1;
                set_pc_commit_o        = 1'b1;
                flush_if_o             = 1'b1;
                flush_id_o             = 1'b1;
                // flush_issue_o = 1'b1; 
                flush_unissued_instr_o = 1'b1;
                flush_ex_o             = 1'b1;
                flush_re_order_buffer_o = 1'b1; 
              
                if (!halt_csr_i)
                    state_d = IDLE; 
            end 
          
            default : 
                state_d = IDLE; 
        endcase
    end


    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (~rst_ni) begin
            state_q <= PREINIT;
            epc_q <= '0;
            commit_pc_q <= '0; 
            resolved_branch_q <= '0;
        end else begin
            state_q <= state_d;
            epc_q <= epc_d;
            commit_pc_q <= commit_pc_d;
            resolved_branch_q <= resolved_branch_i;  
            trap_vector_q   <= trap_vector_base_i;
        end
    end











































  // // active fence - high if we are currently flushing the dcache
  // logic fence_active_d, fence_active_q;
  // logic flush_dcache;
  // // Added fence_i_active state to track fence.i progress
  // logic fence_i_active_d, fence_i_active_q;

  // // ------------
  // // Flush CTRL
  // // ------------
  // always_comb begin : flush_ctrl
  //   fence_active_d         = fence_active_q;
  //   fence_i_active_d       = fence_i_active_q;
  //   set_pc_commit_o        = 1'b0;
  //   flush_if_o             = 1'b0;
  //   flush_unissued_instr_o = 1'b0;
  //   flush_id_o             = 1'b0;
  //   flush_ex_o             = 1'b0;
  //   flush_re_order_buffer_o= 1'b0;
  //   flush_dcache           = 1'b0;
  //   flush_icache_o         = 1'b0;
  //   flush_tlb_o            = 1'b0;
  //   flush_tlb_vvma_o       = 1'b0;
  //   flush_tlb_gvma_o       = 1'b0;
  //   flush_bp_o             = 1'b0;
  //   // ------------
  //   // Mis-predict
  //   // ------------
  //   // flush on mispredict
  //   if (resolved_branch_i.is_mispredict) begin
  //     // flush only un-issued instructions
  //     flush_unissued_instr_o = 1'b1;
  //     // and if stage
  //     flush_if_o             = 1'b1;
  //   end

  //   // ---------------------------------
  //   // FENCE
  //   // ---------------------------------
  //   if (fence_i) begin
  //     // this can be seen as a CSR instruction with side-effect
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;
  //     flush_re_order_buffer_o = 1'b1;
  //     // this is not needed in the case since we
  //     // have a write-through cache in this case
  //     if (CVA6Cfg.DcacheFlushOnFence) begin
  //       flush_dcache   = 1'b1;
  //       fence_active_d = 1'b1;
  //     end
  //   end

  //   // ---------------------------------
  //   // FENCE.I
  //   // ---------------------------------
  //   if (fence_i_i) begin
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;
  //     flush_re_order_buffer_o = 1'b1;
  //     flush_icache_o         = 1'b1;
  //     // this is not needed in the case since we
  //     // have a write-through cache in this case
  //     // When handling fence.i, flush both caches and activate fence_i state
  //     if (CVA6Cfg.DcacheFlushOnFence) begin
  //       flush_dcache = 1'b1;
  //       fence_active_d = 1'b1;
  //       fence_i_active_d = 1'b1;
  //     end
  //   end

  //   // this is not needed in the case since we
  //   // have a write-through cache in this case
  //   if (CVA6Cfg.DcacheFlushOnFence) begin
  //     // Wait for the acknowledge here
  //     // Deassert fence_i state only after DCache flush completes
  //     if (flush_dcache_ack_i && fence_i_active_q) begin
  //       fence_i_active_d = 1'b0;
  //     end
  //     if (flush_dcache_ack_i && fence_active_q) begin
  //       fence_active_d = 1'b0;
  //       // keep the flush dcache signal high as long as we didn't get the acknowledge from the cache
  //     end else if (fence_active_q) begin
  //       flush_dcache = 1'b1;
  //     end
  //   end
  //   // ---------------------------------
  //   // SFENCE.VMA
  //   // ---------------------------------
  //   if (CVA6Cfg.RVS && sfence_vma_i) begin
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;
  //     flush_re_order_buffer_o = 1'b1;

  //     if (CVA6Cfg.RVH && v_i) flush_tlb_vvma_o = 1'b1;
  //     else flush_tlb_o = 1'b1;
  //   end

  //   // ---------------------------------
  //   // HFENCE.VVMA
  //   // ---------------------------------
  //   if (CVA6Cfg.RVH && hfence_vvma_i) begin
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;

  //     flush_tlb_vvma_o       = 1'b1;
  //   end

  //   // ---------------------------------
  //   // HFENCE.GVMA
  //   // ---------------------------------
  //   if (CVA6Cfg.RVH && hfence_gvma_i) begin
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;

  //     flush_tlb_gvma_o       = 1'b1;
  //   end

  //   // ---------------------------------
  //   // CSR side effects and accelerate port
  //   // ---------------------------------
  //   // Set PC to commit stage and flush pipeline
  //   if (flush_csr_i || flush_acc_i) begin
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;
  //     flush_re_order_buffer_o = 1'b1;
  //   end else if (CVA6Cfg.RVA && flush_commit_i) begin
  //     set_pc_commit_o        = 1'b1;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;
  //     flush_re_order_buffer_o = 1'b1;
  //   end

  //   // ---------------------------------
  //   // 1. Exception
  //   // 2. Return from exception
  //   // ---------------------------------
  //   if (ex_valid_i || eret_i || (CVA6Cfg.DebugEn && set_debug_pc_i)) begin
  //     // don't flush pcgen as we want to take the exception: Flush PCGen is not a flush signal
  //     // for the PC Gen stage but instead tells it to take the PC we gave it
  //     set_pc_commit_o        = 1'b0;
  //     flush_if_o             = 1'b1;
  //     flush_unissued_instr_o = 1'b1;
  //     flush_id_o             = 1'b1;
  //     flush_ex_o             = 1'b1;
  //     flush_re_order_buffer_o = 1'b1;
  //     // this potentially reduces performance, but is needed
  //     // to suppress speculative fetches to virtual memory from
  //     // machine mode. TODO: remove when PMA checkers have been
  //     // added to the system
  //     flush_bp_o             = 1'b1;
  //   end
  // end

  // // ----------------------
  // // Halt Logic
  // // ----------------------
  // always_comb begin
  //   // halt the core if the fence is active
  //   halt_o = halt_csr_i || halt_acc_i || (CVA6Cfg.DcacheFlushOnFence && fence_active_q);
  //   // Halt frontend during fence.i to synchronize ICache/DCache flushes
  //   halt_frontend_o = fence_i_active_q;
  // end

  // // ----------------------
  // // Registers
  // // ----------------------
  // always_ff @(posedge clk_i or negedge rst_ni) begin
  //   if (~rst_ni) begin
  //     fence_active_q   <= 1'b0;
  //     fence_i_active_q <= 1'b0;
  //     flush_dcache_o   <= 1'b0;
  //   end else begin
  //     fence_active_q   <= fence_active_d;
  //     fence_i_active_q <= fence_i_active_d;
  //     // register on the flush signal, this signal might be critical
  //     flush_dcache_o   <= flush_dcache;
  //   end
  // end


endmodule
