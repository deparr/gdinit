const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log;

// setup common folders
// append folder colors if not already present
// setup build dir
// export templates file? probably not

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

fn findMarker(io: Io, gpa: Allocator, marker: []const u8) !?Io.Dir {
    const cwd_path = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd_path);
    var curr_path: ?[]const u8 = cwd_path;
    while (curr_path) |path| : (curr_path = std.fs.path.dirname(path)) {
        const dir = try Io.Dir.openDirAbsolute(io, path, .{});
        _ = dir.statFile(io, marker, .{}) catch |err| switch (err) {
            error.FileNotFound => continue,
            else => return err,
        };

        log.debug("found {s} at {s}, starting from {s}\n", .{ marker, path, cwd_path });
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

fn makeDirectories(io: Io, gpa: Allocator, root: Io.Dir, folder_defs: []const FolderDef) !void {
    _ = gpa;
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

    const proj_file = try root.openFile(io, "project.godot", .{
        .mode = .write_only,
    });
    var fw_buf: [512]u8 = undefined;
    var fw = proj_file.writer(io, &fw_buf);
    try fw.seekTo(try proj_file.length(io));

    try fw.interface.writeAll(
        \\
        \\[file_customization]
        \\folder_colors={
        \\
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

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    // const args = try init.minimal.args.toSlice(init.arena.allocator());
    const proj_dir = try findMarker(io, gpa, "project.godot") orelse {
        log.err("Unable to find project root", .{});
        std.process.exit(1);
    };

    const folders: []const FolderDef = &.{
        .{ .normal = "assets" },
        .{ .normal = "resources" },
        .{ .normal = "scenes" },
        .{ .normal = "scripts" },
        .{ .ignored = "build" },
        .{ .normal = "build/web" },
        .{ .normal = "build/win" },
        .{ .normal = "build/linux" },
    };
    try makeDirectories(io, gpa, proj_dir, folders);

    const colors: []const ColorDef = &.{
        .{ .path = "assets", .color = .green },
        .{ .path = "resources", .color = .orange },
        .{ .path = "scenes", .color = .teal },
        .{ .path = "scripts", .color = .gray },
    };
    colorFolders(io, gpa, proj_dir, colors) catch |err| switch (err) {
        error.HasExistingColors => log.info("TODO merge with existing colors", .{}),
        else => return err,
    };
}
