const std = @import("std");
const builtin = @import("builtin");
const flags = @import("flags");
const native_os = builtin.os.tag;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log;

const Config = struct {
    colors: []ColorDef,
    folders: []FolderDef,
};

const ColorDef = struct {
    path: []const u8,
    color: Color,

    const Color = enum {
        none,
        red,
        orange,
        yellow,
        green,
        teal,
        blue,
        purple,
        pink,
        gray,
    };
};

const FolderDef = union(enum) {
    normal: []const u8,
    ignored: []const u8,
};

fn expandHome(path: []const u8, arena: std.mem.Allocator, environ: *std.process.Environ.Map) ![]const u8 {
    if (std.fs.path.isAbsolute(path) or path.len < 1 or path[0] != '~') {
        return path;
    }

    const home = switch (native_os) {
        .windows => environ.get("USERPROFILE"),
        else => environ.get("HOME"),
    } orelse return error.MissingHomeVar;

    return std.fs.path.join(arena, &.{ home, path[1..] });
}

fn readConfig(init: std.process.Init, override_path: ?[]const u8, verbose: bool) !Config {
    const io = init.io;
    const gpa = init.gpa;
    var config_dir_path: []const u8 = blk: {
        const base = if (native_os == .windows) "~/AppData/Local" else "~/.config";
        break :blk base ++ "/gdinit";
    };

    if (override_path) |path| {
        config_dir_path = path;
    }

    config_dir_path = try expandHome(config_dir_path, init.arena.allocator(), init.environ_map);

    if (verbose) log.info("loading config from: {s}/", .{config_dir_path});
    const dir = try Io.Dir.cwd().openDir(io, config_dir_path, .{});
    defer dir.close(io);
    const config_bytes = try dir.readFileAllocOptions(
        io,
        "config.zon",
        gpa,
        .unlimited,
        .of(u8),
        0,
    );
    defer gpa.free(config_bytes);

    var diag: std.zon.parse.Diagnostics = undefined;
    const config = try std.zon.parse.fromSlice(Config, .{
        .source = config_bytes,
        .arena = init.arena.allocator(),
        .gpa = gpa,
        .ignore_unknown_fields = true,
        .diagnostics = &diag,
    });

    if (diag.errors.len > 0) {
        diag.fatal("this is the path");
    }

    return config;
}

fn findMarker(io: Io, gpa: Allocator, marker: []const u8, verbose: bool) !?Io.Dir {
    const cwd_path = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd_path);
    var curr_path: ?[]const u8 = cwd_path;
    while (curr_path) |path| : (curr_path = std.fs.path.dirname(path)) {
        const dir = try Io.Dir.openDirAbsolute(io, path, .{});
        _ = dir.statFile(io, marker, .{}) catch |err| switch (err) {
            error.FileNotFound => {
                dir.close(io);
                continue;
            },
            else => return err,
        };

        if (verbose)
            log.info("found {s} at {s}, starting from {s}", .{ marker, path, cwd_path });
        return dir;
    }

    return null;
}

fn createDir(io: Io, root: Io.Dir, path: []const u8) !void {
    root.createDirPath(io, path) catch |err| switch (err) {
        error.PathAlreadyExists => {},
        else => return err,
    };
}

fn makeDirectories(io: Io, root: Io.Dir, folder_defs: []const FolderDef) !void {
    for (folder_defs) |def| {
        switch (def) {
            .normal => |path| try createDir(io, root, path),
            .ignored => |path| {
                const dir = try root.createDirPathOpen(io, path, .{});
                const ignore_file = try dir.createFile(io, ".gdignore", .{ .truncate = true });
                ignore_file.close(io);
                dir.close(io);
            },
        }
    }
}

// TODO make a real parser for the project file
// TODO handle color reset (requires ^^)
fn colorFolders(io: Io, gpa: Allocator, root: Io.Dir, color_defs: []const ColorDef) !void {
    if (color_defs.len == 0) {
        return;
    }
    // TOOD use a writer instead of allocing
    {
        const proj_file = try root.readFileAlloc(io, "project.godot", gpa, .unlimited);
        defer gpa.free(proj_file);
        var line_iter = std.mem.tokenizeScalar(u8, proj_file, '\n');
        var in_file_customization = false;
        while (line_iter.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, &std.ascii.whitespace);
            if (line.len == 0) continue;

            if (in_file_customization) {
                if (std.mem.startsWith(u8, line, "folder_colors=")) {
                    return error.HasExistingColors;
                } else if (line[0] == '[') {
                    log.debug("already found file_customization section, breaking", .{});
                    break;
                }
            } else {
                if (line[0] == '[') {
                    // HACK: technically section headers can cross lines
                    // but godot never does this in practice
                    const header_end = std.mem.findScalarPos(u8, line, 1, ']').?;
                    const header = line[1..header_end];
                    in_file_customization = std.ascii.eqlIgnoreCase(header, "file_customization");
                    // I dont feel like doing midlength inserts,
                    // inserting into an existing section will have
                    // to wait until I write the real parser
                    // (plus I don't this will happen in practice anyway)
                    if (in_file_customization) return error.HasExistingColors;
                }
            }
        }
    }

    const proj_file = try root.openFile(io, "project.godot", .{ .mode = .write_only });
    var fw_buf: [512]u8 = undefined;
    var fw = proj_file.writer(io, &fw_buf);
    // just shove it at the end, godot reorders and
    // formats the project file on save anyway
    try fw.seekTo(try proj_file.length(io));

    try fw.interface.writeAll(
        \\[file_customization]
        \\folder_colors={
    );
    for (color_defs) |def| {
        if (def.color == .none) {
            log.info("TODO allow folder color resets", .{});
            continue;
        }
        try fw.interface.print("\"res://{s}/\": \"{t}\",\n", .{ def.path, def.color });
    }
    try fw.interface.writeAll("}\n");
    try fw.interface.flush();
}

const CliOptions = struct {
    version: bool = false,
    help: bool = false,
    verbose: bool = builtin.mode == .debug,
    config: ?[]const u8 = null,

    const Parser = flags.Parser(CliOptions);

    fn showUsage(io: Io, argv0: []const u8) !void {
        var buf: [128]u8 = undefined;
        var stdout = Io.File.stdout().writer(io, &buf);
        try stdout.interface.print("Usage of {s}:\n", .{argv0});
        try stdout.interface.writeAll(Parser.field_usage);
        try stdout.interface.print("\n{t}-{s}\n", .{ builtin.mode, @import("build_info").git });
        try stdout.interface.flush();
    }
};

fn showVersion(io: Io) !void {
    var buf: [128]u8 = undefined;
    var stdout = Io.File.stdout().writer(io, &buf);
    try stdout.interface.print("{t}-{s}\n", .{ builtin.mode, @import("build_info").git });
    try stdout.interface.flush();
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const res = try CliOptions.Parser.parse(arena, args, .{ .generate_help = false });
    const cli_opts = res.flags;

    if (cli_opts.help) {
        return CliOptions.showUsage(io, args[0]);
    } else if (cli_opts.version) {
        return showVersion(io);
    }

    const config = readConfig(init, cli_opts.config, cli_opts.verbose) catch |err| {
        log.err("Unable to load config file ({t})", .{err});
        std.process.exit(1);
    };

    const proj_dir = try findMarker(io, gpa, "project.godot", cli_opts.verbose) orelse {
        log.err("Unable to find project root", .{});
        std.process.exit(1);
    };
    defer proj_dir.close(io);

    try makeDirectories(io, proj_dir, config.folders);
    colorFolders(io, gpa, proj_dir, config.colors) catch |err| switch (err) {
        error.HasExistingColors => log.info("TODO merge with existing colors", .{}),
        else => return err,
    };
}
