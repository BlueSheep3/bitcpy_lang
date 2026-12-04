const std = @import("std");
const Io = std.Io;
const Alloc = std.mem.Allocator;
const ArrayList = std.ArrayList;

const bitcpy = @import("bitcpy");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const parsed = try parseArgs(init.io, args);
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
}

fn readFile(gpa: Alloc, io: Io, filename: []const u8) ![]u8 {
    const file = try Io.Dir.cwd().openFile(io, filename, .{ .allow_directory = false });
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const stat = try file.stat(io);
    return reader.interface.readAlloc(gpa, @intCast(stat.size));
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

fn parseArgs(io: Io, args: []const []const u8) !ParseArgsResult {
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
        } else {
            try print(io, .stderr(), "unknown argument: {s}\n", .{arg});
            return error.UnknownArgument;
        }
    }
    if (i == args.len) {
        try print(io, .stderr(), "no filename specified\n", .{});
        return error.MissingFilename;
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
    try print(io, .stdout(),
        \\Interpreter for the bitcpy programming language.
        \\
        \\Usage: bitcpy [options] [filename] [extraoptions]
        \\
        \\This will run the file called [filename] and pass [extraoptions] to it.
        \\
        \\Options:
        \\  -h, --help       print out this help message and exit
        \\  -v, --version    print out version information and exit
        \\  -xc, --tracecmd  print each command before executing it
        \\  -xm, --tracemem  dump memory to stderr before each command
        \\  -xs, --tracesys  print each syscall before doing it
        \\  --               force the argument after this to be interpreted as the filename
        \\
    , .{});
}

fn printVersion(io: Io) !void {
    const meta = @import("metadata");
    try print(io, .stdout(), "bitcpy {f}\n", .{meta.version});
    if (meta.git_commit_hash) |hash|
        try print(io, .stdout(), "on commit {s}\n", .{hash});
}

fn print(io: Io, file: Io.File, comptime fmt: []const u8, args: anytype) !void {
    var buffer: [1024]u8 = undefined;
    var file_writer: Io.File.Writer = .init(file, io, &buffer);
    const writer = &file_writer.interface;
    try writer.print(fmt, args);
    try writer.flush();
}
