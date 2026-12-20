const std = @import("std");
const root = @import("root.zig");

fn testBitcpy(instr: [3]u32, input: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var input_code = try root.parseCode(gpa, input);
    defer input_code.deinit(gpa);
    var expected_code = try root.parseCode(gpa, expected);
    defer expected_code.deinit(gpa);
    try root.bitcpy(gpa, &input_code, instr);
    try std.testing.expectEqualSlices(u8, expected_code.items, input_code.items);
}

test "small bitcpy simple" {
    try testBitcpy(
        .{ 0x9, 0x23, 0xb },
        "01234567 89abcdef",
        "01234567 8c09cdef 00000000 00",
    );
}
test "small bitcpy single bit" {
    try testBitcpy(
        .{ 0x21, 0x13, 0x1 },
        "00000000 ffffffff",
        "00008000 ffffffff 00000000 00",
    );
}
test "small bitcpy nice" {
    try testBitcpy(
        .{ 0x38, 0x08, 0x20 },
        "44 66666666 44 66 bbbbbbbb 66",
        "44 bbbbbbbb 44 66 bbbbbbbb 66 000000",
    );
}
test "small bitcpy overlapping" {
    try testBitcpy(
        .{ 0x04, 0x03, 0x20 },
        "01234567 89abcdef",
        "8091a2b3 c9abcdef 00",
    );
}

test "aligned bitcpy nice" {
    try testBitcpy(
        .{ 0x58, 0x08, 0x40 },
        "44 66666666 ffffffff 44 66 bbbbbbbb 00000000 66",
        "44 bbbbbbbb 00000000 44 66 bbbbbbbb 00000000 66",
    );
}
test "aligned bitcpy +1" {
    try testBitcpy(
        .{ 0x58, 0x08, 0x41 },
        "44 66666666 ffffffff 44 66 bbbbbbbb 00000000 77",
        "44 bbbbbbbb 00000000 54 66 bbbbbbbb 00000000 77",
    );
}
test "aligned bitcpy -1" {
    try testBitcpy(
        .{ 0x58, 0x08, 0x3f },
        "44 66666666 ffffffff 44 66 bbbbbbbb 00000000 77",
        "44 bbbbbbbb 00000008 44 66 bbbbbbbb 00000000 77",
    );
}
test "aligned bitcpy weird" {
    try testBitcpy(
        .{ 0x53, 0x03, 0x3e },
        "3 66666666 ffffffff 44 ff 0bbbbbbb 00000000 77",
        "b 0bbbbbbb 0000000e 44 ff 0bbbbbbb 00000000 77",
    );
}
test "aligned bitcpy overlapping" {
    try testBitcpy(
        .{ 0x05, 0x0d, 0x43 },
        "c0234567 89abcdef 012f4567 89abcdef",
        "c0212345 6789abcd ef014567 89abcdef",
    );
}
test "aligned bitcpy close to out of bounds" {
    try testBitcpy(
        .{ 0x20, 0x10, 0x40 },
        "01234567 89abcdef 01234567",
        "012389ab cdef0123 45674567",
    );
}

test "misaligned bitcpy" {
    try testBitcpy(
        .{ 0x53, 0x05, 0x3e },
        "3 66666666 ffffffff 44 ff 0bbbbbbb 000070",
        "3 2ceeeeee 2000c108 44 ff 0bbbbbbb 00007000",
    );
}
test "misaligned bitcpy overlapping" {
    try testBitcpy(
        .{ 0x05, 0x08, 0x43 },
        "01234567 89abcdef 0123",
        "01091a2b 3c4d5e6f 7873",
    );
}
test "misaligned bitcpy close to out of bounds" {
    try testBitcpy(
        .{ 0x20, 0x11, 0x40 },
        "01234567 89abcdef 01234567",
        "01230357 9bdf1246 8ace4567",
    );
}
