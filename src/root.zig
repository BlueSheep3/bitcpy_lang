const builtin = @import("builtin");
const std = @import("std");
const Io = std.Io;
const Alloc = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Context = syscall.Context;

pub const syscall = @import("syscall.zig");

test {
    _ = @import("tests.zig");
}

pub const ParseError = error{
    CloseCommentOutsideComment,
    UnexpectedChar,
} || Alloc.Error;

pub fn parseCode(gpa: Alloc, code: []const u8) ParseError!ArrayList(u8) {
    var bytes: ArrayList(u8) = .empty;
    errdefer bytes.deinit(gpa);
    var is_misaligned = false;
    var is_comment = false;

    var start_index: usize = 0;
    if (std.mem.startsWith(u8, code, "#!"))
        start_index = std.mem.findScalar(u8, code, '\n') orelse code.len;

    for (code[start_index..]) |c| {
        if (is_comment) {
            if (c == ']')
                is_comment = false;
        } else {
            switch (c) {
                '0'...'9' => try push4Bits(gpa, @intCast(c - '0'), &bytes, &is_misaligned),
                'a'...'f' => try push4Bits(gpa, @intCast(c - 'a' + 10), &bytes, &is_misaligned),
                'A'...'F' => try push4Bits(gpa, @intCast(c - 'A' + 10), &bytes, &is_misaligned),
                '\t', '\n', '\r', ' ' => {},
                '[' => is_comment = true,
                ']' => return ParseError.CloseCommentOutsideComment,
                else => return ParseError.UnexpectedChar,
            }
        }
    }
    return bytes;
}

fn push4Bits(gpa: Alloc, bits: u4, bytes: *ArrayList(u8), is_misaligned: *bool) Alloc.Error!void {
    if (is_misaligned.*) {
        const last = &bytes.items[bytes.items.len - 1];
        last.* |= @as(u8, bits) << 4;
        is_misaligned.* = false;
    } else {
        try bytes.append(gpa, bits);
        is_misaligned.* = true;
    }
}

pub const RunOptions = packed struct(u32) {
    trace_command: bool = false,
    trace_memory: bool = false,
    trace_syscall: bool = false,
    disable_dangerous_syscalls: bool = false,
    disable_all_syscalls: bool = false,
    _: u27 = 0,
};

pub const RunError = error{
    PcOutOfBounds,
} || Alloc.Error || Io.Writer.Error;

pub fn runProgram(gpa: Alloc, io: Io, bytes: *ArrayList(u8), opts: RunOptions) RunError!noreturn {
    // the first 0x100 bits of the program have special meaning.
    // this forces all of them to be in bounds, so the main loop
    // doesn't have to ever handle these weird edgecases.
    try ensureLen(gpa, bytes, 0x100);

    var ctx: Context = try .new(gpa, opts);
    defer ctx.deinit(gpa);

    while (true) {
        if (opts.trace_memory)
            try dumpProgramBytes(io, bytes.items);

        const pc: u32 = @bitCast(bytes.items[0..4].*);

        const instr = try readInstruction(bytes, pc);

        if (opts.trace_command)
            traceCommand(io, pc, instr) catch {};

        try bitcpyImpure(gpa, io, &ctx, bytes, instr);

        const updated_pc: u32 = @bitCast(bytes.items[0..4].*);
        const new_pc = std.math.add(u32, updated_pc, 0x60) catch return RunError.PcOutOfBounds;
        bytes.items[0..4].* = @bitCast(new_pc);
    }
}

fn readInstruction(bytes: *const ArrayList(u8), pc: u32) ![3]u32 {
    if (@divCeil(pc, 8) + 3 * 4 > bytes.items.len)
        return RunError.PcOutOfBounds;

    const bit_offset: u3 = @truncate(pc);
    if (bit_offset == 0) {
        return @bitCast(bytes.items[pc / 8 ..][0 .. 3 * 4].*);
    } else {
        const result_bytes = bytes.items[pc / 8 ..][0 .. 1 + 3 * 4].*;
        const result: u104 = @bitCast(result_bytes);
        const instruction: u96 = @truncate(result >> bit_offset);
        return @bitCast(instruction);
    }
}

pub fn bitcpyImpure(
    gpa: Alloc,
    io: Io,
    ctx: *Context,
    bytes: *ArrayList(u8),
    instr: [3]u32,
) Alloc.Error!void {
    try bitcpy(gpa, bytes, instr);

    // this condition guarantees that at least 1 bit was written to the bits in 0x20..0x40
    _, const dest, const count = instr;
    if (dest < 0x40 and dest +| count > 0x20 and count != 0)
        try syscall.doSyscallAtArg1(gpa, io, ctx, bytes);
}

// this is the pure version of bitcpyImpure, meaning it will never perform syscalls.
pub fn bitcpy(gpa: Alloc, bytes: *ArrayList(u8), instr: [3]u32) Alloc.Error!void {
    const source, const dest, const count = instr;
    const required_len = @as(u64, @max(source, dest)) + @max(@as(u64, count), 0x40);
    if (required_len > std.math.maxInt(u32)) return error.OutOfMemory; // TODO better error
    try ensureLen(gpa, bytes, @intCast(required_len));

    if (count < 0x40 - 8) {
        const source_bits: u64 = @bitCast(bytes.items[source / 8 ..][0..8].*);
        const dest_bits: u64 = @bitCast(bytes.items[dest / 8 ..][0..8].*);

        const mask = (@as(u64, 1) << @intCast(count)) - 1;
        const source_offset: u3 = @truncate(source);
        const dest_offset: u3 = @truncate(dest);
        const masked_source = ((source_bits >> source_offset) & mask) << dest_offset;
        const masked_dest = dest_bits & ~(mask << dest_offset);
        const result: u64 = masked_source | masked_dest;

        bytes.items[dest / 8 ..][0..8].* = @bitCast(result);
    } else if (source % 8 == dest % 8) {
        const offset: u3 = @truncate(source);
        const byte_count = @divCeil(count + offset, 8);
        std.debug.assert(byte_count >= 7);

        // read edges
        const first_source: u8 = bytes.items[source / 8];
        const first_dest: u8 = bytes.items[dest / 8];
        const last_source: u8 = bytes.items[source / 8 + byte_count - 1];
        const last_dest: u8 = bytes.items[dest / 8 + byte_count - 1];

        // copy everything except the edges
        @memmove(
            bytes.items[dest / 8 + 1 ..][0 .. byte_count - 2],
            bytes.items[source / 8 + 1 ..][0 .. byte_count - 2],
        );

        // write edges
        const first_mask = (@as(u8, 1) << offset) - 1;
        const first = (first_dest & first_mask) | (first_source & ~first_mask);
        var last_mask = (@as(u8, 1) << @truncate(count + offset)) - 1;
        if (last_mask == 0) last_mask = 0xff;
        const last = (last_dest & ~last_mask) | (last_source & last_mask);

        bytes.items[dest / 8] = first;
        bytes.items[dest / 8 + byte_count - 1] = last;
    } else {
        const source_offset: u3 = @truncate(source);
        const dest_offset: u3 = @truncate(dest);
        const rel_offset: i4 = @as(i4, source_offset) - @as(i4, dest_offset);
        const source_byte_count = @divCeil(count + source_offset, 8);
        const dest_byte_count = @divCeil(count + dest_offset, 8);
        std.debug.assert(source_byte_count >= 7 and dest_byte_count >= 7);
        std.debug.assert(@abs(@as(i64, source_byte_count) - @as(i64, dest_byte_count)) <= 1);

        // read edges
        const first_source: u16 = @bitCast(bytes.items[source / 8 ..][0..2].*);
        const first_dest: u8 = bytes.items[dest / 8];
        const last_source: u16 = @bitCast(bytes.items[source / 8 + source_byte_count - 2 ..][0..2].*);
        const last_dest: u8 = bytes.items[dest / 8 + dest_byte_count - 1];

        // copy everything except the edges to the roughly correct byte position,
        // but not quite the correct bit position
        // we don't need to worry about accidentally touching the edges,
        // since those will be fixed later
        const middle_byte_count = @min(source_byte_count, dest_byte_count);
        @memmove(
            bytes.items[dest / 8 ..][0..middle_byte_count],
            bytes.items[source / 8 ..][0..middle_byte_count],
        );

        // shift the individual bytes to the correct bit position
        // here, we consider each triple of bytes of the source around where the dest is,
        // apply the correct shift, and then write the middle byte
        var triple: [3]u8 = bytes.items[dest / 8 ..][0..3].*;
        for (0..dest_byte_count - 2) |i| {
            // don't copy index 0, because that was overwritten last iteration
            triple[1..3].* = bytes.items[dest / 8 + i ..][1..3].*;
            const shifted: u24 = std.math.shr(u24, @bitCast(triple), rel_offset);
            bytes.items[dest / 8 + i + 1] = @truncate(shifted >> 8);
            triple[0] = triple[1];
        }

        // write edges
        const first_mask = (@as(u8, 1) << dest_offset) - 1;
        const fs: u8 = @truncate(std.math.shr(u16, first_source, rel_offset));
        const first = (first_dest & first_mask) | (fs & ~first_mask);
        var last_mask = (@as(u8, 1) << @truncate(count + dest_offset)) - 1;
        if (last_mask == 0) last_mask = 0xff;
        const ls: u8 = @truncate(std.math.shr(u16, last_source, rel_offset));
        const last = (last_dest & ~last_mask) | (ls & last_mask);

        bytes.items[dest / 8] = first;
        bytes.items[dest / 8 + dest_byte_count - 1] = last;
    }
}

pub fn ensureLen(gpa: Alloc, bytes: *ArrayList(u8), required_bitlen: u32) Alloc.Error!void {
    const n = @divCeil(required_bitlen, 8) -| bytes.items.len;
    if (n > 0) {
        @branchHint(.unlikely);
        try bytes.appendNTimes(gpa, 0, n);
    }
}

pub fn traceCommand(io: Io, pc: u32, instr: [3]u32) Io.Writer.Error!void {
    var buffer = "at XXXXXXXX running: [XXXXXXXX XXXXXXXX XXXXXXXX]\n".*;
    buffer[3..][0..8].* = flippedHex(pc);
    buffer[22..][0..8].* = flippedHex(instr[0]);
    buffer[31..][0..8].* = flippedHex(instr[1]);
    buffer[40..][0..8].* = flippedHex(instr[2]);
    Io.File.stderr().writeStreamingAll(io, &buffer) catch return error.WriteFailed;
}

pub fn flippedHex(int: u32) [8]u8 {
    var chars: [8]u8 = undefined;
    const quads: [8]u4 = @bitCast(int);
    for (&chars, quads) |*c, q|
        c.* = "0123456789abcdef"[q];
    return chars;
}

pub fn dumpProgramBytes(io: Io, bytes: []const u8) Io.Writer.Error!void {
    var buffer: [2048]u8 = undefined;
    var file_writer = Io.File.stderr().writer(io, &buffer);
    const writer = &file_writer.interface;

    try writer.writeAll("\n");
    for (bytes, 0..) |byte, i| {
        const lower, const higher = @as([2]u4, @bitCast(byte));
        try writer.print("{x}{x}", .{ lower, higher });
        if (i % 4 == 3)
            try writer.writeAll(if (i % 0x20 == 0x1f) "\n" else " ");
    }
    if (bytes.len % 0x20 != 0)
        try writer.writeAll("\n");

    try writer.flush();
}
