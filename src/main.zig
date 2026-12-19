const std = @import("std");
const Io = std.Io;
const Alloc = std.mem.Allocator;
const ArrayList = std.ArrayList;

const bitcpy = @import("bitcpy");

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const parsed = parseArgs(args) orelse return 2;
    switch (parsed) {
        .help => try printHelp(init.io),
        .version => try printVersion(init.io),
        .run => |r| {
            var bytes = b: {
                const code = try readFile(init.gpa, init.io, r.filename);
                defer init.gpa.free(code);
                break :b try bitcpy.parseCode(init.gpa, code);
            };
            defer bytes.deinit(init.gpa);
            try bitcpy.runProgram(init.gpa, init.io, &bytes, r.opts);
        },
    }
    return 0;
}

fn readFile(gpa: Alloc, io: Io, filename: []const u8) ![]u8 {
    const file = try Io.Dir.cwd().openFile(io, filename, .{ .allow_directory = false });
    defer file.close(io);
    const stat = try file.stat(io);
    var buffer = try gpa.alloc(u8, @intCast(stat.size));
    const count = try file.readPositionalAll(io, buffer, 0);
    return buffer[0..count];
}

const ParseArgsResult = union(enum) {
    help,
    version,
    run: struct {
        filename: []const u8,
        extraargs: []const []const u8,
        opts: bitcpy.RunOptions,
    },
};

fn parseArgs(args: []const []const u8) ?ParseArgsResult {
    var opts: bitcpy.RunOptions = .{};

    var i: usize = 1; // skip the path of the interpreter
    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (arg.len != 0 and arg[0] != '-')
            break;

        if (std.mem.eql(u8, arg, "--")) {
            i += 1;
            break;
        }

        if (isArg(arg, "-h", "--help")) {
            return .help;
        } else if (isArg(arg, "-v", "--version")) {
            return .version;
        } else if (isArg(arg, "-xc", "--tracecmd")) {
            opts.trace_command = true;
        } else if (isArg(arg, "-xm", "--tracemem")) {
            opts.trace_memory = true;
        } else if (isArg(arg, "-xs", "--tracesys")) {
            opts.trace_syscall = true;
        } else if (isArg(arg, "-s", "--secure")) {
            opts.disable_dangerous_syscalls = true;
        } else if (isArg(arg, "-S", "--secure-strict")) {
            opts.disable_all_syscalls = true;
        } else {
            std.log.err("unknown argument: {s}", .{arg});
            return null;
        }
    }
    if (i == args.len) {
        std.log.err("no filename specified", .{});
        return null;
    }

    return .{ .run = .{
        .filename = args[i],
        .extraargs = args[i + 1 ..],
        .opts = opts,
    } };
}

fn isArg(given: []const u8, comptime expected_short: ?[]const u8, comptime expected_long: []const u8) bool {
    var is_short = false;
    if (expected_short) |s| is_short = std.mem.eql(u8, given, s);
    return is_short or std.mem.eql(u8, given, expected_long);
}

fn printHelp(io: Io) !void {
    const text =
        \\Interpreter for the bitcpy programming language.
        \\
        \\Usage: bitcpy [options] [filename] [extraoptions]
        \\
        \\This will run the file called [filename] and pass [extraoptions] to it.
        \\
        \\Options:
        \\  -h, --help           print out this help message and exit
        \\  -v, --version        print out version information and exit
        \\  -xc, --tracecmd      print each command before executing it
        \\  -xm, --tracemem      dump memory to stderr before each command
        \\  -xs, --tracesys      print each syscall before doing it
        \\  -s, --secure         disallows any syscall with the potential to modify files
        \\  -S, --secure-strict  disallows all syscalls, except for exit
        \\  --                   force the argument after this to be interpreted as the filename
        \\
    ;
    try Io.File.stdout().writeStreamingAll(io, text);
}

fn printVersion(io: Io) !void {
    const meta = @import("metadata");
    const builtin = @import("builtin");

    const text = std.fmt.comptimePrint(
        \\bitcpy {f}
        \\target: {t}-{t}-{t}
        \\mode: {t}
        \\on commit: {s}
        \\
    ,
        .{
            meta.version,
            builtin.target.cpu.arch,
            builtin.target.os.tag,
            builtin.target.abi,
            builtin.mode,
            meta.git_commit_hash orelse "???",
        },
    );

    try Io.File.stdout().writeStreamingAll(io, text);
}
