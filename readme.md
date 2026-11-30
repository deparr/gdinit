# gdinit

A tool to automatically setup my godot projects with a common structure.

```bash
zig build

./zig-out/bin/gdinit
```

## configuration

put a `config.zon` in `~/AppData/Local/gdinit` or `~/.config/gdinit` to control
what gdinit creates.

example:
```zon
// config.zon
.{
    .folders = .{
        .{ .normal = "assets" },
        .{ .normal = "resources" },
        .{ .normal = "scenes" },
        .{ .normal = "scripts" },
        .{ .ignored = "build" },
        .{ .normal = "build/web" },
        .{ .normal = "build/win" },
        .{ .normal = "build/linux" },
    },
    .colors = .{
        .{ .path = "assets", .color = .green },
        .{ .path = "resources", .color = .orange },
        .{ .path = "scenes", .color = .teal },
        .{ .path = "scripts", .color = .gray },
    },
}
```

produces the following tree:
```
/home/dpar/dev/deparr/godot-test-proj
├─── assets/
├─── build/
│    ├─── linux/
│    ├─── web/
│    ├─── win/
│    └─── .gdignore
├─── resources/
├─── scenes/
└─── scripts/
```

and appends this to `project.godot`:
```gdresource
[file_customization]
folder_colors={
"res://assets/": "green",
"res://resources/": "orange",
"res://scenes/": "teal",
"res://scripts/": "gray",
}
```
