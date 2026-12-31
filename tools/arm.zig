const std = @import("std");
const max_file_size = 16 * 1024 * 1024;

const CpuEntry = struct {
    flag: []const u8,
    model: *const std.Target.Cpu.Model,
};

const FpuEntry = struct {
    flag: []const u8,
    feature: std.Target.arm.Feature,
};

const cpu_table = [_]CpuEntry{
    .{ .flag = "cortex-m0", .model = &std.Target.arm.cpu.cortex_m0 },
    .{ .flag = "cortex-m0plus", .model = &std.Target.arm.cpu.cortex_m0plus },
    .{ .flag = "cortex-m1", .model = &std.Target.arm.cpu.cortex_m1 },
    .{ .flag = "cortex-m3", .model = &std.Target.arm.cpu.cortex_m3 },
    .{ .flag = "cortex-m4", .model = &std.Target.arm.cpu.cortex_m4 },
    .{ .flag = "cortex-m7", .model = &std.Target.arm.cpu.cortex_m7 },
    .{ .flag = "cortex-m23", .model = &std.Target.arm.cpu.cortex_m23 },
    .{ .flag = "cortex-m33", .model = &std.Target.arm.cpu.cortex_m33 },
    .{ .flag = "cortex-m35p", .model = &std.Target.arm.cpu.cortex_m35p },
    .{ .flag = "cortex-m52", .model = &std.Target.arm.cpu.cortex_m52 },
    .{ .flag = "cortex-m55", .model = &std.Target.arm.cpu.cortex_m55 },
    .{ .flag = "cortex-m85", .model = &std.Target.arm.cpu.cortex_m85 },
};

const fpu_table = [_]FpuEntry{
    .{ .flag = "fpv4-sp-d16", .feature = .vfp4d16sp },
    .{ .flag = "fpv4-d16", .feature = .vfp4d16 },
    .{ .flag = "fpv5-sp-d16", .feature = .fp_armv8d16sp },
    .{ .flag = "fpv5-d16", .feature = .fp_armv8d16 },
};

pub const Config = struct {
    flags: [][]const u8,
    cpu_model: *const std.Target.Cpu.Model,
    fpu_feature: ?std.Target.arm.Feature,
    hard_float: bool,

    pub fn target(self: Config, b: *std.Build) std.Build.ResolvedTarget {
        var features = std.Target.Cpu.Feature.Set.empty;
        if (self.fpu_feature) |feature| features.addFeature(@intFromEnum(feature));
        return b.resolveTargetQuery(.{
            .cpu_arch = .arm,
            .os_tag = .freestanding,
            .abi = if (self.hard_float) .eabihf else .eabi,
            .cpu_model = .{ .explicit = self.cpu_model },
            .cpu_features_add = features,
        });
    }
};

pub const DetectResult = union(enum) {
    ok: Config,
    fail: []const u8,
};

pub fn detect(
    io: std.Io,
    alloc: std.mem.Allocator,
    root: []const u8,
    cpu_opt: ?[]const u8,
    fpu_opt: ?[]const u8,
    float_opt: ?[]const u8,
) DetectResult {
    var flags: std.ArrayList([]const u8) = .empty;
    const cmake_rel = std.fmt.allocPrint(alloc, "{s}/cmake/gcc-arm-none-eabi.cmake", .{root}) catch @panic("OOM");
    if (std.Io.Dir.cwd().readFileAlloc(io, cmake_rel, alloc, .limited(max_file_size))) |data| {
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, "TARGET_FLAGS")) |idx| {
                if (std.mem.indexOfScalarPos(u8, line, idx, '"')) |q1| {
                    if (std.mem.indexOfScalarPos(u8, line, q1 + 1, '"')) |q2| {
                        collectFlags(alloc, &flags, line[q1 + 1 .. q2]);
                    }
                }
            }
        }
    } else |_| {}

    if (findFlag(flags.items, "-mcpu=") == null) {
        const make_rel = std.fmt.allocPrint(alloc, "{s}/Makefile", .{root}) catch @panic("OOM");
        if (std.Io.Dir.cwd().readFileAlloc(io, make_rel, alloc, .limited(max_file_size))) |make| {
            var lines = std.mem.tokenizeAny(u8, make, "\r\n");
            while (lines.next()) |line| {
                const trimmed = std.mem.trim(u8, line, " \t");
                if (trimmed.len == 0 or trimmed[0] == '#') continue;
                collectFlags(alloc, &flags, trimmed);
            }
        } else |_| {}
    }

    if (cpu_opt) |value| {
        replaceFlag(alloc, &flags, "-mcpu=", value);
    }
    if (fpu_opt) |value| {
        replaceFlag(alloc, &flags, "-mfpu=", value);
    }
    if (float_opt) |value| {
        if (!isFloatAbi(value)) {
            return failFmt(alloc, "invalid -Darm-float-abi={s}; use hard, softfp or soft", .{value});
        }
        replaceFlag(alloc, &flags, "-mfloat-abi=", value);
    }

    const cpu_flag = findFlag(flags.items, "-mcpu=") orelse {
        return failFmt(alloc, "unsupported ARM target flags: missing -mcpu; pass -Darm-cpu=cortex-m4", .{});
    };
    const cpu_raw = cpu_flag["-mcpu=".len..];
    const cpu_entry = findCpu(cpu_raw) orelse {
        return failFmt(alloc, "unsupported ARM target flags: unsupported CPU flag '{s}'", .{cpu_flag});
    };

    const fpu_flag = findFlag(flags.items, "-mfpu=");
    var fpu_feature: ?std.Target.arm.Feature = null;
    if (fpu_flag) |flag| {
        const fpu_raw = flag["-mfpu=".len..];
        if (!std.mem.eql(u8, fpu_raw, "none")) {
            fpu_feature = findFpu(fpu_raw) orelse {
                return failFmt(alloc, "unsupported ARM target flags: unsupported FPU flag '{s}'", .{flag});
            };
        }
    }

    const abi_flag = findFlag(flags.items, "-mfloat-abi=");
    const abi_raw = if (abi_flag) |flag| flag["-mfloat-abi=".len..] else "soft";
    if (!isFloatAbi(abi_raw)) {
        return failFmt(alloc, "unsupported ARM target flags: invalid float ABI flag '{s}'", .{abi_flag.?});
    }
    const hard_float = std.mem.eql(u8, abi_raw, "hard");
    if (hard_float and fpu_feature == null) {
        return failFmt(alloc, "unsupported ARM target flags: '-mfloat-abi=hard' requires a real -mfpu", .{});
    }

    return .{ .ok = .{
        .flags = flags.toOwnedSlice(alloc) catch @panic("OOM"),
        .cpu_model = cpu_entry.model,
        .fpu_feature = fpu_feature,
        .hard_float = hard_float,
    } };
}

fn collectFlags(alloc: std.mem.Allocator, out: *std.ArrayList([]const u8), text: []const u8) void {
    var toks = std.mem.tokenizeAny(u8, text, " \t\"'\\");
    while (toks.next()) |raw| {
        const flag = std.mem.trimEnd(u8, raw, "\\\"'");
        if (std.mem.startsWith(u8, flag, "-mcpu=") or
            std.mem.startsWith(u8, flag, "-mfpu=") or
            std.mem.startsWith(u8, flag, "-mfloat-abi="))
        {
            out.append(alloc, alloc.dupe(u8, flag) catch @panic("OOM")) catch @panic("OOM");
        }
    }
}

fn replaceFlag(
    alloc: std.mem.Allocator,
    flags: *std.ArrayList([]const u8),
    prefix: []const u8,
    value: []const u8,
) void {
    var i: usize = 0;
    while (i < flags.items.len) {
        if (std.mem.startsWith(u8, flags.items[i], prefix)) {
            _ = flags.orderedRemove(i);
        } else {
            i += 1;
        }
    }
    const flag = std.fmt.allocPrint(alloc, "{s}{s}", .{ prefix, value }) catch @panic("OOM");
    flags.append(alloc, flag) catch @panic("OOM");
}

fn findFlag(flags: []const []const u8, prefix: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (flags) |flag| {
        if (std.mem.startsWith(u8, flag, prefix)) found = flag;
    }
    return found;
}

fn findCpu(name: []const u8) ?CpuEntry {
    for (cpu_table) |entry| {
        if (std.mem.eql(u8, entry.flag, name)) return entry;
    }
    return null;
}

fn findFpu(name: []const u8) ?std.Target.arm.Feature {
    for (fpu_table) |entry| {
        if (std.mem.eql(u8, entry.flag, name)) return entry.feature;
    }
    return null;
}

fn isFloatAbi(value: []const u8) bool {
    return std.mem.eql(u8, value, "hard") or
        std.mem.eql(u8, value, "softfp") or
        std.mem.eql(u8, value, "soft");
}

fn failFmt(alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) DetectResult {
    return .{ .fail = std.fmt.allocPrint(alloc, fmt, args) catch @panic("OOM") };
}
