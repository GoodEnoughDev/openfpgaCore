// PICO-8 audio coprocessor block: a small VexiiRiscv (RV32IMC, cacheless)
// with 32 KB of program/data RAM, an 8 KB sound RAM the main CPU fills, a
// command FIFO in, a 48 kHz sample FIFO out and a status window back.
// Register map and protocol: pico8pocket include/p8p/audio_coproc.h.
`timescale 1ns/1ps
`default_nettype none

module p8audio_fifo #(parameter WIDTH = 32, parameter DEPTH_LOG2 = 9) (
    input  wire             clk,
    input  wire             reset,
    input  wire             push,
    input  wire [WIDTH-1:0] push_data,
    input  wire             pop,
    output wire [WIDTH-1:0] head,
    output reg  [DEPTH_LOG2:0] count
);
    reg [WIDTH-1:0] mem [0:(1<<DEPTH_LOG2)-1];
    reg [DEPTH_LOG2-1:0] rd, wr;
    assign head = mem[rd];
    always @(posedge clk) begin
        if (reset) begin
            rd <= 0; wr <= 0; count <= 0;
        end else begin
            if (push && count != (1 << DEPTH_LOG2)) begin
                mem[wr] <= push_data;
                wr <= wr + 1'b1;
            end
            if (pop && count != 0)
                rd <= rd + 1'b1;
            count <= count + (push && count != (1 << DEPTH_LOG2)) - (pop && count != 0);
        end
    end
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
    reg [31:0] ram   [0:8191];     // 32 KB
    reg [31:0] sound [0:2047];     // 8 KB
    reg [31:0] status[0:255];

    // ---------------- FIFOs ----------------
    wire        cmd_push = host_we && host_addr == 16'ha004;
    wire        cmd_pop;
    wire [31:0] cmd_head;
    wire [9:0]  cmd_count;
    p8audio_fifo #(.WIDTH(32), .DEPTH_LOG2(9)) cmd_fifo (
        .clk(clk), .reset(cpu_reset), .push(cmd_push), .push_data(host_wdata),
        .pop(cmd_pop), .head(cmd_head), .count(cmd_count));

    wire        smp_push;
    wire [15:0] smp_push_data;
    wire [9:0]  smp_count;
    p8audio_fifo #(.WIDTH(16), .DEPTH_LOG2(9)) out_fifo (
        .clk(clk), .reset(cpu_reset), .push(smp_push), .push_data(smp_push_data),
        .pop(out_valid && out_ready), .head(out_data), .count(smp_count));
    assign out_valid = smp_count != 0;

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

    always @(posedge clk) begin
        f_rsp_valid <= !cpu_reset && f_cmd_valid;
        f_rsp_id    <= f_cmd_id;
        f_rsp_word  <= ram[f_cmd_addr[14:2]];
    end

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
    reg  [31:0] ram_q, sound_q;
    always @(posedge clk) begin
        if (ram_we) begin
            if (ram_mask[0]) ram[ram_addr][7:0]   <= ram_data[7:0];
            if (ram_mask[1]) ram[ram_addr][15:8]  <= ram_data[15:8];
            if (ram_mask[2]) ram[ram_addr][23:16] <= ram_data[23:16];
            if (ram_mask[3]) ram[ram_addr][31:24] <= ram_data[31:24];
        end
        ram_q <= ram[ram_addr];
    end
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
            5'h00: io_q <= {22'd0, 10'd512 - smp_count};
            5'h04: io_q <= cmd_head;
            5'h08: io_q <= {22'd0, cmd_count};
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
                16'ha004: host_rdata <= {22'd0, 10'd512 - cmd_count};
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
