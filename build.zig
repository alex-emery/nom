const std = @import("std");

const gui_packages = [_][]const u8{ "fontconfig", "freetype2", "harfbuzz", "pangoft2", "gtk4", "libadwaita-1", "epoxy", "gstreamer-1.0" };

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const filter = b.option([]const u8, "test-filter", "Run only the tests whose names hold this text");
    const options = b.addOptions();
    options.addOption([]const u8, "version", b.option([]const u8, "version", "nom's version, the release tag less its v; without it, build.zig.zon's version with -dev") orelse @import("build.zig.zon").version ++ "-dev");
    options.addOption([]const u8, "update_key", b.option([]const u8, "update-key", "The Ed25519 public key, in hex, that nom's releases are signed for; without it, nom never offers Update") orelse "");
    const build_options: std.Build.Module.Import = .{ .name = "build_options", .module = options.createModule() };
    const translate_c = b.dependency("translate_c", .{});
    const ghostty = b.dependency("ghostty", .{ .target = target, .optimize = optimize, .simd = false, .@"app-runtime" = .none });
    // The window's ghostty is optimized even in a Debug build: a Debug
    // ghostty took 187 s to parse 8 MB of output that a ReleaseSafe one
    // parses in 6 ms (measured), so a Debug window and the window tests
    // measured ghostty's Debug build rather than nom. The unit tests keep
    // ghostty's Debug checks.
    const gui_ghostty = b.dependency("ghostty", .{ .target = target, .optimize = if (optimize == .debug) .safe else optimize, .simd = false, .@"app-runtime" = .none });

    const ghostty_root = correctedGhostty(b, ghostty);
    for ([_]*std.Build.Dependency{ ghostty, gui_ghostty }) |dep| dep.module("ghostty-vt").root_source_file = ghostty_root;

    // pkg-config reads the installed packages, which the build cannot hash,
    // so the probes always run.
    const versions = pkgConfigRecord(b, "gui-versions.txt", &.{"--modversion"});
    const flags = pkgConfigRecord(b, "gui-cflags.txt", &.{ "--cflags", "--keep-system-cflags" });
    const bindings = b.addSystemCommand(&.{"python3"});
    bindings.addFileArg(b.path("tools/gtk_bindings.py"));
    bindings.addFileInput(versions);
    bindings.addFileInput(flags);
    bindings.addFileInput(b.path("src/c/os.h"));
    bindings.addArg("--translate-c");
    bindings.addArtifactArg(translate_c.artifact("translate-c"));
    bindings.addArg("--zig-lib");
    bindings.addDirectoryArg(std.Build.LazyPath.zig_lib);
    bindings.addArg("--aro-resource-dir");
    bindings.addDirectoryArg(translate_c.namedLazyPath("aro_resource_dir"));
    for (gui_packages) |package| bindings.addArgs(&.{ "--package", package });

    var c_modules: [3]*std.Build.Module = undefined;
    for ([_][]const u8{ "gtk_c", "font_c", "os_c" }, &c_modules) |name, *module| {
        module.* = b.createModule(.{
            .root_source_file = bindings.addPrefixedOutputFileArg(b.fmt("--{s}-out=", .{name[0 .. name.len - 2]}), b.fmt("{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "c_builtins", .module = translate_c.module("c_builtins") },
                .{ .name = "helpers", .module = translate_c.module("helpers") },
            },
        });
    }

    const gui_imports = [_]std.Build.Module.Import{
        .{ .name = "ghostty-vt", .module = gui_ghostty.module("ghostty-vt") },
        .{ .name = "wuffs", .module = wuffsModule(gui_ghostty) },
        .{ .name = "uucode", .module = gui_ghostty.module("ghostty-vt").import_table.get("uucode").? },
        .{ .name = "nerd_font", .module = nerdFontModule(b, gui_ghostty) },
        .{ .name = "symbols_nerd_font", .module = b.createModule(.{ .root_source_file = b.dependency("nerd_fonts_symbols_only", .{}).path("SymbolsNerdFont-Regular.ttf") }) },
        .{ .name = "noto_color_emoji", .module = b.createModule(.{ .root_source_file = gui_ghostty.path("src/font/res/NotoColorEmoji.ttf") }) },
        .{ .name = "noto_emoji", .module = b.createModule(.{ .root_source_file = gui_ghostty.path("src/font/res/NotoEmoji-Regular.ttf") }) },
        .{ .name = "gtk_c", .module = c_modules[0] },
        .{ .name = "font_c", .module = c_modules[1] },
        .{ .name = "os_c", .module = c_modules[2] },
        build_options,
    };
    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &gui_imports,
    });
    for (gui_packages) |package| exe_module.linkSystemLibrary(package, .{});
    b.installArtifact(b.addExecutable(.{ .name = "nom-gui", .root_module = exe_module }));

    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "ghostty-vt", .module = ghostty.module("ghostty-vt") },
                .{ .name = "wuffs", .module = wuffsModule(ghostty) },
                .{ .name = "os_c", .module = c_modules[2] },
                build_options,
            },
        }),
        .filters = if (filter) |text| &.{text} else &.{},
    });
    // A run with side effects is never a cache hit, so --summary all always
    // prints the count of tests passed, which a filter that matches nothing leaves at none.
    const run_tests = b.addSystemCommand(&.{ "env", "-u", "SSH_AUTH_SOCK", "-u", "SSH_AGENT_PID" });
    run_tests.setName("run test");
    run_tests.addArtifactArg(tests);
    run_tests.enableTestRunnerMode();
    run_tests.has_side_effects = true;
    const test_step = b.step("test", "Run the unit tests");
    test_step.dependOn(&run_tests.step);

    const sign_module = b.createModule(.{
        .root_source_file = b.path("tools/sign_release.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "signature", .module = b.createModule(.{ .root_source_file = b.path("src/desk/signature.zig"), .target = target, .optimize = optimize }) }},
    });
    const run_sign = b.addRunArtifact(b.addExecutable(.{ .name = "sign-release", .root_module = sign_module }));
    run_sign.addPassthruArgs();
    b.step("sign", "Sign a built release: -- <key file> <public key> <binary>, or --public-key <key file>").dependOn(&run_sign.step);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "sign-release-tests", .root_module = sign_module, .filters = if (filter) |text| &.{text} else &.{} })).step);

    // Collecting a file's tests collects its imports' too, so unfiltered the
    // root runs only the tests of the gui files; a -Dtest-filter replaces it.
    const gui_filters: []const []const u8 = if (filter) |text| &.{text} else &.{"gui."};
    const gui_tests = b.addTest(.{
        .name = "gui-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/gui_tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &gui_imports,
        }),
        .filters = gui_filters,
    });
    for (gui_packages) |package| gui_tests.root_module.linkSystemLibrary(package, .{});
    // The root maps real toplevels, so it runs through the launcher on a
    // private headless compositor, never the caller's display; the test
    // protocol passes through.
    const run_gui_tests = privateFontRootCommand(b);
    run_gui_tests.addArgs(&.{ "python3", "-I", "-B" });
    run_gui_tests.setName("run gui-tests on the headless display");
    run_gui_tests.addFileArg(b.path("tests/gui/headless_display.py"));
    run_gui_tests.addArgs(&.{ "--with-rex", "--" });
    run_gui_tests.addArtifactArg(gui_tests);
    run_gui_tests.enableTestRunnerMode();
    for ([_][]const u8{ "tests/gui/rig.py", "tests/gui/rig_guardian.py", "tests/gui/tls_proxy.py", "tests/gui/cut_proxy.py", "tests/gui/bin/ssh", "tests/gui/bin/ssh-add", "tests/gui/bin/pactl", "tools/throwaway_rex.sh" }) |helper|
        run_gui_tests.addFileInput(b.path(helper));
    b.step("test-gui", "Run the GTK window tests on a private headless compositor").dependOn(&run_gui_tests.step);
}

const ghostty_correction =
    \\import sys
    \\source, out, slip, corrected = sys.argv[1:]
    \\text = open(source, encoding="utf-8").read()
    \\if text.count(slip) != 1:
    \\    sys.exit(f"{source} has {slip!r} {text.count(slip)} times, not once: ghostty_correction in build.zig no longer fits this ghostty")
    \\open(out, "w", encoding="utf-8").write(text.replace(slip, corrected))
;

fn correctedGhostty(b: *std.Build, dep: *std.Build.Dependency) std.Build.LazyPath {
    const sliding_window = "terminal/search/sliding_window.zig";
    const correct = b.addSystemCommand(&.{ "python3", "-c", ghostty_correction });
    correct.addFileArg(dep.path("src/" ++ sliding_window));
    const corrected = correct.addOutputFileArg("sliding_window.zig");
    correct.addArgs(&.{ "self.data.len() - self.needle.len + 1", "self.data.len() + 1 - self.needle.len" });
    const source = b.addWriteFiles();
    _ = source.addCopyDirectory(dep.path("src"), "", .{ .include_extensions = &.{ ".zig", ".txt" }, .exclude_extensions = &.{sliding_window} });
    _ = source.addCopyFile(corrected, sliding_window);
    return source.getDirectory().path(b, "lib_vt.zig");
}

/// The wuffs module ghostty-vt's Kitty graphics already imports, so the PNG
/// decoder nom hands it is the same one, with no second C compile.
fn wuffsModule(dep: *std.Build.Dependency) *std.Build.Module {
    return dep.module("ghostty-vt").import_table.get("wuffs").?;
}

fn nerdFontModule(b: *std.Build, dep: *std.Build.Dependency) *std.Build.Module {
    const source = b.addWriteFiles();
    for ([_][]const u8{ "font/Glyph.zig", "font/Metrics.zig", "font/nerd_font_attributes.zig", "font/nerd_font_tables.zig", "unicode/lut.zig", "unicode/symbols_table.zig" }) |path|
        _ = source.addCopyFile(dep.path(b.fmt("src/{s}", .{path})), path);
    _ = source.add("quirks.zig", "pub const inlineAssert = @import(\"std\").debug.assert;\n");
    for ([_][]const u8{ "config.zig", "datastruct/comparison.zig" }) |imported_only_by_its_tests| _ = source.add(imported_only_by_its_tests, "");
    const root = source.add("nerd_font.zig",
        \\const Glyph = @import("font/Glyph.zig");
        \\pub const Metrics = @import("font/Metrics.zig");
        \\pub const Size = Glyph.Size;
        \\pub const Constraint = Glyph.RenderOptions.Constraint;
        \\pub const getConstraint = @import("font/nerd_font_attributes.zig").getConstraint;
        \\pub fn isSymbol(cp: u21) bool {
        \\    return @import("unicode/symbols_table.zig").table.get(cp);
        \\}
        \\
    );
    return b.createModule(.{ .root_source_file = root, .imports = &.{.{ .name = "symbols_tables", .module = dep.module("ghostty-vt").import_table.get("symbols_tables").? }} });
}

/// A GUI test run resolves fonts only through a private copy of the fixture
/// config: the user's font dirs and fontconfig cache are never read or
/// written. Fontconfig resolves a relative FONTCONFIG_FILE on its system path
/// but expands a leading ~ against HOME, so the private root doubles as HOME,
/// with the XDG dirs relative to the run's cwd. The variables are set by an
/// `env` command the run starts with, not through the step's environment
/// map: a step with a map runs on the copy of the whole environment taken
/// when the build was configured, which the build cache keeps, so a variable
/// set for a later run (GUI_CAPTURE_DIR, WLR_RENDER_DRM_DEVICE) never arrived.
/// Registering a GApplication reaches for the user's desktop session bus;
/// /dev/null is never a socket, so the roots stay off it.
fn privateFontRootCommand(b: *std.Build) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{
        "env",
        "FONTCONFIG_FILE=~/fonts.conf",
        "HOME=.",
        "XDG_CACHE_HOME=cache",
        "XDG_CONFIG_HOME=config",
        "XDG_DATA_HOME=data",
        "DBUS_SESSION_BUS_ADDRESS=unix:path=/dev/null",
        "DBUS_SYSTEM_BUS_ADDRESS=unix:path=/dev/null",
        "GIO_USE_NETWORK_MONITOR=base",
    });
    run.addPrefixedDirectoryArg("RIG_SHADER_CACHE=", std.Build.LazyPath.cache_root.path(b, "shader-cache"));
    const gui_font_env = b.addTempFiles();
    _ = gui_font_env.addCopyFile(b.path("tests/gui/fonts.conf"), "fonts.conf");
    _ = gui_font_env.addCopyDirectory(b.path("tests/gui/fonts"), "fonts", .{});
    run.setCwd(gui_font_env.getDirectory());
    return run;
}

/// The record is rewritten only when the answer changes, so an unchanged
/// answer keeps the translate step cached.
const pkg_config_record =
    \\import subprocess, sys
    \\out = sys.argv[-1]
    \\data = subprocess.run(["pkg-config", *sys.argv[1:-1]], check=True, capture_output=True).stdout
    \\try:
    \\    current = open(out, "rb").read()
    \\except FileNotFoundError:
    \\    current = None
    \\if current != data:
    \\    open(out, "wb").write(data)
;

fn pkgConfigRecord(b: *std.Build, record: []const u8, mode: []const []const u8) std.Build.LazyPath {
    const probe = b.addSystemCommand(&.{ "python3", "-c", pkg_config_record });
    probe.addArgs(mode);
    for (gui_packages) |package| probe.addArg(package);
    probe.has_side_effects = true;
    return probe.addOutputFileArg(record);
}
