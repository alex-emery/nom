//! A release's signature: what it covers, the product, version, platform and sha256 of the release's nom-gui, with the release file's name and most bytes, its signing and its check. tools/sign_release.zig signs with it, and an update is checked with it.
const std = @import("std");
const builtin = @import("builtin");
const Ed25519 = std.crypto.sign.Ed25519;

pub const Sha256 = std.crypto.hash.sha2.Sha256;
pub const KeyPair = Ed25519.KeyPair;
pub const Key = [Ed25519.PublicKey.encoded_length]u8;
pub const Signature = [Ed25519.Signature.encoded_length]u8;
pub const Digest = [Sha256.digest_length]u8;

pub const most_bytes = 128 << 20;
pub const file_start = "nom-gui-v";
const platform = @tagName(builtin.target.os.tag) ++ "-" ++ @tagName(builtin.target.cpu.arch);
pub const file_end = "-" ++ platform;

pub fn keyOf(hex: []const u8) error{NotAKey}!Key {
    var key: Key = undefined;
    if (hex.len != 2 * key.len) return error.NotAKey;
    _ = std.fmt.hexToBytes(&key, hex) catch return error.NotAKey;
    return key;
}

pub fn fileName(a: std.mem.Allocator, version: []const u8) ![]u8 {
    return std.mem.concat(a, u8, &.{ file_start, version, file_end });
}

fn covered(buf: []u8, version: []const u8, digest: Digest) ![]const u8 {
    return std.fmt.bufPrint(buf, "nom-gui\n{s}\n{s}\nsha256 {x}\n", .{ version, platform, &digest });
}

pub fn sign(pair: KeyPair, version: []const u8, digest: Digest) !Signature {
    var buf: [256]u8 = undefined;
    return (try pair.sign(try covered(&buf, version, digest), null)).toBytes();
}

pub fn check(key: Key, signature: []const u8, version: []const u8, digest: Digest) error{WrongSignature}!void {
    var buf: [256]u8 = undefined;
    const text = covered(&buf, version, digest) catch return error.WrongSignature;
    if (signature.len != @sizeOf(Signature)) return error.WrongSignature;
    const public = Ed25519.PublicKey.fromBytes(key) catch return error.WrongSignature;
    Ed25519.Signature.fromBytes(signature[0..@sizeOf(Signature)].*).verifyStrict(text, public) catch return error.WrongSignature;
}

const testing = std.testing;

test "a signature holds for the key, version and bytes it was made with, and for no other key, version, byte or length" {
    const pair: KeyPair = .generate(testing.io);
    const key = pair.public_key.toBytes();
    var digest: Digest = undefined;
    Sha256.hash("nom-gui's bytes", &digest, .{});
    const signature = try sign(pair, "0.0.16", digest);
    try check(key, &signature, "0.0.16", digest);
    try testing.expectError(error.WrongSignature, check(KeyPair.generate(testing.io).public_key.toBytes(), &signature, "0.0.16", digest));
    try testing.expectError(error.WrongSignature, check(key, &signature, "0.0.17", digest));
    try testing.expectError(error.WrongSignature, check(key, &signature, "0.0.15", digest));
    try testing.expectError(error.WrongSignature, check(key, signature[0..63], "0.0.16", digest));
    try testing.expectError(error.WrongSignature, check(key, &signature ++ "\n", "0.0.16", digest));
    var changed = signature;
    changed[0] ^= 1;
    try testing.expectError(error.WrongSignature, check(key, &changed, "0.0.16", digest));
    digest[31] ^= 1;
    try testing.expectError(error.WrongSignature, check(key, &signature, "0.0.16", digest));
}

test "what is signed names the product, the version, the platform and the sha256, a line each" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("nom-gui\n0.0.16\nlinux-x86_64\nsha256 " ++ @as([64]u8, @splat('a')) ++ "\n", try covered(&buf, "0.0.16", @splat(0xaa)));
}

test "a release's file is named by its version and platform" {
    const name = try fileName(testing.allocator, "0.0.16");
    defer testing.allocator.free(name);
    try testing.expectEqualStrings("nom-gui-v0.0.16-linux-x86_64", name);
}

test "a public key is 64 hex digits" {
    const hex: [64]u8 = @splat('a');
    try testing.expectEqual(@as(Key, @splat(0xaa)), try keyOf(&hex));
    try testing.expectError(error.NotAKey, keyOf(""));
    try testing.expectError(error.NotAKey, keyOf(hex[0..62]));
    try testing.expectError(error.NotAKey, keyOf(&@as([64]u8, @splat('z'))));
}
