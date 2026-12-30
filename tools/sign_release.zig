//! Signs a built release: `zig build sign -- <key file> <public key> <binary>` writes <binary>.sig once the public key, in hex, verifies it, and `zig build sign -- --public-key <key file>` prints the key file's public key. The key file holds a 32-byte Ed25519 seed, and one others can read is refused, as is a binary built without that public key or too large for an update to take.
const std = @import("std");
const signature = @import("signature");
const Dir = std.Io.Dir;

pub fn main(init: std.process.Init) u8 {
    const args = init.minimal.args.toSlice(init.arena.allocator()) catch return 1;
    if (args.len == 3 and std.mem.eql(u8, args[1], "--public-key")) {
        const pair = keyPair(init.io, args[2]) catch |err| return refused(args[2], err);
        std.debug.print("{x}\n", .{&pair.public_key.toBytes()});
        return 0;
    }
    if (args.len != 4) return refused("usage: zig build sign -- <key file> <public key> <binary>, or --public-key <key file>", error.Usage);
    sign(init.io, init.gpa, args[1], args[2], args[3]) catch |err| return refused(args[3], err);
    std.debug.print("{s}.sig verifies with {s}\n", .{ args[3], args[2] });
    return 0;
}

fn refused(what: []const u8, err: anyerror) u8 {
    std.debug.print("sign_release: {s}: {t}\n", .{ what, err });
    return 1;
}

fn keyPair(io: std.Io, path: []const u8) !signature.KeyPair {
    const file = try Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    const stat = try file.stat(io);
    if (stat.permissions.toMode() & 0o077 != 0) return error.KeyFileOpenToOthers;
    var seed: [signature.KeyPair.seed_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &seed);
    if (stat.size != seed.len) return error.NotAKeyFile;
    if (try file.readPositionalAll(io, &seed, 0) != seed.len) return error.NotAKeyFile;
    return .generateDeterministic(seed);
}

fn sign(io: std.Io, a: std.mem.Allocator, key_path: []const u8, public_key: []const u8, binary: []const u8) !void {
    const named = std.mem.cutPrefix(u8, std.fs.path.basename(binary), signature.file_start) orelse return error.NotAReleaseName;
    const version = std.mem.cutSuffix(u8, named, signature.file_end) orelse return error.NotAReleaseName;
    const key = try signature.keyOf(public_key);
    var pair = try keyPair(io, key_path);
    defer std.crypto.secureZero(u8, &pair.secret_key.bytes);
    if ((try Dir.cwd().statFile(io, binary, .{})).size > signature.most_bytes) return error.TooLarge;
    const bytes = try Dir.cwd().readFileAlloc(io, binary, a, .unlimited);
    defer a.free(bytes);
    if (std.mem.indexOf(u8, bytes, &key) == null) return error.BuiltWithoutThatKey;
    var digest: signature.Digest = undefined;
    signature.Sha256.hash(bytes, &digest, .{});
    const signed = try signature.sign(pair, version, digest);
    try signature.check(key, &signed, version, digest);
    const beside = try std.mem.concat(a, u8, &.{ binary, ".sig" });
    defer a.free(beside);
    try Dir.cwd().writeFile(io, .{ .sub_path = beside, .data = &signed });
}

const testing = std.testing;

test "a release is signed beside itself for the version its name gives and checked with the public key, and a key file others can read, one that isn't a seed, another key's seed, a file not named as a release, one built without the public key and one larger than an update takes write nothing" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const key_path = try std.fs.path.join(arena, &.{ folder, "key" });
    const binary = try std.fs.path.join(arena, &.{ folder, try signature.fileName(arena, "0.0.16") });
    const seed: [signature.KeyPair.seed_length]u8 = @splat(7);
    try tmp.dir.writeFile(io, .{ .sub_path = "key", .data = &seed, .flags = .{ .permissions = .fromMode(0o600) } });
    const key = (try keyPair(io, key_path)).public_key.toBytes();
    const built = "nom-gui's bytes, " ++ key ++ " among them";
    try Dir.cwd().writeFile(io, .{ .sub_path = binary, .data = built });
    const public_key = try std.fmt.allocPrint(arena, "{x}", .{&key});
    const others_path = try std.fs.path.join(arena, &.{ folder, "others" });
    try tmp.dir.writeFile(io, .{ .sub_path = "others", .data = &@as([seed.len]u8, @splat(8)), .flags = .{ .permissions = .fromMode(0o600) } });
    const others = try std.fmt.allocPrint(arena, "{x}", .{&(try keyPair(io, others_path)).public_key.toBytes()});
    const beside = try std.mem.concat(arena, u8, &.{ binary, ".sig" });

    try testing.expectError(error.BuiltWithoutThatKey, sign(io, arena, key_path, others, binary));
    try testing.expectError(error.WrongSignature, sign(io, arena, others_path, public_key, binary));
    try testing.expectError(error.NotAReleaseName, sign(io, arena, key_path, public_key, key_path));
    try tmp.dir.setFilePermissions(io, "key", .fromMode(0o640), .{});
    try testing.expectError(error.KeyFileOpenToOthers, sign(io, arena, key_path, public_key, binary));
    try tmp.dir.setFilePermissions(io, "key", .fromMode(0o600), .{});
    try testing.expectError(error.NotAKeyFile, keyPair(io, binary));
    const large = try Dir.cwd().openFile(io, binary, .{ .mode = .read_write });
    defer large.close(io);
    try large.setLength(io, signature.most_bytes + 1);
    try testing.expectError(error.TooLarge, sign(io, arena, key_path, public_key, binary));
    try testing.expectError(error.FileNotFound, Dir.cwd().access(io, beside, .{}));

    try large.setLength(io, built.len);
    try sign(io, arena, key_path, public_key, binary);
    var digest: signature.Digest = undefined;
    signature.Sha256.hash(built, &digest, .{});
    try signature.check(key, try Dir.cwd().readFileAlloc(io, beside, arena, .limited(65)), "0.0.16", digest);
}
