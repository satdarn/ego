//! Two-pass assembler for Ego assembly source.

const std = @import("std");
const isa = @import("ego_isa");
const lexer = @import("lexer.zig");
const expr = @import("expr.zig");
const symbol = @import("symbol.zig");

const Token = lexer.Token;
pub const Section = symbol.Section;
pub const SymbolType = symbol.SymbolType;
pub const Symbol = symbol.Symbol;

/// Assembly options.
pub const Options = struct {
    /// I/O implementation used for `.include`. When null, includes are rejected.
    io: ?std.Io = null,
    /// Directory used to resolve relative include paths.
    base_dir: []const u8 = "",
    /// Symbol used as the default entry point.
    entry_symbol: []const u8 = "_start",
    /// Maximum nested include depth.
    max_include_depth: u32 = 32,
};

/// The result of assembling a source file.
pub const Assembly = struct {
    arena: std.heap.ArenaAllocator,
    text: []u8,
    data: []u8,
    bss_size: u32,
    entry: u32,
    symbols: []Symbol,

    /// Release all memory owned by the assembly.
    pub fn deinit(self: *Assembly) void {
        self.arena.deinit();
    }
};

const SymbolInfo = struct {
    name: []const u8,
    section: ?Section = null,
    offset: u32 = 0,
    value: u32 = 0,
    type: SymbolType = .none,
    global: bool = false,
    defined: bool = false,
    is_equ: bool = false,
    equ_expr: ?*expr.Expr = null,
    equ_stmt: usize = 0,
    evaluating: bool = false,
};

const LocalDef = struct {
    number: u8,
    stmt_index: usize,
    info: *SymbolInfo,
};

const Mnemonic = enum {
    add,
    sub,
    and_,
    or_,
    xor_,
    slt,
    sltu,
    mul,
    div,
    divu,
    rem,
    remu,
    sll,
    srl,
    sra,
    addi,
    andi,
    ori,
    xori,
    slti,
    sltiu,
    slli,
    srli,
    srai,
    lb,
    lh,
    lw,
    lbu,
    lhu,
    sb,
    sh,
    sw,
    beq,
    bne,
    blt,
    bge,
    bltu,
    bgeu,
    jal,
    jalr,
    lui,
    auipc,
    ecall,
    ebreak,
    eret,
    halt,
    csrrw,
    csrrs,
    csrrc,
    li,
    la,
    nop,
    mv,
    not,
    neg,
    j,
    call,
    ret,
    beqz,
    bnez,
    blez,
    bgez,
    bltz,
    bgtz,
    lla,
    csrr,
    csrw,
    csrs,
    csrc,
};

const mnemonic_names = [_]struct { name: []const u8, mnemonic: Mnemonic }{
    .{ .name = "add", .mnemonic = .add },
    .{ .name = "sub", .mnemonic = .sub },
    .{ .name = "and", .mnemonic = .and_ },
    .{ .name = "or", .mnemonic = .or_ },
    .{ .name = "xor", .mnemonic = .xor_ },
    .{ .name = "slt", .mnemonic = .slt },
    .{ .name = "sltu", .mnemonic = .sltu },
    .{ .name = "mul", .mnemonic = .mul },
    .{ .name = "div", .mnemonic = .div },
    .{ .name = "divu", .mnemonic = .divu },
    .{ .name = "rem", .mnemonic = .rem },
    .{ .name = "remu", .mnemonic = .remu },
    .{ .name = "sll", .mnemonic = .sll },
    .{ .name = "srl", .mnemonic = .srl },
    .{ .name = "sra", .mnemonic = .sra },
    .{ .name = "addi", .mnemonic = .addi },
    .{ .name = "andi", .mnemonic = .andi },
    .{ .name = "ori", .mnemonic = .ori },
    .{ .name = "xori", .mnemonic = .xori },
    .{ .name = "slti", .mnemonic = .slti },
    .{ .name = "sltiu", .mnemonic = .sltiu },
    .{ .name = "slli", .mnemonic = .slli },
    .{ .name = "srli", .mnemonic = .srli },
    .{ .name = "srai", .mnemonic = .srai },
    .{ .name = "lb", .mnemonic = .lb },
    .{ .name = "lh", .mnemonic = .lh },
    .{ .name = "lw", .mnemonic = .lw },
    .{ .name = "lbu", .mnemonic = .lbu },
    .{ .name = "lhu", .mnemonic = .lhu },
    .{ .name = "sb", .mnemonic = .sb },
    .{ .name = "sh", .mnemonic = .sh },
    .{ .name = "sw", .mnemonic = .sw },
    .{ .name = "beq", .mnemonic = .beq },
    .{ .name = "bne", .mnemonic = .bne },
    .{ .name = "blt", .mnemonic = .blt },
    .{ .name = "bge", .mnemonic = .bge },
    .{ .name = "bltu", .mnemonic = .bltu },
    .{ .name = "bgeu", .mnemonic = .bgeu },
    .{ .name = "jal", .mnemonic = .jal },
    .{ .name = "jalr", .mnemonic = .jalr },
    .{ .name = "lui", .mnemonic = .lui },
    .{ .name = "auipc", .mnemonic = .auipc },
    .{ .name = "ecall", .mnemonic = .ecall },
    .{ .name = "ebreak", .mnemonic = .ebreak },
    .{ .name = "eret", .mnemonic = .eret },
    .{ .name = "halt", .mnemonic = .halt },
    .{ .name = "csrrw", .mnemonic = .csrrw },
    .{ .name = "csrrs", .mnemonic = .csrrs },
    .{ .name = "csrrc", .mnemonic = .csrrc },
    .{ .name = "li", .mnemonic = .li },
    .{ .name = "la", .mnemonic = .la },
    .{ .name = "nop", .mnemonic = .nop },
    .{ .name = "mv", .mnemonic = .mv },
    .{ .name = "not", .mnemonic = .not },
    .{ .name = "neg", .mnemonic = .neg },
    .{ .name = "j", .mnemonic = .j },
    .{ .name = "call", .mnemonic = .call },
    .{ .name = "ret", .mnemonic = .ret },
    .{ .name = "beqz", .mnemonic = .beqz },
    .{ .name = "bnez", .mnemonic = .bnez },
    .{ .name = "blez", .mnemonic = .blez },
    .{ .name = "bgez", .mnemonic = .bgez },
    .{ .name = "bltz", .mnemonic = .bltz },
    .{ .name = "bgtz", .mnemonic = .bgtz },
    .{ .name = "lla", .mnemonic = .lla },
    .{ .name = "csrr", .mnemonic = .csrr },
    .{ .name = "csrw", .mnemonic = .csrw },
    .{ .name = "csrs", .mnemonic = .csrs },
    .{ .name = "csrc", .mnemonic = .csrc },
};

const InstrStmt = struct {
    mnemonic: Mnemonic,
    rd: isa.Reg = .r0,
    rs1: isa.Reg = .r0,
    rs2: isa.Reg = .r0,
    imm: ?*expr.Expr = null,
    mem_imm: ?*expr.Expr = null,
    mem_base: isa.Reg = .r0,
    csr: ?*expr.Expr = null,
    csr_known: ?isa.Csr = null,
};

const StmtKind = union(enum) {
    label: []const u8,
    local_label: u8,
    section: Section,
    globl: []const u8,
    local: []const u8,
    align_: *expr.Expr,
    byte: []*expr.Expr,
    half: []*expr.Expr,
    word: []*expr.Expr,
    ascii: []const u8,
    asciz: []const u8,
    space: *expr.Expr,
    equ: struct { name: []const u8, value: *expr.Expr },
    org: *expr.Expr,
    instr: InstrStmt,
};

const Stmt = struct {
    kind: StmtKind,
    line: u32 = 0,
    size: u32 = 0,
    li_words: u8 = 0,
};

const Phase = enum { pass1, pass2 };

const EvalCtx = struct {
    a: *Assembler,
    stmt_index: usize,
    pc: u32 = 0,
    phase: Phase,
};

const CsrOperand = struct {
    known: ?isa.Csr = null,
    expr: ?*expr.Expr = null,
};

const Assembler = struct {
    allocator: std.mem.Allocator,
    options: Options,
    stmts: std.ArrayList(Stmt),
    symbols: std.StringHashMap(*SymbolInfo),
    symbol_list: std.ArrayList(*SymbolInfo),
    globals: std.StringHashMap(void),
    locals: std.StringHashMap(void),
    local_defs: std.ArrayList(LocalDef),
    include_stack: std.ArrayList([]const u8),
    offsets: [3]u32 = .{ 0, 0, 0 },
    section_bases: [3]u32 = .{ 0, 0, 0 },
    current_section: Section = .text,
    pass2_text: []u8 = &.{},
    pass2_data: []u8 = &.{},

    fn init(allocator: std.mem.Allocator, options: Options) Assembler {
        return .{
            .allocator = allocator,
            .options = options,
            .stmts = std.ArrayList(Stmt).empty,
            .symbols = std.StringHashMap(*SymbolInfo).init(allocator),
            .symbol_list = std.ArrayList(*SymbolInfo).empty,
            .globals = std.StringHashMap(void).init(allocator),
            .locals = std.StringHashMap(void).init(allocator),
            .local_defs = std.ArrayList(LocalDef).empty,
            .include_stack = std.ArrayList([]const u8).empty,
        };
    }

    fn sectionIndex(self: *Assembler) usize {
        return @as(usize, @backingInt(self.current_section));
    }

    fn currentOffset(self: *Assembler) u32 {
        return self.offsets[self.sectionIndex()];
    }

    fn intExpr(self: *Assembler, value: i64) !*expr.Expr {
        const node = try self.allocator.create(expr.Expr);
        node.* = .{ .integer = value };
        return node;
    }

    fn parseSource(self: *Assembler, source: []const u8, base_dir: []const u8, depth: u32) anyerror!void {
        if (depth > self.options.max_include_depth) return error.IncludeCycle;
        const tokens = try lexer.tokenize(self.allocator, source);
        var i: usize = 0;
        while (i < tokens.len) {
            while (i < tokens.len and tokens[i].kind == .newline) i += 1;
            if (i >= tokens.len or tokens[i].kind == .eof) break;

            // Labels may precede an instruction on the same line.
            while (i + 1 < tokens.len and tokens[i + 1].kind == .colon and
                (tokens[i].kind == .identifier or tokens[i].kind == .integer))
            {
                const token = tokens[i];
                if (token.kind == .integer) {
                    try self.stmts.append(self.allocator, .{
                        .kind = .{ .local_label = @intCast(token.value) },
                        .line = token.line,
                    });
                } else {
                    try self.stmts.append(self.allocator, .{
                        .kind = .{ .label = token.text },
                        .line = token.line,
                    });
                }
                i += 2;
            }

            if (i >= tokens.len or tokens[i].kind == .newline or tokens[i].kind == .eof) {
                if (i < tokens.len and tokens[i].kind == .newline) i += 1;
                continue;
            }

            const token = tokens[i];
            if (token.kind != .identifier) return error.UnexpectedToken;
            if (token.text.len > 0 and token.text[0] == '.') {
                i = try self.parseDirective(tokens, i, base_dir, depth);
            } else {
                i = try self.parseInstruction(tokens, i);
            }

            if (i < tokens.len and tokens[i].kind == .newline) {
                i += 1;
            } else if (i < tokens.len and tokens[i].kind == .eof) {
                // end of input
            } else {
                return error.UnexpectedToken;
            }
        }
    }

    fn parseDirective(self: *Assembler, tokens: []const Token, index: usize, base_dir: []const u8, depth: u32) anyerror!usize {
        var pos = index;
        var line = Line{ .a = self, .tokens = tokens, .index = &pos };
        const directive = line.advance();
        const text = directive.text;

        if (std.mem.eql(u8, text, ".text")) {
            try self.addSimple(.{ .section = .text }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".data")) {
            try self.addSimple(.{ .section = .data }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".bss")) {
            try self.addSimple(.{ .section = .bss }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".section")) {
            const name = try line.ident();
            const section = sectionFromName(name) orelse return error.InvalidSection;
            try self.addSimple(.{ .section = section }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".globl") or std.mem.eql(u8, text, ".global")) {
            while (true) {
                const name = try line.ident();
                try self.addSimple(.{ .globl = name }, directive.line);
                if (line.peek().kind != .comma) break;
                _ = line.advance();
            }
            try line.end();
        } else if (std.mem.eql(u8, text, ".local")) {
            while (true) {
                const name = try line.ident();
                try self.addSimple(.{ .local = name }, directive.line);
                if (line.peek().kind != .comma) break;
                _ = line.advance();
            }
            try line.end();
        } else if (std.mem.eql(u8, text, ".align")) {
            const value = try line.expression();
            try self.addSimple(.{ .align_ = value }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".org")) {
            const value = try line.expression();
            try self.addSimple(.{ .org = value }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".space")) {
            const value = try line.expression();
            try self.addSimple(.{ .space = value }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".byte")) {
            const values = try self.parseExprList(&line);
            try self.addSimple(.{ .byte = values }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".half")) {
            const values = try self.parseExprList(&line);
            try self.addSimple(.{ .half = values }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".word")) {
            const values = try self.parseExprList(&line);
            try self.addSimple(.{ .word = values }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".ascii")) {
            const bytes = try self.parseStringList(&line);
            try self.addSimple(.{ .ascii = bytes }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".asciz")) {
            const bytes = try self.parseStringList(&line);
            try self.addSimple(.{ .asciz = bytes }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".equ")) {
            const name = try line.ident();
            try line.comma();
            const value = try line.expression();
            try self.addSimple(.{ .equ = .{ .name = name, .value = value } }, directive.line);
            try line.end();
        } else if (std.mem.eql(u8, text, ".include")) {
            const token = line.advance();
            if (token.kind != .string) return error.UnexpectedToken;
            const path = try lexer.decodeEscapes(self.allocator, token.text);
            try line.end();
            try self.includeFile(path, base_dir, depth);
        } else {
            return error.UnknownDirective;
        }

        return line.index.*;
    }

    fn includeFile(self: *Assembler, path: []const u8, base_dir: []const u8, depth: u32) anyerror!void {
        const io = self.options.io orelse return error.IncludeFailed;
        const resolved = if (std.fs.path.isAbsolute(path) or base_dir.len == 0)
            try self.allocator.dupe(u8, path)
        else
            try std.fs.path.join(self.allocator, &.{ base_dir, path });

        for (self.include_stack.items) |active| {
            if (std.mem.eql(u8, active, resolved)) return error.IncludeCycle;
        }

        try self.include_stack.append(self.allocator, resolved);
        defer _ = self.include_stack.pop();

        const source = std.Io.Dir.cwd().readFileAlloc(
            io,
            resolved,
            self.allocator,
            .limited(16 * 1024 * 1024),
        ) catch return error.IncludeFailed;

        const nested_base = std.fs.path.dirname(resolved) orelse "";
        try self.parseSource(source, nested_base, depth + 1);
    }

    fn addSimple(self: *Assembler, kind: StmtKind, line: u32) !void {
        try self.stmts.append(self.allocator, .{ .kind = kind, .line = line });
    }

    fn parseExprList(self: *Assembler, line: *Line) ![]*expr.Expr {
        var list = std.ArrayList(*expr.Expr).empty;
        while (true) {
            try list.append(self.allocator, try line.expression());
            if (line.peek().kind != .comma) break;
            _ = line.advance();
        }
        return list.toOwnedSlice(self.allocator);
    }

    fn parseStringList(self: *Assembler, line: *Line) ![]const u8 {
        var bytes = std.ArrayList(u8).empty;
        while (line.peek().kind == .string) {
            const token = line.advance();
            const decoded = try lexer.decodeEscapes(self.allocator, token.text);
            try bytes.appendSlice(self.allocator, decoded);
        }
        return bytes.toOwnedSlice(self.allocator);
    }

    fn parseInstruction(self: *Assembler, tokens: []const Token, index: usize) !usize {
        var pos = index;
        var line = Line{ .a = self, .tokens = tokens, .index = &pos };
        const token = line.advance();
        const mnemonic = mnemonicFromText(token.text) orelse return error.UnknownMnemonic;
        var instr = InstrStmt{ .mnemonic = mnemonic };
        try self.parseOperands(&line, &instr);
        try line.end();
        try self.stmts.append(self.allocator, .{
            .kind = .{ .instr = instr },
            .line = token.line,
        });
        return line.index.*;
    }

    fn parseOperands(self: *Assembler, line: *Line, instr: *InstrStmt) !void {
        switch (instr.mnemonic) {
            .add, .sub, .and_, .or_, .xor_, .slt, .sltu, .mul, .div, .divu, .rem, .remu, .sll, .srl, .sra => {
                instr.rd = try line.reg();
                try line.comma();
                instr.rs1 = try line.reg();
                try line.comma();
                instr.rs2 = try line.reg();
            },
            .addi, .andi, .ori, .xori, .slti, .sltiu => {
                instr.rd = try line.reg();
                try line.comma();
                instr.rs1 = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .slli, .srli, .srai => {
                instr.rd = try line.reg();
                try line.comma();
                instr.rs1 = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .lb, .lh, .lw, .lbu, .lhu => {
                instr.rd = try line.reg();
                try line.comma();
                const mem = try line.mem();
                instr.mem_imm = mem.addr;
                instr.mem_base = mem.base;
            },
            .sb, .sh, .sw => {
                instr.rs2 = try line.reg();
                try line.comma();
                const mem = try line.mem();
                instr.mem_imm = mem.addr;
                instr.mem_base = mem.base;
            },
            .beq, .bne, .blt, .bge, .bltu, .bgeu => {
                instr.rs1 = try line.reg();
                try line.comma();
                instr.rs2 = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .jal => {
                instr.rd = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .jalr => {
                instr.rd = try line.reg();
                try line.comma();
                const mem = try line.mem();
                instr.mem_imm = mem.addr;
                instr.mem_base = mem.base;
            },
            .lui, .auipc => {
                instr.rd = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .ecall, .ebreak, .eret, .halt => {},
            .csrrw, .csrrs, .csrrc => {
                instr.rd = try line.reg();
                try line.comma();
                const csr = try line.csrOperand();
                instr.csr = csr.expr;
                instr.csr_known = csr.known;
                try line.comma();
                instr.rs1 = try line.reg();
            },
            .li => {
                instr.rd = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .la, .lla => {
                instr.mnemonic = .la;
                instr.rd = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .nop => {
                instr.mnemonic = .addi;
                instr.rd = .r0;
                instr.rs1 = .r0;
                instr.imm = try self.intExpr(0);
            },
            .mv => {
                instr.mnemonic = .addi;
                instr.rd = try line.reg();
                try line.comma();
                instr.rs1 = try line.reg();
                instr.imm = try self.intExpr(0);
            },
            .not => {
                instr.mnemonic = .xori;
                instr.rd = try line.reg();
                try line.comma();
                instr.rs1 = try line.reg();
                instr.imm = try self.intExpr(-1);
            },
            .neg => {
                instr.mnemonic = .sub;
                instr.rd = try line.reg();
                try line.comma();
                instr.rs1 = .r0;
                instr.rs2 = try line.reg();
            },
            .j => {
                instr.mnemonic = .jal;
                instr.rd = .r0;
                instr.imm = try line.expression();
            },
            .call => {
                instr.mnemonic = .jal;
                instr.rd = .r1;
                instr.imm = try line.expression();
            },
            .ret => {
                instr.mnemonic = .jalr;
                instr.rd = .r0;
                instr.mem_base = .r1;
                instr.mem_imm = try self.intExpr(0);
            },
            .beqz => {
                instr.mnemonic = .beq;
                instr.rs1 = try line.reg();
                try line.comma();
                instr.rs2 = .r0;
                instr.imm = try line.expression();
            },
            .bnez => {
                instr.mnemonic = .bne;
                instr.rs1 = try line.reg();
                try line.comma();
                instr.rs2 = .r0;
                instr.imm = try line.expression();
            },
            .blez => {
                instr.mnemonic = .bge;
                instr.rs1 = .r0;
                instr.rs2 = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .bgez => {
                instr.mnemonic = .bge;
                instr.rs1 = try line.reg();
                try line.comma();
                instr.rs2 = .r0;
                instr.imm = try line.expression();
            },
            .bltz => {
                instr.mnemonic = .blt;
                instr.rs1 = try line.reg();
                try line.comma();
                instr.rs2 = .r0;
                instr.imm = try line.expression();
            },
            .bgtz => {
                instr.mnemonic = .blt;
                instr.rs1 = .r0;
                instr.rs2 = try line.reg();
                try line.comma();
                instr.imm = try line.expression();
            },
            .csrr => {
                instr.mnemonic = .csrrs;
                instr.rd = try line.reg();
                try line.comma();
                const csr = try line.csrOperand();
                instr.csr = csr.expr;
                instr.csr_known = csr.known;
                instr.rs1 = .r0;
            },
            .csrw, .csrs, .csrc => {
                instr.mnemonic = switch (instr.mnemonic) {
                    .csrw => .csrrw,
                    .csrs => .csrrs,
                    else => .csrrc,
                };
                instr.rd = .r0;
                const csr = try line.csrOperand();
                instr.csr = csr.expr;
                instr.csr_known = csr.known;
                try line.comma();
                instr.rs1 = try line.reg();
            },
        }
    }

    fn passOne(self: *Assembler) !void {
        self.offsets = .{ 0, 0, 0 };
        self.current_section = .text;

        for (self.stmts.items, 0..) |*stmt, index| {
            const ctx = EvalCtx{ .a = self, .stmt_index = index, .phase = .pass1 };
            switch (stmt.kind) {
                .label => |name| try self.defineLabel(name, stmt.line),
                .local_label => |number| try self.defineLocalLabel(number, index, stmt.line),
                .section => |section| self.current_section = section,
                .globl => |name| try self.markGlobal(name),
                .local => |name| try self.markLocal(name),
                .align_ => |value| {
                    const exponent = try self.eval(ctx, value);
                    if (exponent < 0 or exponent > 30) return error.InvalidAlignment;
                    const amount = try self.alignPadding(@intCast(exponent));
                    try self.advance(stmt, amount);
                },
                .org => |value| {
                    const address = try self.u32Value(try self.eval(ctx, value));
                    const current = self.currentOffset();
                    if (address < current) return error.InvalidAlignment;
                    try self.advance(stmt, address - current);
                },
                .byte => |values| try self.advance(stmt, @intCast(values.len)),
                .half => |values| try self.advance(stmt, @intCast(values.len * 2)),
                .word => |values| try self.advance(stmt, @intCast(values.len * 4)),
                .ascii => |bytes| try self.advance(stmt, @intCast(bytes.len)),
                .asciz => |bytes| try self.advance(stmt, @intCast(bytes.len + 1)),
                .space => |value| {
                    const amount = try self.u32Value(try self.eval(ctx, value));
                    try self.advance(stmt, amount);
                },
                .equ => |eq| try self.defineEqu(eq.name, eq.value, index, stmt.line),
                .instr => |instr| {
                    const size = try self.instrSize(ctx, &instr);
                    stmt.size = size;
                    stmt.li_words = if (instr.mnemonic == .li) (if (size == 4) 1 else 2) else 0;
                    try self.advance(stmt, size);
                },
            }
        }

        const text_size = self.offsets[0];
        const data_size = self.offsets[1];
        const data_base = try alignUp(text_size, 8);
        const bss_base = try alignUp(data_base +% data_size, 8);
        self.section_bases = .{ 0, data_base, bss_base };

        for (self.symbol_list.items) |info| {
            if (!info.is_equ) {
                if (info.section) |section| {
                    info.value = self.section_bases[@as(usize, @backingInt(section))] +% info.offset;
                }
            }
        }
    }

    fn passTwo(self: *Assembler, text_size: u32, data_size: u32) !struct { text: []u8, data: []u8 } {
        const text = try self.allocator.alloc(u8, text_size);
        const data = try self.allocator.alloc(u8, data_size);
        @memset(text, 0);
        @memset(data, 0);
        self.pass2_text = text;
        self.pass2_data = data;

        self.offsets = .{ 0, 0, 0 };
        self.current_section = .text;

        for (self.stmts.items, 0..) |*stmt, index| {
            const base = self.section_bases[@as(usize, @backingInt(self.current_section))];
            const ctx = EvalCtx{
                .a = self,
                .stmt_index = index,
                .pc = base +% self.currentOffset(),
                .phase = .pass2,
            };
            switch (stmt.kind) {
                .label, .local_label, .globl, .local, .equ => {},
                .section => |section| self.current_section = section,
                .align_, .org, .space => try self.advance(stmt, stmt.size),
                .byte => |values| {
                    try self.requireWritable();
                    const offset = self.currentOffset();
                    for (values, 0..) |value, i| {
                        const byte = try self.byteValue(try self.eval(ctx, value));
                        try self.writeBytes(self.current_section, offset + @as(u32, @intCast(i)), &[_]u8{byte});
                    }
                    try self.advance(stmt, stmt.size);
                },
                .half => |values| {
                    try self.requireWritable();
                    const offset = self.currentOffset();
                    for (values, 0..) |value, i| {
                        const half = try self.u16Value(try self.eval(ctx, value));
                        var bytes: [2]u8 = undefined;
                        std.mem.writeInt(u16, &bytes, half, .little);
                        try self.writeBytes(self.current_section, offset + @as(u32, @intCast(i * 2)), &bytes);
                    }
                    try self.advance(stmt, stmt.size);
                },
                .word => |values| {
                    try self.requireWritable();
                    const offset = self.currentOffset();
                    for (values, 0..) |value, i| {
                        const word = try self.u32Value(try self.eval(ctx, value));
                        var bytes: [4]u8 = undefined;
                        std.mem.writeInt(u32, &bytes, word, .little);
                        try self.writeBytes(self.current_section, offset + @as(u32, @intCast(i * 4)), &bytes);
                    }
                    try self.advance(stmt, stmt.size);
                },
                .ascii => |bytes| {
                    try self.requireWritable();
                    try self.writeBytes(self.current_section, self.currentOffset(), bytes);
                    try self.advance(stmt, stmt.size);
                },
                .asciz => |bytes| {
                    try self.requireWritable();
                    try self.writeBytes(self.current_section, self.currentOffset(), bytes);
                    try self.writeBytes(self.current_section, self.currentOffset() + @as(u32, @intCast(bytes.len)), &[_]u8{0});
                    try self.advance(stmt, stmt.size);
                },
                .instr => |instr| {
                    try self.emitInstruction(ctx, &instr, stmt);
                    try self.advance(stmt, stmt.size);
                },
            }
        }

        return .{ .text = text, .data = data };
    }

    fn advance(self: *Assembler, stmt: *Stmt, amount: u32) !void {
        const index = self.sectionIndex();
        const next = @as(u64, self.offsets[index]) + amount;
        if (next > std.math.maxInt(u32)) return error.SectionOverflow;
        self.offsets[index] = @intCast(next);
        stmt.size = amount;
    }

    fn alignPadding(self: *Assembler, exponent: u5) !u32 {
        const alignment = @as(u32, 1) << exponent;
        const current = self.currentOffset();
        const remainder = current % alignment;
        return if (remainder == 0) 0 else alignment - remainder;
    }

    fn defineLabel(self: *Assembler, name: []const u8, line: u32) !void {
        _ = line;
        const owned = try self.allocator.dupe(u8, name);
        if (self.symbols.get(owned) != null) return error.DuplicateSymbol;
        const info = try self.allocator.create(SymbolInfo);
        const section = self.current_section;
        info.* = .{
            .name = owned,
            .section = section,
            .offset = self.currentOffset(),
            .type = switch (section) {
                .text => .func,
                .data, .bss => .object,
            },
            .global = self.globals.contains(owned),
            .defined = true,
        };
        try self.symbols.put(owned, info);
        try self.symbol_list.append(self.allocator, info);
    }

    fn defineLocalLabel(self: *Assembler, number: u8, stmt_index: usize, line: u32) !void {
        const name = try std.fmt.allocPrint(self.allocator, ".L{}_{}", .{ number, stmt_index });
        const info = try self.allocator.create(SymbolInfo);
        const section = self.current_section;
        info.* = .{
            .name = name,
            .section = section,
            .offset = self.currentOffset(),
            .type = switch (section) {
                .text => .func,
                .data, .bss => .object,
            },
            .defined = true,
        };
        try self.symbols.put(name, info);
        try self.symbol_list.append(self.allocator, info);
        try self.local_defs.append(self.allocator, .{
            .number = number,
            .stmt_index = stmt_index,
            .info = info,
        });
        _ = line;
    }

    fn defineEqu(self: *Assembler, name: []const u8, value: *expr.Expr, stmt_index: usize, line: u32) !void {
        _ = line;
        const owned = try self.allocator.dupe(u8, name);
        if (self.symbols.get(owned) != null) return error.DuplicateSymbol;
        const info = try self.allocator.create(SymbolInfo);
        info.* = .{
            .name = owned,
            .is_equ = true,
            .equ_expr = value,
            .equ_stmt = stmt_index,
            .global = self.globals.contains(owned),
            .defined = true,
        };
        try self.symbols.put(owned, info);
        try self.symbol_list.append(self.allocator, info);
    }

    fn markGlobal(self: *Assembler, name: []const u8) !void {
        const owned = try self.allocator.dupe(u8, name);
        if (self.locals.contains(owned)) return error.DuplicateSymbol;
        try self.globals.put(owned, {});
        if (self.symbols.get(owned)) |info| info.global = true;
    }

    fn markLocal(self: *Assembler, name: []const u8) !void {
        const owned = try self.allocator.dupe(u8, name);
        if (self.globals.contains(owned)) return error.DuplicateSymbol;
        try self.locals.put(owned, {});
        if (self.symbols.get(owned)) |info| info.global = false;
    }

    fn instrSize(self: *Assembler, ctx: EvalCtx, instr: *const InstrStmt) !u32 {
        return switch (instr.mnemonic) {
            .li => blk: {
                const value = self.eval(ctx, instr.imm.?) catch |err| switch (err) {
                    error.UndefinedSymbol, error.UnresolvedSymbol => break :blk 8,
                    else => return err,
                };
                break :blk if (fitsImm15(value)) 4 else 8;
            },
            .la => 8,
            else => 4,
        };
    }

    fn eval(self: *Assembler, ctx: EvalCtx, node: *expr.Expr) anyerror!i64 {
        return switch (node.*) {
            .integer => |value| value,
            .symbol => |name| self.evalSymbol(ctx, name),
            .local_ref => |ref| self.evalLocalRef(ctx, ref.number, ref.forward),
            .unary_neg => |inner| -(try self.eval(ctx, inner)),
            .binary => |b| self.evalBinary(ctx, b.op, b.lhs, b.rhs),
        };
    }

    fn evalSymbol(self: *Assembler, ctx: EvalCtx, name: []const u8) !i64 {
        const info = self.symbols.get(name) orelse return error.UndefinedSymbol;
        if (info.is_equ) {
            if (info.evaluating) return error.InvalidExpression;
            info.evaluating = true;
            defer info.evaluating = false;
            var equ_ctx = ctx;
            equ_ctx.stmt_index = info.equ_stmt;
            return self.eval(equ_ctx, info.equ_expr.?);
        }
        if (ctx.phase == .pass1) return error.UnresolvedSymbol;
        if (!info.defined) return error.UndefinedSymbol;
        return info.value;
    }

    fn evalLocalRef(self: *Assembler, ctx: EvalCtx, number: u8, forward: bool) !i64 {
        if (ctx.phase == .pass1) return error.UnresolvedSymbol;
        if (forward) {
            for (self.local_defs.items) |def| {
                if (def.number == number and def.stmt_index > ctx.stmt_index) {
                    return def.info.value;
                }
            }
        } else {
            var found: ?*SymbolInfo = null;
            for (self.local_defs.items) |def| {
                if (def.number == number and def.stmt_index < ctx.stmt_index) {
                    found = def.info;
                }
            }
            if (found) |info| return info.value;
        }
        return error.UndefinedSymbol;
    }

    fn evalBinary(self: *Assembler, ctx: EvalCtx, op: expr.BinaryOp, lhs_node: *expr.Expr, rhs_node: *expr.Expr) !i64 {
        const lhs = try self.eval(ctx, lhs_node);
        const rhs = try self.eval(ctx, rhs_node);
        return switch (op) {
            .add => lhs +% rhs,
            .sub => lhs -% rhs,
            .mul => lhs *% rhs,
            .div => blk: {
                if (rhs == 0) return error.DivisionByZero;
                if (lhs == std.math.minInt(i64) and rhs == -1) return error.InvalidExpression;
                break :blk @divTrunc(lhs, rhs);
            },
            .rem => blk: {
                if (rhs == 0) return error.DivisionByZero;
                if (lhs == std.math.minInt(i64) and rhs == -1) return error.InvalidExpression;
                break :blk @rem(lhs, rhs);
            },
            .and_ => lhs & rhs,
            .or_ => lhs | rhs,
            .xor_ => lhs ^ rhs,
            .shl => shiftLeft(lhs, rhs),
            .shr => shiftRight(lhs, rhs),
        };
    }

    fn emitInstruction(self: *Assembler, ctx: EvalCtx, instr: *const InstrStmt, stmt: *Stmt) !void {
        const section = self.current_section;
        const offset = self.currentOffset();
        const pc = self.section_bases[@as(usize, @backingInt(section))] +% offset;
        var ictx = ctx;
        ictx.pc = pc;

        switch (instr.mnemonic) {
            .add, .sub, .and_, .or_, .xor_, .slt, .sltu, .mul, .div, .divu, .rem, .remu, .sll, .srl, .sra => {
                const op: isa.opcode.AluR = switch (instr.mnemonic) {
                    .add => .add,
                    .sub => .sub,
                    .and_ => .and_,
                    .or_ => .or_,
                    .xor_ => .xor_,
                    .slt => .slt,
                    .sltu => .sltu,
                    .mul => .mul,
                    .div => .div,
                    .divu => .divu,
                    .rem => .rem,
                    .remu => .remu,
                    .sll => .sll,
                    .srl => .srl,
                    else => .sra,
                };
                const word = try isa.encode(.{ .alu_r = .{
                    .rd = instr.rd,
                    .rs1 = instr.rs1,
                    .rs2 = instr.rs2,
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .addi, .andi, .ori, .xori, .slti, .sltiu => {
                const op: isa.opcode.AluI = switch (instr.mnemonic) {
                    .addi => .addi,
                    .andi => .andi,
                    .ori => .ori,
                    .xori => .xori,
                    .slti => .slti,
                    else => .sltiu,
                };
                const imm = try self.imm15(try self.eval(ictx, instr.imm.?));
                const word = try isa.encode(.{ .alu_i = .{
                    .rd = instr.rd,
                    .rs1 = instr.rs1,
                    .imm = imm,
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .slli, .srli, .srai => {
                const op: isa.opcode.ShiftOp = switch (instr.mnemonic) {
                    .slli => .sll,
                    .srli => .srl,
                    else => .sra,
                };
                const amount = try self.eval(ictx, instr.imm.?);
                if (amount < 0 or amount > 31) return error.ImmediateOutOfRange;
                const word = try isa.encode(.{ .shift_i = .{
                    .rd = instr.rd,
                    .rs1 = instr.rs1,
                    .shamt = @intCast(amount),
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .lb, .lh, .lw, .lbu, .lhu => {
                const op: isa.opcode.LoadOp = switch (instr.mnemonic) {
                    .lb => .lb,
                    .lh => .lh,
                    .lw => .lw,
                    .lbu => .lbu,
                    else => .lhu,
                };
                const imm = try self.imm15(try self.eval(ictx, instr.mem_imm.?));
                const word = try isa.encode(.{ .load = .{
                    .rd = instr.rd,
                    .rs1 = instr.mem_base,
                    .imm = imm,
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .sb, .sh, .sw => {
                const op: isa.opcode.StoreOp = switch (instr.mnemonic) {
                    .sb => .sb,
                    .sh => .sh,
                    else => .sw,
                };
                const imm = try self.imm15(try self.eval(ictx, instr.mem_imm.?));
                const word = try isa.encode(.{ .store = .{
                    .rs2 = instr.rs2,
                    .rs1 = instr.mem_base,
                    .imm = imm,
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .beq, .bne, .blt, .bge, .bltu, .bgeu => {
                const op: isa.opcode.BranchOp = switch (instr.mnemonic) {
                    .beq => .beq,
                    .bne => .bne,
                    .blt => .blt,
                    .bge => .bge,
                    .bltu => .bltu,
                    else => .bgeu,
                };
                const target = try self.eval(ictx, instr.imm.?);
                const delta = try self.relativeOffset(target, pc);
                const word = try isa.encode(.{ .branch = .{
                    .rs1 = instr.rs1,
                    .rs2 = instr.rs2,
                    .offset = delta,
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .jal => {
                const target = try self.eval(ictx, instr.imm.?);
                const delta = try self.relativeOffset(target, pc);
                const word = try isa.encode(.{ .jal = .{
                    .rd = instr.rd,
                    .offset = delta,
                } });
                try self.writeWord(section, offset, word);
            },
            .jalr => {
                const imm = try self.imm15(try self.eval(ictx, instr.mem_imm.?));
                const word = try isa.encode(.{ .jalr = .{
                    .rd = instr.rd,
                    .rs1 = instr.mem_base,
                    .imm = imm,
                } });
                try self.writeWord(section, offset, word);
            },
            .lui, .auipc => {
                const imm20 = try self.upperImm(try self.eval(ictx, instr.imm.?));
                const value = isa.instruction.UInstr{ .rd = instr.rd, .imm20 = imm20 };
                const word = if (instr.mnemonic == .lui)
                    try isa.encode(.{ .lui = value })
                else
                    try isa.encode(.{ .auipc = value });
                try self.writeWord(section, offset, word);
            },
            .ecall, .ebreak, .eret, .halt => {
                const op: isa.opcode.SystemOp = switch (instr.mnemonic) {
                    .ecall => .ecall,
                    .ebreak => .ebreak,
                    .eret => .eret,
                    else => .halt,
                };
                const word = try isa.encode(.{ .system = .{ .op = op } });
                try self.writeWord(section, offset, word);
            },
            .csrrw, .csrrs, .csrrc => {
                const op: isa.opcode.CsrOp = switch (instr.mnemonic) {
                    .csrrw => .rw,
                    .csrrs => .rs,
                    else => .rc,
                };
                const csr = try self.csrValue(ictx, instr);
                const word = try isa.encode(.{ .csr = .{
                    .rd = instr.rd,
                    .rs1 = instr.rs1,
                    .csr = csr,
                    .op = op,
                } });
                try self.writeWord(section, offset, word);
            },
            .li => {
                const value = try self.eval(ictx, instr.imm.?);
                if (stmt.li_words == 1) {
                    const imm = try self.imm15(value);
                    const word = try isa.encode(.{ .alu_i = .{
                        .rd = instr.rd,
                        .rs1 = .r0,
                        .imm = imm,
                        .op = .addi,
                    } });
                    try self.writeWord(section, offset, word);
                } else {
                    const parts = try liParts(value);
                    const upper = try isa.encode(.{ .lui = .{
                        .rd = instr.rd,
                        .imm20 = parts.upper,
                    } });
                    const lower = try isa.encode(.{ .alu_i = .{
                        .rd = instr.rd,
                        .rs1 = instr.rd,
                        .imm = parts.lower,
                        .op = .addi,
                    } });
                    try self.writeWord(section, offset, upper);
                    try self.writeWord(section, offset + 4, lower);
                }
            },
            .la => {
                const target = try self.eval(ictx, instr.imm.?);
                const parts = try pcrelParts(target, pc);
                const upper = try isa.encode(.{ .auipc = .{
                    .rd = instr.rd,
                    .imm20 = parts.upper,
                } });
                const lower = try isa.encode(.{ .alu_i = .{
                    .rd = instr.rd,
                    .rs1 = instr.rd,
                    .imm = parts.lower,
                    .op = .addi,
                } });
                try self.writeWord(section, offset, upper);
                try self.writeWord(section, offset + 4, lower);
            },
            else => return error.UnknownMnemonic,
        }
    }

    fn csrValue(self: *Assembler, ctx: EvalCtx, instr: *const InstrStmt) !isa.Csr {
        if (instr.csr_known) |csr| return csr;
        const value = try self.eval(ctx, instr.csr.?);
        if (value < 0 or value > 0xFFF) return error.InvalidCsr;
        return @fromBackingInt(@as(u12, @intCast(value)));
    }

    fn imm15(self: *Assembler, value: i64) !i16 {
        _ = self;
        if (!fitsImm15(value)) return error.ImmediateOutOfRange;
        return @intCast(value);
    }

    fn upperImm(self: *Assembler, value: i64) !u20 {
        _ = self;
        if (value >= 0 and value <= 0xFFFFF) return @intCast(value);
        if (value >= -0x8000_0000 and value <= 0xFFFF_FFFF) {
            const bits: u32 = @truncate(@as(u64, @bitCast(value)));
            if ((bits & 0xFFF) == 0) return @intCast((bits >> 12) & 0xFFFFF);
        }
        return error.ImmediateOutOfRange;
    }

    fn relativeOffset(self: *Assembler, target: i64, pc: u32) !i32 {
        _ = self;
        const delta = target - @as(i64, pc);
        if (delta < std.math.minInt(i32) or delta > std.math.maxInt(i32)) {
            return error.ImmediateOutOfRange;
        }
        return @intCast(delta);
    }

    fn u32Value(self: *Assembler, value: i64) !u32 {
        _ = self;
        if (value < std.math.minInt(i32) or value > std.math.maxInt(u32)) {
            return error.ImmediateOutOfRange;
        }
        return @truncate(@as(u64, @bitCast(value)));
    }

    fn u16Value(self: *Assembler, value: i64) !u16 {
        _ = self;
        if (value < std.math.minInt(i16) or value > std.math.maxInt(u16)) {
            return error.ImmediateOutOfRange;
        }
        return @truncate(@as(u64, @bitCast(value)));
    }

    fn byteValue(self: *Assembler, value: i64) !u8 {
        _ = self;
        if (value < std.math.minInt(i8) or value > std.math.maxInt(u8)) {
            return error.ImmediateOutOfRange;
        }
        return @truncate(@as(u64, @bitCast(value)));
    }

    fn requireWritable(self: *Assembler) !void {
        if (self.current_section == .bss) return error.BssInitialized;
    }

    fn writeWord(self: *Assembler, section: Section, offset: u32, word: u32) !void {
        var bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &bytes, word, .little);
        try self.writeBytes(section, offset, &bytes);
    }

    fn writeBytes(self: *Assembler, section: Section, offset: u32, bytes: []const u8) !void {
        const buffer = switch (section) {
            .text => self.textBuffer(),
            .data => self.dataBuffer(),
            .bss => return error.BssInitialized,
        };
        const end = @as(u64, offset) + bytes.len;
        if (end > buffer.len) return error.SectionOverflow;
        @memcpy(buffer[@intCast(offset)..][0..bytes.len], bytes);
    }

    fn textBuffer(self: *Assembler) []u8 {
        return self.pass2_text;
    }

    fn dataBuffer(self: *Assembler) []u8 {
        return self.pass2_data;
    }
};

const Line = struct {
    a: *Assembler,
    tokens: []const Token,
    index: *usize,

    fn peek(self: *Line) Token {
        return self.tokens[self.index.*];
    }

    fn advance(self: *Line) Token {
        const token = self.tokens[self.index.*];
        if (token.kind != .eof) self.index.* += 1;
        return token;
    }

    fn expect(self: *Line, kind: lexer.Kind) !Token {
        const token = self.advance();
        if (token.kind != kind) return error.UnexpectedToken;
        return token;
    }

    fn ident(self: *Line) ![]const u8 {
        const token = try self.expect(.identifier);
        return token.text;
    }

    fn reg(self: *Line) !isa.Reg {
        const token = try self.expect(.identifier);
        return isa.Reg.parse(token.text) orelse return error.InvalidRegister;
    }

    fn comma(self: *Line) !void {
        _ = try self.expect(.comma);
    }

    fn expression(self: *Line) !*expr.Expr {
        var parser = expr.Parser{
            .allocator = self.a.allocator,
            .tokens = self.tokens,
            .index = self.index,
        };
        return parser.parse();
    }

    fn mem(self: *Line) !struct { addr: *expr.Expr, base: isa.Reg } {
        if (self.peek().kind == .lparen) {
            _ = self.advance();
            const base = try self.reg();
            _ = try self.expect(.rparen);
            return .{ .addr = try self.a.intExpr(0), .base = base };
        }
        const addr = try self.expression();
        if (self.peek().kind != .lparen) return error.InvalidOperand;
        _ = self.advance();
        const base = try self.reg();
        _ = try self.expect(.rparen);
        return .{ .addr = addr, .base = base };
    }

    fn csrOperand(self: *Line) !CsrOperand {
        const token = self.peek();
        if (token.kind == .identifier) {
            if (csrFromName(token.text)) |csr| {
                _ = self.advance();
                return .{ .known = csr };
            }
        }
        return .{ .expr = try self.expression() };
    }

    fn end(self: *Line) !void {
        const token = self.peek();
        if (token.kind != .newline and token.kind != .eof) return error.UnexpectedToken;
    }
};

fn mnemonicFromText(text: []const u8) ?Mnemonic {
    inline for (mnemonic_names) |entry| {
        if (std.mem.eql(u8, text, entry.name)) return entry.mnemonic;
    }
    return null;
}

fn sectionFromName(name: []const u8) ?Section {
    if (std.mem.eql(u8, name, ".text") or std.mem.eql(u8, name, "text")) return .text;
    if (std.mem.eql(u8, name, ".data") or std.mem.eql(u8, name, "data")) return .data;
    if (std.mem.eql(u8, name, ".bss") or std.mem.eql(u8, name, "bss")) return .bss;
    return null;
}

fn csrFromName(name: []const u8) ?isa.Csr {
    if (std.mem.eql(u8, name, "mstatus")) return .mstatus;
    if (std.mem.eql(u8, name, "mepc")) return .mepc;
    if (std.mem.eql(u8, name, "mcause")) return .mcause;
    if (std.mem.eql(u8, name, "mtvec")) return .mtvec;
    if (std.mem.eql(u8, name, "mie")) return .mie;
    if (std.mem.eql(u8, name, "mip")) return .mip;
    if (std.mem.eql(u8, name, "mtval")) return .mtval;
    if (std.mem.eql(u8, name, "mscratch")) return .mscratch;
    return null;
}

fn fitsImm15(value: i64) bool {
    return value >= -16384 and value <= 16383;
}

fn shiftLeft(lhs: i64, rhs: i64) i64 {
    if (rhs < 0 or rhs >= 64) return 0;
    const bits: u64 = @bitCast(lhs);
    return @bitCast(bits << @intCast(rhs));
}

fn shiftRight(lhs: i64, rhs: i64) i64 {
    if (rhs < 0) return 0;
    if (rhs >= 64) return if (lhs < 0) -1 else 0;
    return lhs >> @intCast(rhs);
}

fn alignUp(value: u32, alignment: u32) !u32 {
    if (alignment == 0) return error.InvalidAlignment;
    const remainder = value % alignment;
    if (remainder == 0) return value;
    const next = @as(u64, value) + (alignment - remainder);
    if (next > std.math.maxInt(u32)) return error.SectionOverflow;
    return @intCast(next);
}

const LiParts = struct { upper: u20, lower: i16 };

fn liParts(value: i64) !LiParts {
    if (value < std.math.minInt(i32) or value > std.math.maxInt(u32)) {
        return error.ImmediateOutOfRange;
    }
    const bits: u32 = @truncate(@as(u64, @bitCast(value)));
    const lower_bits: u32 = bits & 0xFFF;
    const lower_signed: i32 = @as(i32, @bitCast(lower_bits << 20)) >> 20;
    const upper: u32 = (bits -% @as(u32, @bitCast(lower_signed))) >> 12;
    if (upper > 0xFFFFF) return error.ImmediateOutOfRange;
    return .{
        .upper = @intCast(upper),
        .lower = @intCast(lower_signed),
    };
}

const PcrelParts = struct { upper: u20, lower: i16 };

fn pcrelParts(target: i64, pc: u32) !PcrelParts {
    const delta = target - @as(i64, pc);
    if (delta < std.math.minInt(i32) or delta > std.math.maxInt(i32)) {
        return error.ImmediateOutOfRange;
    }
    const lower_bits: u32 = @as(u32, @truncate(@as(u64, @bitCast(delta)))) & 0xFFF;
    const lower_signed: i32 = @as(i32, @bitCast(lower_bits << 20)) >> 20;
    const upper = @divTrunc(delta - @as(i64, lower_signed), 4096);
    if (upper < -0x80000 or upper > 0x7FFFF) return error.ImmediateOutOfRange;
    return .{
        .upper = @intCast(@as(u32, @bitCast(@as(i32, @intCast(upper)))) & 0xFFFFF),
        .lower = @intCast(lower_signed),
    };
}

/// Assemble `source` into text/data/bss and a symbol table.
pub fn assemble(backing_allocator: std.mem.Allocator, source: []const u8, options: Options) !Assembly {
    var arena = std.heap.ArenaAllocator.init(backing_allocator);
    errdefer arena.deinit();
    const allocator = arena.allocator();

    var a = Assembler.init(allocator, options);
    try a.parseSource(source, options.base_dir, 0);
    try a.passOne();

    const text_size = a.offsets[0];
    const data_size = a.offsets[1];
    const bss_size = a.offsets[2];

    const buffers = try a.passTwo(text_size, data_size);

    // Resolve equate values now that all labels have addresses.
    for (a.symbol_list.items) |info| {
        if (info.is_equ) {
            const ctx = EvalCtx{
                .a = &a,
                .stmt_index = info.equ_stmt,
                .phase = .pass2,
            };
            const value = try a.eval(ctx, info.equ_expr.?);
            info.value = @truncate(@as(u64, @bitCast(value)));
        }
    }

    var entry: u32 = 0;
    if (options.entry_symbol.len > 0) {
        if (a.symbols.get(options.entry_symbol)) |info| {
            entry = info.value;
        }
    }
    if ((entry & 3) != 0) return error.EntryPointMisaligned;

    const symbols = try allocator.alloc(Symbol, a.symbol_list.items.len);
    for (a.symbol_list.items, 0..) |info, i| {
        symbols[i] = .{
            .name = info.name,
            .value = info.value,
            .size = 0,
            .type = if (info.is_equ) .none else info.type,
            .global = info.global,
        };
    }

    return .{
        .arena = arena,
        .text = buffers.text,
        .data = buffers.data,
        .bss_size = bss_size,
        .entry = entry,
        .symbols = symbols,
    };
}
