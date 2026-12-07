// PICO-8 audio coprocessor block: a small VexiiRiscv (RV32IMC, cacheless)
// with 32 KB of program/data RAM, an 8 KB sound RAM the main CPU fills, a
// command FIFO in, a 48 kHz sample FIFO out and a status window back.
// Register map and protocol: pico8pocket include/p8p/audio_coproc.h.
`timescale 1ns/1ps
`default_nettype none

module p8audio_fifo #(parameter WIDTH = 32, parameter DEPTH_LOG2 = 9) (
    // First-word-fall-through FIFO with a synchronous-read RAM (one M10K
    // block or two) and a head register.  A popped head is refilled two
    // cycles later; both users pop far less often than that.
    input  wire             clk,
    input  wire             reset,
    input  wire             push,          // ignored when full
    input  wire [WIDTH-1:0] push_data,
    input  wire             pop,           // ignored without head_valid
    output reg  [WIDTH-1:0] head,
    output reg              head_valid,
    output wire [DEPTH_LOG2+1:0] used      // entries held, head included
);
    localparam DEPTH = 1 << DEPTH_LOG2;
    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [WIDTH-1:0] q;
    reg [DEPTH_LOG2-1:0] rd, wr;
    reg [DEPTH_LOG2:0]   stored;           // entries in mem, not yet in head
    reg                  loading;
    wire do_push = push && stored != DEPTH;
    wire do_pop  = pop && head_valid;
    assign used = stored + head_valid;
    always @(posedge clk) begin
        if (do_push)
            mem[wr] <= push_data;
        q <= mem[rd];
    end
    always @(posedge clk) begin
        if (reset) begin
            rd <= 0; wr <= 0; stored <= 0; loading <= 1'b0; head_valid <= 1'b0;
        end else begin
            if (do_push)
                wr <= wr + 1'b1;
            if (do_pop)
                head_valid <= 1'b0;
            loading <= 1'b0;
            if (loading) begin
                head       <= q;           // mem[rd], read with rd held
                head_valid <= 1'b1;
                rd         <= rd + 1'b1;
            end else if ((!head_valid || do_pop) && stored != 0) begin
                loading <= 1'b1;
            end
            stored <= stored + do_push - loading;
        end
    end
endmodule

module p8audio_ram (
    // 32 KB true dual-port RAM: port A reads (instruction fetch), port B
    // reads and writes with byte enables (loads, stores, firmware upload).
    // An explicit altsyncram for Quartus, which does not infer this shape;
    // a behavioral model for Verilator.  Both read with one cycle latency.
    input  wire        clk,
    input  wire [12:0] a_addr,
    output wire [31:0] a_q,
    input  wire [12:0] b_addr,
    input  wire        b_we,
    input  wire [3:0]  b_be,
    input  wire [31:0] b_data,
    output wire [31:0] b_q
);
`ifdef VERILATOR
    reg [31:0] mem [0:8191];
    reg [31:0] a_r, b_r;
    assign a_q = a_r;
    assign b_q = b_r;
    always @(posedge clk) begin
        a_r <= mem[a_addr];
        if (b_we) begin
            if (b_be[0]) mem[b_addr][7:0]   <= b_data[7:0];
            if (b_be[1]) mem[b_addr][15:8]  <= b_data[15:8];
            if (b_be[2]) mem[b_addr][23:16] <= b_data[23:16];
            if (b_be[3]) mem[b_addr][31:24] <= b_data[31:24];
        end
        b_r <= mem[b_addr];
    end
`else
    altsyncram #(
        .operation_mode                     ("BIDIR_DUAL_PORT"),
        .intended_device_family             ("Cyclone V"),
        .ram_block_type                     ("M10K"),
        .width_a                            (32),
        .widthad_a                          (13),
        .numwords_a                         (8192),
        .width_b                            (32),
        .widthad_b                          (13),
        .numwords_b                         (8192),
        .width_byteena_a                    (1),
        .width_byteena_b                    (4),
        .byte_size                          (8),
        .outdata_reg_a                      ("UNREGISTERED"),
        .outdata_reg_b                      ("UNREGISTERED"),
        .address_reg_b                      ("CLOCK0"),
        .indata_reg_b                       ("CLOCK0"),
        .wrcontrol_wraddress_reg_b          ("CLOCK0"),
        .byteena_reg_b                      ("CLOCK0"),
        .read_during_write_mode_mixed_ports ("DONT_CARE"),
        .read_during_write_mode_port_a      ("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_port_b      ("NEW_DATA_NO_NBE_READ"),
        .power_up_uninitialized             ("FALSE"),
        .lpm_type                           ("altsyncram")
    ) ram (
        .clock0     (clk),
        .address_a  (a_addr),
        .wren_a     (1'b0),
        .data_a     (32'd0),
        .q_a        (a_q),
        .address_b  (b_addr),
        .wren_b     (b_we),
        .byteena_b  (b_be),
        .data_b     (b_data),
        .q_b        (b_q),
        .aclr0 (1'b0), .aclr1 (1'b0), .addressstall_a (1'b0), .addressstall_b (1'b0),
        .byteena_a (1'b1), .clock1 (1'b1), .clocken0 (1'b1), .clocken1 (1'b1),
        .clocken2 (1'b1), .clocken3 (1'b1), .eccstatus (), .rden_a (1'b1),
        .rden_b (1'b1)
    );
`endif
endmodule

module p8audio (
    input  wire        clk,
    input  wire        reset,
    // Main CPU port: word registers, one-cycle read latency.
    input  wire        host_we,
    input  wire        host_re,
    input  wire [15:0] host_addr,      // byte offset, word aligned
    input  wire [31:0] host_wdata,
    output reg  [31:0] host_rdata,
    // 48 kHz mono samples to the output mixer.
    output wire        out_valid,
    output wire [15:0] out_data,
    input  wire        out_ready
);
    localparam ID = 32'h50384155;

    // ---------------- control ----------------
    reg run;
    wire cpu_reset = reset | ~run;

    // ---------------- memories ----------------
    reg [31:0] sound [0:2047];     // 8 KB
    reg [31:0] status[0:255];

    // ---------------- FIFOs ----------------
    wire        cmd_push = host_we && host_addr == 16'ha004;
    wire        cmd_pop;
    wire [31:0] cmd_head;
    wire        cmd_head_valid;
    wire [10:0] cmd_used;
    p8audio_fifo #(.WIDTH(32), .DEPTH_LOG2(9)) cmd_fifo (
        .clk(clk), .reset(cpu_reset), .push(cmd_push), .push_data(host_wdata),
        .pop(cmd_pop), .head(cmd_head), .head_valid(cmd_head_valid), .used(cmd_used));
    // The firmware sees words only once one is at the head, so a pop that
    // follows a nonzero count always gets data.
    wire [10:0] cmd_ready_words = cmd_head_valid ? cmd_used : 11'd0;

    wire        smp_push;
    wire [15:0] smp_push_data;
    wire [10:0] smp_used;
    p8audio_fifo #(.WIDTH(16), .DEPTH_LOG2(9)) out_fifo (
        .clk(clk), .reset(cpu_reset), .push(smp_push), .push_data(smp_push_data),
        .pop(out_ready), .head(out_data), .head_valid(out_valid), .used(smp_used));

    // ---------------- coprocessor buses ----------------
    wire        f_cmd_valid;
    wire [0:0]  f_cmd_id;
    wire [31:0] f_cmd_addr;
    reg         f_rsp_valid;
    reg  [0:0]  f_rsp_id;
    reg  [31:0] f_rsp_word;

    wire        l_cmd_valid, l_cmd_write, l_cmd_io, l_cmd_fromhart;
    wire [0:0]  l_cmd_id;
    wire [31:0] l_cmd_addr, l_cmd_data;
    wire [1:0]  l_cmd_size;
    wire [3:0]  l_cmd_mask;
    wire [15:0] l_cmd_uop;
    reg         l_rsp_valid;
    reg  [0:0]  l_rsp_id;
    reg  [31:0] l_rsp_data;

    reg  [31:0] cycles;
    reg  [31:0] reply, replies;

    wire [31:0] fetch_q;
    always @(posedge clk) begin
        f_rsp_valid <= !cpu_reset && f_cmd_valid;
        f_rsp_id    <= f_cmd_id;
    end
    always @(*) f_rsp_word = fetch_q;

    wire l_io    = l_cmd_addr[16];
    wire l_sound = !l_io && l_cmd_addr[15];
    wire l_ram   = !l_io && !l_cmd_addr[15];
    wire [15:0] io_off = l_cmd_addr[15:0];
    assign cmd_pop       = l_cmd_valid && l_io && !l_cmd_write && io_off == 16'h0004;
    assign smp_push      = l_cmd_valid && l_io && l_cmd_write && io_off == 16'h0000;
    assign smp_push_data = l_cmd_data[15:0];

    // Host writes to the coprocessor RAM only while it is held in reset,
    // so they share its load/store port.
    wire        ram_we   = cpu_reset ? (host_we && !host_addr[15])
                                     : (l_cmd_valid && l_ram && l_cmd_write);
    wire [12:0] ram_addr = cpu_reset ? host_addr[14:2] : l_cmd_addr[14:2];
    wire [31:0] ram_data = cpu_reset ? host_wdata : l_cmd_data;
    wire [3:0]  ram_mask = cpu_reset ? 4'hf : l_cmd_mask;
    wire [31:0] ram_q;
    reg  [31:0] sound_q;
    p8audio_ram ram (
        .clk(clk), .a_addr(f_cmd_addr[14:2]), .a_q(fetch_q),
        .b_addr(ram_addr), .b_we(ram_we), .b_be(ram_mask), .b_data(ram_data),
        .b_q(ram_q));
    always @(posedge clk) begin
        if (host_we && host_addr[15:13] == 3'b100)       // 0x8000-0x9fff
            sound[host_addr[12:2]] <= host_wdata;
        sound_q <= sound[l_cmd_addr[12:2]];
    end

    reg  [1:0]  l_src;  // 0 ram, 1 sound, 2 io
    reg  [31:0] io_q;
    always @(posedge clk) begin
        cycles      <= cpu_reset ? 32'd0 : cycles + 32'd1;
        l_rsp_valid <= !cpu_reset && l_cmd_valid;
        l_rsp_id    <= l_cmd_id;
        l_src       <= l_io ? 2'd2 : l_sound ? 2'd1 : 2'd0;
        case (io_off[4:0])
            5'h00: io_q <= smp_used >= 11'd512 ? 32'd0 : 32'd512 - smp_used;  // free output slots
            5'h04: io_q <= cmd_head;
            5'h08: io_q <= {21'd0, cmd_ready_words};
            default: io_q <= cycles;
        endcase
        if (l_cmd_valid && l_io && l_cmd_write) begin
            if (io_off == 16'h0010) begin
                reply   <= l_cmd_data;
                replies <= replies + 1'b1;
            end
            if (io_off[15:10] == 6'b000001)                 // 0x10400-0x107ff
                status[io_off[9:2]] <= l_cmd_data;
        end
        if (reset) replies <= 32'd0;
    end
    always @(*) begin
        case (l_src)
            2'd0: l_rsp_data = ram_q;
            2'd1: l_rsp_data = sound_q;
            default: l_rsp_data = io_q;
        endcase
    end

    // ---------------- host side ----------------
    always @(posedge clk) begin
        if (reset) run <= 1'b0;
        else if (host_we && host_addr == 16'ha000) run <= host_wdata[0];
        if (host_re) begin
            casez (host_addr)
                16'ha000: host_rdata <= {31'd0, run};
                16'ha004: host_rdata <= cmd_used >= 11'd512 ? 32'd0 : 32'd512 - cmd_used;
                16'ha008: host_rdata <= reply;
                16'ha00c: host_rdata <= ID;
                16'ha010: host_rdata <= replies;
                16'b1010_01??_????_????: host_rdata <= status[host_addr[9:2]];  // 0xa400-0xa7ff
                default:  host_rdata <= 32'd0;
            endcase
        end
    end

    AudioVexii_VexiiRiscv cpu (
        .PrivilegedPlugin_logic_rdtime                  (64'd0),
        .PrivilegedPlugin_logic_harts_0_int_m_timer     (1'b0),
        .PrivilegedPlugin_logic_harts_0_int_m_software  (1'b0),
        .PrivilegedPlugin_logic_harts_0_int_m_external  (1'b0),
        .FetchCachelessPlugin_logic_bus_cmd_valid       (f_cmd_valid),
        .FetchCachelessPlugin_logic_bus_cmd_ready       (1'b1),
        .FetchCachelessPlugin_logic_bus_cmd_payload_id  (f_cmd_id),
        .FetchCachelessPlugin_logic_bus_cmd_payload_address (f_cmd_addr),
        .FetchCachelessPlugin_logic_bus_rsp_valid       (f_rsp_valid),
        .FetchCachelessPlugin_logic_bus_rsp_payload_id  (f_rsp_id),
        .FetchCachelessPlugin_logic_bus_rsp_payload_error (1'b0),
        .FetchCachelessPlugin_logic_bus_rsp_payload_word (f_rsp_word),
        .LsuCachelessPlugin_logic_bus_cmd_valid         (l_cmd_valid),
        .LsuCachelessPlugin_logic_bus_cmd_ready         (1'b1),
        .LsuCachelessPlugin_logic_bus_cmd_payload_id    (l_cmd_id),
        .LsuCachelessPlugin_logic_bus_cmd_payload_write (l_cmd_write),
        .LsuCachelessPlugin_logic_bus_cmd_payload_address (l_cmd_addr),
        .LsuCachelessPlugin_logic_bus_cmd_payload_data  (l_cmd_data),
        .LsuCachelessPlugin_logic_bus_cmd_payload_size  (l_cmd_size),
        .LsuCachelessPlugin_logic_bus_cmd_payload_mask  (l_cmd_mask),
        .LsuCachelessPlugin_logic_bus_cmd_payload_io    (l_cmd_io),
        .LsuCachelessPlugin_logic_bus_cmd_payload_fromHart (l_cmd_fromhart),
        .LsuCachelessPlugin_logic_bus_cmd_payload_uopId (l_cmd_uop),
        .LsuCachelessPlugin_logic_bus_rsp_valid         (l_rsp_valid),
        .LsuCachelessPlugin_logic_bus_rsp_payload_id    (l_rsp_id),
        .LsuCachelessPlugin_logic_bus_rsp_payload_error (1'b0),
        .LsuCachelessPlugin_logic_bus_rsp_payload_data  (l_rsp_data),
        .clk   (clk),
        .reset (cpu_reset)
    );
endmodule
