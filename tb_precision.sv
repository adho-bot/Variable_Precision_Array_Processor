`timescale 1ns/1ps
`include "Definitions.sv"

// Testbench for specs/precision-encoding.md
// Drives Control_Unit + one PE_Main and checks:
//  - ADD at precision 16/4/8/12: result, untouched upper bits, exact cycle count, ready
//  - back-to-back reduced-precision ADDs: no carry leak (E2)
//  - [19:18]==00 keeps full-width behaviour (R7)
module tb_precision;

    localparam int DATA_WIDTH = 16;
    localparam int REG_DEPTH  = 8;

    logic clk = 0, rstn;
    always #5 clk = ~clk;

    logic [19:0] instruction;
    logic        instr_valid;

    // control wires
    logic [2:0] rs1_addr, rs2_addr, rd_addr;
    logic       wr_reg_en, rs2_sel, wb_sel, dataout_en, bittst, PE_enable, sra;
    logic [1:0] news_sel;
    logic [2:0] opcode, shift_amount;
    logic [3:0] bit_offset;
    logic [$clog2(DATA_WIDTH):0] counter;
    logic       ready;
    logic       data_wr, data_rd, piso_load, piso_shift, sipo_shift;
    logic [9:0] array_address;

    Control_Unit #(.DATA_WIDTH(DATA_WIDTH), .REG_DEPTH(REG_DEPTH)) cu (
        .i_clk(clk), .i_rstn(rstn),
        .i_instruction(instruction), .i_instr_valid(instr_valid),
        .o_rs1_addr(rs1_addr), .o_rs2_addr(rs2_addr), .o_rd_addr(rd_addr),
        .o_wr_reg_en(wr_reg_en), .o_rs2_sel(rs2_sel), .o_news_sel(news_sel),
        .o_wb_sel(wb_sel), .o_opcode(opcode), .o_counter(counter),
        .o_dataout_en(dataout_en), .o_data_wr(data_wr), .o_data_rd(data_rd),
        .o_Control_ready(ready),
        .o_piso_load(piso_load), .o_piso_shift(piso_shift), .o_sipo_shift(sipo_shift),
        .o_array_address(array_address),
        .o_PE_enable(PE_enable), .o_bittst(bittst),
        .o_shift_amount(shift_amount), .o_sra(sra),
        .o_bit_offset(bit_offset)
    );

    PE_Main #(.DATA_WIDTH(DATA_WIDTH), .REG_DEPTH(REG_DEPTH)) pe (
        .i_clk(clk), .i_rstn(rstn), .i_counter(counter),
        .i_data(1'b0), .o_data(),
        .i_north(1'b0), .i_east(1'b0), .i_south(1'b0), .i_west(1'b0), .o_news(),
        .i_rs1_addr(rs1_addr), .i_rs2_addr(rs2_addr), .i_rd_addr(rd_addr),
        .i_wr_en(wr_reg_en), .i_rs2_sel(rs2_sel), .i_news_sel(news_sel),
        .i_wb_sel(wb_sel), .i_opcode(opcode), .i_dataout_en(dataout_en),
        .i_bittst(bittst), .i_PE_enable(PE_enable),
        .i_shift_amount(shift_amount), .i_sra(sra),
        .i_bit_offset(bit_offset)
    );

    int errors = 0;

    // register file helpers (hierarchical access, bit i of reg r at r*16+i)
    task set_reg(input int r, input logic [15:0] val);
        for (int i = 0; i < 16; i++) pe.register_file_inst.rf_mem[r*16+i] = val[i];
    endtask

    function logic [15:0] get_reg(input int r);
        logic [15:0] v;
        for (int i = 0; i < 16; i++) v[i] = pe.register_file_inst.rf_mem[r*16+i];
        return v;
    endfunction

    // issue any instruction and count cycles spent in `count_state`
    task issue_instr(input logic [19:0] instr_word, input logic [3:0] count_state,
                     output int exec_cycles);
        instruction = instr_word;
        instr_valid = 1;
        @(posedge clk); #1;
        instr_valid = 0;
        exec_cycles = 0;
        while (!ready) begin
            if (cu.state == count_state) exec_cycles++;
            @(posedge clk); #1;
        end
    endtask

    // issue an R-type instruction and count R_EXECUTE cycles
    task issue_rtype(input logic [1:0] prec, input logic [2:0] op,
                     input int rs1, input int rs2, input int rd,
                     output int exec_cycles);
        issue_instr({prec, op, 3'(rs2), 4'b0000, 3'(rs1), 3'(rd), `OP_R_TYPE},
                    `R_EXECUTE, exec_cycles);
    endtask

    task check(input string name, input logic [15:0] got, input logic [15:0] exp);
        if (got !== exp) begin
            errors++;
            $display("FAIL %s: got %h expected %h", name, got, exp);
        end else
            $display("PASS %s: %h", name, got);
    endtask

    task check_cycles(input string name, input int got, input int exp);
        if (got !== exp) begin
            errors++;
            $display("FAIL %s cycles: got %0d expected %0d", name, got, exp);
        end else
            $display("PASS %s cycles: %0d", name, got);
    endtask

    // run one ADD test at a given precision; a/b/rd_init are window values
    // (w-bit numbers); the task places them MSB-aligned and checks the window
    task test_add(input string name, input logic [1:0] prec, input int width,
                  input logic [15:0] a, input logic [15:0] b,
                  input logic [15:0] rd_init);
        logic [15:0] exp;
        int cyc, off;
        off = 16 - width;
        set_reg(1, a << off);
        set_reg(2, b << off);
        set_reg(3, rd_init);
        issue_rtype(prec, `ADD, 1, 2, 3, cyc);
        // expected: w-bit sum in bits [15:off], low bits of rd untouched
        exp = ((a + b) << off) & 16'hFFFF;
        for (int i = 0; i < off; i++) exp[i] = rd_init[i];
        check(name, get_reg(3), exp);
        check_cycles(name, cyc, width);
        if (!ready) begin errors++; $display("FAIL %s: ready not reasserted", name); end
    endtask

    int cyc;
    logic [15:0] res;

    initial begin
        rstn = 0; instr_valid = 0; instruction = '0;
        repeat (3) @(posedge clk); #1;
        rstn = 1;
        repeat (2) @(posedge clk); #1;

        // Done item 2: ADD at all four precisions, result + upper bits + cycle count
        test_add("ADD prec16 (00)", `PREC_16, 16, 16'h1234, 16'h0468, 16'hAAAA);
        test_add("ADD prec4  (01)", `PREC_4,   4, 16'h0003, 16'h0004, 16'hBEE0);
        test_add("ADD prec8  (10)", `PREC_8,   8, 16'h0055, 16'h0022, 16'hC500);
        test_add("ADD prec12 (11)", `PREC_12, 12, 16'h0345, 16'h0123, 16'hF000);

        // Done item 3 / E2: back-to-back 4-bit ADDs, first generates carry-out
        // window is bits [15:12]
        set_reg(1, 16'hF000);
        set_reg(2, 16'h1000);
        set_reg(3, 16'h0000);
        issue_rtype(`PREC_4, `ADD, 1, 2, 3, cyc);   // F+1 = 0 with carry out
        check("carry op1 result", get_reg(3), 16'h0000);
        set_reg(1, 16'h1000);
        set_reg(2, 16'h1000);
        set_reg(4, 16'h0000);
        issue_rtype(`PREC_4, `ADD, 1, 2, 4, cyc);   // must be 2, not 3
        check("carry op2 no-leak", get_reg(4), 16'h2000);

        // Done item 4 / R7: [19:18]=00 full-width SUB behaves as before
        set_reg(1, 16'h00FF);
        set_reg(2, 16'h0F0F);
        set_reg(5, 16'h0000);
        issue_rtype(`PREC_16, `SUB, 2, 1, 5, cyc);  // rs1=2? note: result = opA - opB
        res = get_reg(5);
        check("SUB prec16", res, 16'h0F0F - 16'h00FF);
        check_cycles("SUB prec16", cyc, 16);

        // Done item 4 / E4: sign-dependent ops at reduced precision (window [15:4])
        // MSBTST on a negative 12-bit value: mask fills the window, runs 12 cycles
        set_reg(2, 16'hFFE0);                       // window value 0xFFE = -2
        set_reg(3, 16'h0000);
        issue_rtype(`PREC_12, `MSBTST, 0, 2, 3, cyc);
        check("MSBTST prec12 result", get_reg(3), 16'hFFF0);
        check_cycles("MSBTST prec12", cyc, 12);

        // SRA on a negative 12-bit value: sign-extends from bit 15, runs 12 cycles
        set_reg(1, 16'h8000);                       // window value 0x800
        set_reg(3, 16'h0000);
        issue_rtype(`PREC_12, `SRA, 1, 2, 3, cyc);  // shamt field = 2
        check("SRA prec12 result", get_reg(3), 16'hE000);   // window 0x800>>>2 = 0xE00
        check_cycles("SRA prec12", cyc, 12);

        // E4 full idiom: negative SUB then magnitude (MSBTST/XOR/SUB) at prec=12
        set_reg(1, 16'h0030);                       // window 3
        set_reg(2, 16'h0050);                       // window 5
        issue_rtype(`PREC_12, `SUB, 1, 2, 5, cyc);  // window: 3-5 = 0xFFE
        check("SUB neg prec12", get_reg(5), 16'hFFE0);
        issue_rtype(`PREC_12, `MSBTST, 0, 5, 3, cyc);
        issue_rtype(`PREC_12, `XORR, 5, 3, 4, cyc);
        issue_rtype(`PREC_12, `SUB, 4, 3, 5, cyc);  // |x| = (x^mask)-mask
        check("magnitude prec12", get_reg(5), 16'h0020);    // | -2 | = 2 in window

        // Done item 4: LOAD/STORE states last exactly w cycles at prec=01
        issue_instr({`PREC_4, 10'd0, 3'b000, 3'd1, `OP_LOAD}, `DATA_LOAD, cyc);
        check_cycles("DATA_LOAD prec4", cyc, 4);
        issue_instr({`PREC_4, 10'd0, 3'd1, 3'b000, `OP_STORE}, `STORE_DATA, cyc);
        check_cycles("STORE_DATA prec4", cyc, 4);

        if (errors == 0) $display("ALL TESTS PASSED");
        else $display("%0d TEST(S) FAILED", errors);
        $finish;
    end

    initial begin
        #100000;
        $display("TIMEOUT");
        $finish;
    end

endmodule
