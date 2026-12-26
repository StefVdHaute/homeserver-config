# Temporary workarounds for nixpkgs bugs. Each entry has the upstream link, the
# removal condition and a warning that shows when the condition is met.
{ lib, pkgs, ... }:

let
  gnustepFix = "bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70";
in
{
  nixpkgs.overlays = [
    (final: prev: {
      # Does not build with Clang 23; Thunar's archive plugin needs it through
      # xarchiver and unar. Remove when nixos-unstable contains
      # https://github.com/NixOS/nixpkgs/pull/607236
      gnustep-base = prev.gnustep-base.overrideAttrs (old: {
        patches = old.patches ++ [
          (final.fetchpatch {
            url = "https://github.com/gnustep/libs-base/commit/${gnustepFix}.patch";
            hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
          })
          (final.fetchpatch {
            url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
            hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
          })
        ];
      });

      # The 3.14.11 documentation does not build, so the system profile gets
      # Python without it. Remove when nixos-unstable contains
      # https://github.com/NixOS/nixpkgs/pull/607232
      python3 = removeAttrs prev.python3 [ "doc" ];
    })
  ];

  warnings =
    # Two copies of the patch: the overlay's and the one from nixpkgs.
    lib.optional (lib.count (p: lib.hasInfix gnustepFix (p.name or "")) pkgs.gnustep-base.patches > 1)
      "workarounds.nix: nixpkgs now has the gnustep-base fix. Remove the workaround (nixpkgs#607236)."
    ++ lib.optional (pkgs.python314.version != "3.14.11" || pkgs.python314.doc.sphinxRoot != "Doc")
      "workarounds.nix: the python314 documentation build changed. Check if the workaround is still necessary (nixpkgs#607232).";
}
