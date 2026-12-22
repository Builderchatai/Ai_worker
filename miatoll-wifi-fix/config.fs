# mkbootfs applies fs_config() to every ramdisk member. The built-in AOSP
# android_files table has no /sbin rule, so every unmatched file falls back to
# mode 0644 — making /sbin/busybox (and bash, magiskboot, zip, zstd, lz4,
# gnutar, ...) non-executable in recovery. Restore 0755 for the whole tree.
[sbin/]
mode: 0755
user: AID_ROOT
group: AID_ROOT
caps: 0

[sbin/*]
mode: 0755
user: AID_ROOT
group: AID_ROOT
caps: 0
