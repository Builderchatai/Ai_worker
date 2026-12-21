#!/system/bin/sh
# AERA miatoll installed-vendor / modem / persist helper.
#
# The recovery ramdisk only ships a few recovery-only files under /vendor, while
# the installed ROM (logical vendor image) carries the QMI/WLAN daemons, libs and
# configs.  We deliberately do NOT mount the installed image directly on /vendor:
# AERA's startup unmounts /vendor, so mount each installed top-level entry below
# the ramdisk /vendor instead.  /vendor itself is never a mount point, so AERA's
# UnMount_By_Path("/vendor") leaves these child mounts intact while its own
# direct vendor mounts still work normally and hide/reveal them cleanly.
#
# Writes (WCNSS_qcom_cfg.ini, wlan_mac.bin) go to a tmpfs upperdir so the
# recovery-only config is writable without modifying the installed image.

umask 022

BASE=/tmp/aera-vendor
RAMDISK=$BASE/ramdisk
IMAGE=$BASE/image
UPPER=$BASE/upper
WORK=$BASE/work
LOCK=$BASE/lock
LOG=$BASE/log
ENTRIES=$BASE/entries
READY=$BASE/ramdisk_ready
SETUP_OK=$BASE/setup_ok
MAC_OK=$BASE/wlan_cfg_ok
RADIO_WAS_UP=$BASE/radio_was_up

log() {
    echo "$(date 2>/dev/null +%s) $*" >>"$LOG" 2>/dev/null
    if [ -d /data/media/0/AERA ]; then
        echo "$(date 2>/dev/null +%s) $*" >>/data/media/0/AERA/vendor-wlan.log 2>/dev/null
    fi
}

lock() {
    i=0
    while ! mkdir "$LOCK" 2>/dev/null; do
        i=$((i + 1))
        if [ "$i" -ge 100 ]; then
            # Stale lock (holder crashed); break it.
            rmdir "$LOCK" 2>/dev/null
            i=0
        fi
        sleep 0.05
    done
}

unlock() {
    rmdir "$LOCK" 2>/dev/null
}

is_mounted() {
    grep -q " $1 " /proc/mounts 2>/dev/null
}

vendor_mounted() {
    is_mounted /vendor
}

ensure_ramdisk() {
    mkdir -p "$BASE" "$RAMDISK"
    if is_mounted "$RAMDISK"; then
        touch "$READY"
        return 0
    fi
    # Only bind while /vendor is still the recovery ramdisk, never after
    # AERA has mounted the installed image on top of it.
    if [ -f "$READY" ]; then
        return 1
    fi
    if vendor_mounted; then
        return 1
    fi
    if mount --bind /vendor "$RAMDISK"; then
        touch "$READY"
        return 0
    fi
    log "failed to bind ramdisk /vendor -> $RAMDISK"
    return 1
}

find_vendor_device() {
    for d in /dev/block/mapper/vendor /dev/block/by-name/vendor /dev/block/bootdevice/by-name/vendor; do
        if [ -b "$d" ]; then
            echo "$d"
            return 0
        fi
    done
    # Last-resort fallback for this device's dynamic layout.
    if [ -b /dev/block/dm-1 ]; then
        echo /dev/block/dm-1
        return 0
    fi
    return 1
}

mount_image() {
    if is_mounted "$IMAGE"; then
        return 0
    fi
    dev=$(find_vendor_device) || {
        log "vendor block device not available yet"
        return 1
    }
    mkdir -p "$IMAGE"
    if ! mount -t ext4 -o ro,nosuid,nodev "$dev" "$IMAGE"; then
        log "ext4 mount failed for $dev, trying auto"
        if ! mount -o ro,nosuid,nodev "$dev" "$IMAGE"; then
            log "unable to mount installed vendor from $dev"
            return 1
        fi
    fi
    log "mounted installed vendor $dev at $IMAGE"
    return 0
}

mount_entry() {
    name="$1"
    src="$IMAGE/$name"
    dst="/vendor/$name"

    if is_mounted "$dst"; then
        echo "$name" >>"$ENTRIES"
        return 0
    fi

    if [ -d "$src" ]; then
        ram=""
        if is_mounted "$RAMDISK" && [ -d "$RAMDISK/$name" ]; then
            ram="$RAMDISK/$name"
        fi

        lower="$src"
        if [ -n "$ram" ]; then
            case "$name" in
                etc|firmware)
                    # Keep recovery-only manifests and touch/haptic firmware
                    # visible ahead of the installed copy; all other files
                    # still come from the installed image.
                    lower="$ram:$src"
                    ;;
                *)
                    lower="$src:$ram"
                    ;;
            esac
        fi

        mkdir -p "$dst" "$UPPER/$name" "$WORK/$name"
        # The merged directory takes the upperdir's mode. Non-root services
        # (system, wifi, oem_2906) cannot exec from it unless it is traversable.
        chmod 0755 "$UPPER/$name" "$WORK/$name"
        if mount -t overlay overlay \
            -o "lowerdir=$lower,upperdir=$UPPER/$name,workdir=$WORK/$name" \
            "$dst"; then
            echo "$name" >>"$ENTRIES"
            return 0
        fi
        log "overlay mount failed for $name (lower=$lower)"
        return 1
    fi

    if [ -f "$src" ]; then
        parent=$(dirname "$dst")
        mkdir -p "$parent"
        [ -e "$dst" ] || : >"$dst"
        if mount --bind "$src" "$dst"; then
            echo "$name" >>"$ENTRIES"
            return 0
        fi
        log "bind mount failed for file $name"
        return 1
    fi
    return 0
}

setup_vendor() {
    # Never place child mounts under a live installed /vendor mount: they would
    # block AERA's normal unmount and then disappear from view.
    if vendor_mounted; then
        return 0
    fi
    ensure_ramdisk || true
    mount_image || return 1

    : >"$ENTRIES"
    for src in "$IMAGE"/*; do
        [ -e "$src" ] || continue
        name=${src##*/}
        case "$name" in
            lost+found|firmware_mnt) continue ;;
        esac
        mount_entry "$name"
    done
    touch "$SETUP_OK"
    return 0
}

find_modem_device() {
    for d in /dev/block/bootdevice/by-name/modem /dev/block/by-name/modem; do
        if [ -b "$d" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

ensure_modem() {
    # Same child-mount caution as setup_vendor().
    if vendor_mounted; then
        return 0
    fi
    mkdir -p /vendor/firmware_mnt
    if ! is_mounted /vendor/firmware_mnt; then
        dev=$(find_modem_device) || return 0
        if ! mount -t vfat -o ro,nosuid,nodev,shortname=lower,uid=1000,gid=1000,dmask=0227,fmask=0337 "$dev" /vendor/firmware_mnt; then
            log "modem vfat mount failed from $dev"
            return 1
        fi
    fi
    [ -e /firmware ] || ln -s /vendor/firmware_mnt /firmware 2>/dev/null
    return 0
}

find_persist_device() {
    for d in /dev/block/bootdevice/by-name/persist /dev/block/by-name/persist; do
        if [ -b "$d" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

ensure_persist() {
    mkdir -p /mnt/vendor/persist
    if ! is_mounted /mnt/vendor/persist; then
        dev=$(find_persist_device) || return 0
        if ! mount -t ext4 -o rw,nosuid,nodev,noatime "$dev" /mnt/vendor/persist; then
            log "persist mount failed from $dev"
            return 1
        fi
    fi

    chown 0:1000 /mnt/vendor/persist 2>/dev/null
    chmod 0771 /mnt/vendor/persist 2>/dev/null

    # RFS layout expected by rmt_storage/tftp_server and the stock symlinks in
    # /vendor/rfs/msm/mpss.
    mkdir -p \
        /mnt/vendor/persist/rfs/msm/mpss \
        /mnt/vendor/persist/rfs/shared \
        /mnt/vendor/persist/hlos_rfs/shared
    chown 2903:2903 /mnt/vendor/persist/rfs \
        /mnt/vendor/persist/rfs/msm \
        /mnt/vendor/persist/rfs/msm/mpss \
        /mnt/vendor/persist/rfs/shared 2>/dev/null
    chmod 0700 /mnt/vendor/persist/rfs \
        /mnt/vendor/persist/rfs/msm \
        /mnt/vendor/persist/rfs/msm/mpss \
        /mnt/vendor/persist/rfs/shared 2>/dev/null
    chown 2903:2904 /mnt/vendor/persist/hlos_rfs \
        /mnt/vendor/persist/hlos_rfs/shared 2>/dev/null
    chmod 0770 /mnt/vendor/persist/hlos_rfs \
        /mnt/vendor/persist/hlos_rfs/shared 2>/dev/null

    if is_mounted /data; then
        mkdir -p /data/vendor/tombstones/rfs/modem
        chown 2903:1000 /data/vendor/tombstones/rfs/modem 2>/dev/null
        chmod 0770 /data/vendor/tombstones/rfs/modem 2>/dev/null
    fi
    return 0
}

ensure_devices() {
    if [ -e /dev/subsys_modem ]; then
        chown 1000:1000 /dev/subsys_modem 2>/dev/null
        chmod 0640 /dev/subsys_modem 2>/dev/null
    fi
    if [ -e /dev/wlan ]; then
        chown 1010:1010 /dev/wlan 2>/dev/null
        chmod 0660 /dev/wlan 2>/dev/null
    fi
    return 0
}

# AERA writes wlan_mac.bin into the ramdisk /vendor at startup but can only
# enable it in the installed driver config once that config is visible.
prepare_wlan_cfg() {
    [ -f "$MAC_OK" ] && return 0
    [ -f "$SETUP_OK" ] || return 1
    for f in /vendor/firmware/wlan/qca_cld/WCNSS_qcom_cfg.ini /vendor/etc/wifi/WCNSS_qcom_cfg.ini; do
        [ -f "$f" ] || continue
        grep -q '^read_mac_addr_from_mac_file=1' "$f" && continue
        sed -i '/^read_mac_addr_from_mac_file/d' "$f" || {
            log "cannot update $f"
            continue
        }
        if grep -q '^END' "$f"; then
            sed -i 's/^END/read_mac_addr_from_mac_file=1\nEND/' "$f"
        else
            echo "read_mac_addr_from_mac_file=1" >>"$f"
        fi
    done
    touch "$MAC_OK"
}

ensure_all() {
    mkdir -p /tmp/recovery /tmp/recovery/sockets
    chmod 0777 /tmp/recovery /tmp/recovery/sockets 2>/dev/null
    setup_vendor || true
    prepare_wlan_cfg || true
    ensure_modem || true
    ensure_persist || true
    ensure_devices || true
}

stop_radio() {
    running=0
    if [ -e "$RADIO_WAS_UP" ]; then
        running=1
    fi
    for s in wpa_supplicant aera-wlan-driver aera-wlan-bringup aera-cnss-daemon \
             aera-pm-proxy aera-pm-service aera-tftp-server aera-pd-mapper \
             aera-rmt-storage aera-qrtr-ns; do
        state=$(getprop "init.svc.$s")
        if [ "$state" = "running" ] || [ "$state" = "restarting" ]; then
            running=1
        fi
        setprop ctl.stop "$s"
    done
    if [ "$running" = "1" ]; then
        touch "$RADIO_WAS_UP"
    fi
    sleep 0.2
}

teardown_all() {
    # Cannot reach hidden child mounts while AERA has installed /vendor on top.
    if vendor_mounted; then
        return 1
    fi

    busy=0
    if [ -f "$ENTRIES" ]; then
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            if is_mounted "/vendor/$name"; then
                umount "/vendor/$name" 2>/dev/null || busy=1
            fi
        done <"$ENTRIES"
    fi
    if is_mounted /vendor/firmware_mnt; then
        umount /vendor/firmware_mnt 2>/dev/null || busy=1
    fi
    if [ "$busy" = "0" ]; then
        if is_mounted "$IMAGE"; then
            umount "$IMAGE" 2>/dev/null || busy=1
        fi
    fi

    if [ "$busy" != "0" ]; then
        stop_radio
        busy=0
        if [ -f "$ENTRIES" ]; then
            while IFS= read -r name; do
                [ -n "$name" ] || continue
                if is_mounted "/vendor/$name"; then
                    umount "/vendor/$name" 2>/dev/null || busy=1
                fi
            done <"$ENTRIES"
        fi
        if is_mounted /vendor/firmware_mnt; then
            umount /vendor/firmware_mnt 2>/dev/null || busy=1
        fi
        if [ "$busy" = "0" ] && is_mounted "$IMAGE"; then
            umount "$IMAGE" 2>/dev/null || busy=1
        fi
    fi

    if [ "$busy" = "0" ]; then
        rm -f "$ENTRIES" "$SETUP_OK" "$MAC_OK"
        return 0
    fi
    log "teardown still busy"
    return 1
}

is_active() {
    # AERA never sets post.decrypt.modules; "active" simply means /data is
    # mounted (decrypt finished) and we are not entering fastbootd.
    is_mounted /data || return 1
    [ "$(getprop ro.aera.fastbootd)" != "1" ] || return 1
    [ "$(getprop sys.usb.config)" != "none" ] || return 1
    return 0
}

restore_radio_if_needed() {
    if [ -f "$RADIO_WAS_UP" ] && [ -f "$SETUP_OK" ] && ! vendor_mounted; then
        rm -f "$RADIO_WAS_UP"
        setprop sys.aera.wlan.up 1
    fi
}

case "$1" in
    watch)
        tick=0
        mkdir -p "$BASE"
        ensure_ramdisk || true
        while :; do
            if is_active; then
                # ensure_all forks dozens of processes; once everything is
                # mounted only re-check it every ~10s so the UI keeps the CPU.
                if [ -f "$SETUP_OK" ] && [ -f "$MAC_OK" ] && [ "$tick" -lt 20 ]; then
                    tick=$((tick + 1))
                else
                    tick=0
                    lock
                    ensure_all
                    restore_radio_if_needed
                    unlock
                fi
            else
                lock
                teardown_all
                unlock
            fi
            sleep 0.5
        done
        ;;
    ensure)
        mkdir -p "$BASE"
        lock
        ensure_ramdisk || true
        ensure_all
        unlock
        ;;
    teardown)
        mkdir -p "$BASE"
        lock
        teardown_all
        rc=$?
        unlock
        exit $rc
        ;;
    *)
        echo "usage: $0 {watch|ensure|teardown}" >&2
        exit 2
        ;;
esac
