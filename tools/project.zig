const std = @import("std");
const arm = @import("arm.zig");
const c_source = @import("c_source.zig");

const max_file_size = 16 * 1024 * 1024;

pub const Options = struct {
    mcu_define: ?[]const u8 = null,
    arm_cpu: ?[]const u8 = null,
    arm_fpu: ?[]const u8 = null,
    arm_float_abi: ?[]const u8 = null,
};

pub const Project = struct {
    root: []const u8,
    family: ?[]const u8,
    main_c_rel: []const u8,
    main_scan: c_source.Scan,
    mcu_defines: [][]const u8,
    arm_config: arm.Config,
    includes: [][]const u8,
    c_files: [][]const u8,
    asm_files: [][]const u8,
    ld_files: [][]const u8,
    it_c: ?[]const u8,
};

pub const LoadResult = union(enum) {
    ok: Project,
    fail: []const u8,
};

pub fn load(io: std.Io, alloc: std.mem.Allocator, opts: Options) LoadResult {
    const cwd = std.Io.Dir.cwd();
    const root = detectRoot(io, alloc) orelse {
        return failFmt(alloc, "no CubeMX project found: expected cubemx/project/Core/Src/main.c (or cubemx/Core/Src/main.c)", .{});
    };

    const main_c_rel = std.fmt.allocPrint(alloc, "{s}/Core/Src/main.c", .{root}) catch @panic("OOM");
    const main_c = cwd.readFileAlloc(io, main_c_rel, alloc, .limited(max_file_size)) catch |err| {
        return failFmt(alloc, "cannot read {s}: {t}", .{ main_c_rel, err });
    };

    const family = detectFamily(io, alloc, root);

    var includes: std.ArrayList([]const u8) = .empty;
    addIfDir(io, &includes, alloc, std.fmt.allocPrint(alloc, "{s}/Core/Inc", .{root}) catch @panic("OOM"));
    if (family) |fam| {
        addIfDir(io, &includes, alloc, std.fmt.allocPrint(alloc, "{s}/Drivers/{s}_HAL_Driver/Inc", .{ root, fam }) catch @panic("OOM"));
        addIfDir(io, &includes, alloc, std.fmt.allocPrint(alloc, "{s}/Drivers/{s}_HAL_Driver/Inc/Legacy", .{ root, fam }) catch @panic("OOM"));
        addIfDir(io, &includes, alloc, std.fmt.allocPrint(alloc, "{s}/Drivers/CMSIS/Device/ST/{s}/Include", .{ root, fam }) catch @panic("OOM"));
    }
    addIfDir(io, &includes, alloc, std.fmt.allocPrint(alloc, "{s}/Drivers/CMSIS/Include", .{root}) catch @panic("OOM"));

    var c_files: std.ArrayList([]const u8) = .empty;
    var asm_files: std.ArrayList([]const u8) = .empty;
    var ld_files: std.ArrayList([]const u8) = .empty;

    const cmake_src_rel = std.fmt.allocPrint(alloc, "{s}/cmake/stm32cubemx/CMakeLists.txt", .{root}) catch @panic("OOM");
    var used_cmake_list = false;
    if (cwd.readFileAlloc(io, cmake_src_rel, alloc, .limited(max_file_size))) |cmake| {
        used_cmake_list = true;
        parseCmakeList(alloc, cmake_src_rel, cmake, &c_files, &asm_files, &includes) catch {};
    } else |_| {}

    if (!used_cmake_list) {
        walkCollect(io, alloc, std.fmt.allocPrint(alloc, "{s}/Core/Src", .{root}) catch @panic("OOM"), &c_files, &asm_files, &ld_files) catch {};
        if (family) |fam| {
            walkCollect(io, alloc, std.fmt.allocPrint(alloc, "{s}/Drivers/{s}_HAL_Driver/Src", .{ root, fam }) catch @panic("OOM"), &c_files, &asm_files, &ld_files) catch {};
        }
        walkCollect(io, alloc, root, &c_files, &asm_files, &ld_files) catch {};
    }

    var filtered_c: std.ArrayList([]const u8) = .empty;
    var it_c: ?[]const u8 = null;
    for (c_files.items) |file| {
        if (std.mem.endsWith(u8, file, "/main.c") or std.mem.eql(u8, file, "main.c")) continue;
        if (std.mem.endsWith(u8, file, "_it.c")) {
            it_c = file;
            continue;
        }
        filtered_c.append(alloc, file) catch @panic("OOM");
    }

    if (asm_files.items.len == 0) {
        walkCollect(io, alloc, root, &c_files, &asm_files, &ld_files) catch {};
    }
    if (ld_files.items.len == 0) {
        walkCollect(io, alloc, root, &c_files, &asm_files, &ld_files) catch {};
    }
    if (filtered_c.items.len == 0 or asm_files.items.len == 0 or ld_files.items.len == 0) {
        return failFmt(
            alloc,
            "incomplete CubeMX project in {s}: found {d} C sources, {d} startup files, {d} linker scripts",
            .{ root, filtered_c.items.len, asm_files.items.len, ld_files.items.len },
        );
    }

    const mcu_defines = detectDefines(alloc, asm_files.items, opts.mcu_define) orelse {
        return failFmt(
            alloc,
            "cannot determine STM32 device define for {s}; pass -Dmcu-define=STM32F411xE",
            .{root},
        );
    };

    const arm_result = arm.detect(io, alloc, root, opts.arm_cpu, opts.arm_fpu, opts.arm_float_abi);
    const arm_config = switch (arm_result) {
        .ok => |config| config,
        .fail => |message| return .{ .fail = message },
    };

    const scan = c_source.scanMain(alloc, main_c) catch |err| {
        return failFmt(alloc, "cannot extract init body from {s}: {t}", .{ main_c_rel, err });
    };

    return .{ .ok = .{
        .root = root,
        .family = family,
        .main_c_rel = main_c_rel,
        .main_scan = scan,
        .mcu_defines = mcu_defines,
        .arm_config = arm_config,
        .includes = includes.toOwnedSlice(alloc) catch @panic("OOM"),
        .c_files = filtered_c.toOwnedSlice(alloc) catch @panic("OOM"),
        .asm_files = asm_files.toOwnedSlice(alloc) catch @panic("OOM"),
        .ld_files = ld_files.toOwnedSlice(alloc) catch @panic("OOM"),
        .it_c = it_c,
    } };
}

fn detectRoot(io: std.Io, alloc: std.mem.Allocator) ?[]const u8 {
    const candidates = [_][]const u8{ "cubemx/project", "cubemx" };
    for (candidates) |root| {
        const path = std.fmt.allocPrint(alloc, "{s}/Core/Src/main.c", .{root}) catch @panic("OOM");
        std.Io.Dir.cwd().access(io, path, .{}) catch continue;
        return root;
    }
    return null;
}

fn detectFamily(io: std.Io, alloc: std.mem.Allocator, root: []const u8) ?[]const u8 {
    const drivers_path = std.fmt.allocPrint(alloc, "{s}/Drivers", .{root}) catch @panic("OOM");
    var dir = std.Io.Dir.cwd().openDir(io, drivers_path, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch return null) |entry| {
        if (entry.kind != .directory) continue;
        if (!std.mem.startsWith(u8, entry.name, "STM32")) continue;
        if (!std.mem.endsWith(u8, entry.name, "xx_HAL_Driver")) continue;
        const fam = entry.name[0 .. entry.name.len - "_HAL_Driver".len];
        return alloc.dupe(u8, fam) catch @panic("OOM");
    }
    return null;
}

fn detectDefines(
    alloc: std.mem.Allocator,
    asm_files: []const []const u8,
    override: ?[]const u8,
) ?[][]const u8 {
    if (override) |value| {
        if (!std.mem.startsWith(u8, value, "STM32") or !isIdent(value)) return null;
        return oneDefine(alloc, value);
    }
    for (asm_files) |path| {
        const base = std.fs.path.basename(path);
        if (!std.mem.startsWith(u8, base, "startup_stm32")) continue;
        if (!std.mem.endsWith(u8, base, ".s") and !std.mem.endsWith(u8, base, ".S")) continue;
        const raw = base["startup_".len .. base.len - 2];
        if (raw.len == 0 or raw.len > 64) continue;
        var buf: [64]u8 = undefined;
        for (raw, 0..) |ch, i| {
            buf[i] = if (ch == 'x') 'x' else std.ascii.toUpper(ch);
        }
        const candidate = buf[0..raw.len];
        if (!std.mem.startsWith(u8, candidate, "STM32") or !isIdent(candidate)) continue;
        return oneDefine(alloc, candidate);
    }
    return null;
}

fn oneDefine(alloc: std.mem.Allocator, value: []const u8) [][]const u8 {
    const out = alloc.alloc([]const u8, 1) catch @panic("OOM");
    out[0] = alloc.dupe(u8, value) catch @panic("OOM");
    return out;
}

fn addIfDir(io: std.Io, list: *std.ArrayList([]const u8), alloc: std.mem.Allocator, path: []const u8) void {
    std.Io.Dir.cwd().access(io, path, .{}) catch return;
    if (containsStr(list.items, path)) return;
    list.append(alloc, alloc.dupe(u8, path) catch @panic("OOM")) catch @panic("OOM");
}

fn walkCollect(
    io: std.Io,
    alloc: std.mem.Allocator,
    root: []const u8,
    c_out: *std.ArrayList([]const u8),
    s_out: *std.ArrayList([]const u8),
    ld_out: *std.ArrayList([]const u8),
) !void {
    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(alloc);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const full = try std.fmt.allocPrint(alloc, "{s}/{s}", .{ root, entry.path });
        if (std.mem.endsWith(u8, full, ".c")) {
            if (!containsStr(c_out.items, full)) try c_out.append(alloc, full);
        } else if (std.mem.endsWith(u8, full, ".s") or std.mem.endsWith(u8, full, ".S")) {
            if (!containsStr(s_out.items, full)) try s_out.append(alloc, full);
        } else if (std.mem.endsWith(u8, full, ".ld")) {
            if (!containsStr(ld_out.items, full)) try ld_out.append(alloc, full);
        }
    }
}

fn parseCmakeList(
    alloc: std.mem.Allocator,
    cmake_rel: []const u8,
    cmake: []const u8,
    c_out: *std.ArrayList([]const u8),
    s_out: *std.ArrayList([]const u8),
    inc_out: *std.ArrayList([]const u8),
) !void {
    const base = std.fs.path.dirname(cmake_rel) orelse ".";
    const prefix = "${CMAKE_CURRENT_SOURCE_DIR}/";
    var i: usize = 0;
    while (i < cmake.len) {
        const rel_start = std.mem.indexOfPos(u8, cmake, i, prefix) orelse break;
        const start = rel_start + prefix.len;
        var end = start;
        while (end < cmake.len and !isPathStop(cmake[end])) end += 1;
        const rel = cmake[start..end];
        i = if (end > start) end else start + 1;
        if (rel.len == 0) continue;
        const joined = try std.fs.path.join(alloc, &.{ base, rel });
        const clean = try std.fs.path.resolve(alloc, &.{joined});
        if (std.mem.endsWith(u8, clean, ".c")) {
            if (!containsStr(c_out.items, clean)) try c_out.append(alloc, clean);
        } else if (std.mem.endsWith(u8, clean, ".s") or std.mem.endsWith(u8, clean, ".S")) {
            if (!containsStr(s_out.items, clean)) try s_out.append(alloc, clean);
        } else if (std.mem.endsWith(u8, clean, "/Inc") or
            std.mem.endsWith(u8, clean, "/Include") or
            std.mem.endsWith(u8, clean, "/Legacy"))
        {
            if (!containsStr(inc_out.items, clean)) try inc_out.append(alloc, clean);
        }
    }
}

fn isPathStop(c: u8) bool {
    return switch (c) {
        ' ', '\t', '\r', '\n', ')', '}', ';', '"', '\'', '$', '<', '>' => true,
        else => false,
    };
}

fn containsStr(haystack: []const []const u8, needle: []const u8) bool {
    for (haystack) |item| if (std.mem.eql(u8, item, needle)) return true;
    return false;
}

fn isIdent(s: []const u8) bool {
    if (s.len == 0) return false;
    if (!(std.ascii.isAlphabetic(s[0]) or s[0] == '_')) return false;
    for (s[1..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_')) return false;
    }
    return true;
}

fn failFmt(alloc: std.mem.Allocator, comptime fmt: []const u8, args: anytype) LoadResult {
    return .{ .fail = std.fmt.allocPrint(alloc, fmt, args) catch @panic("OOM") };
}
