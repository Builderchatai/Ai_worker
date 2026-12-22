#!/system/bin/sh
#
# Wi-Fi bring-up / teardown for miatoll in AERA recovery.
# Started from init.recovery.wifi.rc as:
#   aera-wlan.sh supplicant   (bring up modem/WLAN then exec wpa_supplicant)
#   aera-wlan.sh down         (teardown)
#
# This is a direct port of the proven /sdcard/test_wifi.sh sequence, using the
# helper binaries and sec_config bundled inside the recovery ramdisk
# (/sbin/aera-wlan) instead of the /vendor partition copies.  Those files are
# copied to /tmp/aera-wlan/bin and executed from /tmp exactly like the test.

LOG=/tmp/recovery.log
FW_MNT=/vendor/firmware_mnt
MODEM_DEV=/dev/block/bootdevice/by-name/modem
PERSIST_DEV=/dev/block/bootdevice/by-name/persist
TMP=/tmp/aera-wlan
BUNDLE=/sbin/aera-wlan
BIN=$TMP/bin
HELPERS=$TMP/helpers.log
MOUNTED_FLAG=$TMP/.modem_mounted
PERSIST_FLAG=$TMP/.persist_mounted

log() {
    echo "I:aera-wlan: $*" >> $LOG
}

# Same cleanup list as test_wifi.sh section [1], except the init service
# currently executing this script (wpa_supplicant for "supplicant",
# aera-wlan-down for "down"): stopping it would SIGKILL this shell.
stop_stale() {
    local self="$1"
    for s in wpa_supplicant aera-wlan-down aera-cnss-daemon aera-pm-service \
        aera-pm-proxy aera-tftp-server aera-pd-mapper aera-modem \
        aera-rmt-storage aera-qrtr-ns; do
        [ "$s" = "$self" ] && continue
        setprop ctl.stop "$s" 2>/dev/null
    done
    killall cnss-daemon tftp_server pd-mapper rmt_storage qrtr-ns \
        pm-service pm-proxy wpa_supplicant 2>/dev/null
    sleep 1
}

modem_state() {
    for d in /sys/bus/msm_subsys/devices/subsys*; do
        [ "$(cat $d/name 2>/dev/null)" = "modem" ] && cat $d/state 2>/dev/null && return 0
    done
    return 1
}

# Section [2] of test_wifi.sh: modem firmware world-readable for tftp_server.
mount_firmware() {
    umount "$FW_MNT" 2>/dev/null
    mkdir -p "$FW_MNT" /firmware
    if ! mount -t vfat -o ro,shortname=lower,dmask=0222,fmask=0333 \
        "$MODEM_DEV" "$FW_MNT" >> "$HELPERS" 2>&1; then
        log "mount modem failed"
        return 1
    fi
    touch "$MOUNTED_FLAG"
    ln -sfn "$FW_MNT/image" /firmware/image
    return 0
}

# Section [3] of test_wifi.sh: persist + COMPLETE /vendor/rfs tree.
prepare_rfs() {
    if ! grep -q " /persist " /proc/mounts; then
        mkdir -p /persist
        if mount -t ext4 -o ro,nosuid,nodev,noatime "$PERSIST_DEV" /persist >> "$HELPERS" 2>&1; then
            touch "$PERSIST_FLAG"
        elif mount -t ext4 -o rw,nosuid,nodev,noatime "$PERSIST_DEV" /persist >> "$HELPERS" 2>&1; then
            touch "$PERSIST_FLAG"
        else
            log "warning: could not mount persist"
        fi
    fi
    mkdir -p /mnt/vendor
    [ -L /mnt/vendor/persist ] || {
        rmdir /mnt/vendor/persist 2>/dev/null
        ln -sfn /persist /mnt/vendor/persist
    }

    mkdir -p /data/vendor/wifi/sockets /data/vendor/tombstones/rfs 2>/dev/null
    grep -q " /data/vendor/wifi/sockets " /proc/mounts || \
        mount -t tmpfs -o mode=0777,size=2m tmpfs /data/vendor/wifi/sockets 2>/dev/null
    grep -q " /data/vendor/tombstones/rfs " /proc/mounts || \
        mount -t tmpfs -o mode=0777,size=4m tmpfs /data/vendor/tombstones/rfs 2>/dev/null

    for sub in msm/mpss msm/wpss msm/adsp msm/cdsp mdm/mpss mdm/wpss mdm/adsp mdm/cdsp apq/gnss; do
        base=$(basename "$sub")
        t="/vendor/rfs/$sub"
        mkdir -p "$t/readonly/vendor" "/data/vendor/tombstones/rfs/$base" "$TMP/rw/$sub"
        ln -sfn "$FW_MNT" "$t/readonly/firmware"
        ln -sfn /vendor/firmware "$t/readonly/vendor/firmware"
        ln -sfn /persist/hlos_rfs/shared "$t/hlos"
        ln -sfn /persist/rfs/shared "$t/shared"
        if [ -d "/persist/rfs/$sub" ]; then
            ln -sfn "/persist/rfs/$sub" "$t/readwrite"
        else
            ln -sfn "$TMP/rw/$sub" "$t/readwrite"
        fi
        ln -sfn "/data/vendor/tombstones/rfs/$base" "$t/ramdumps"
    done
    ln -sfn /data/vendor/tombstones/rfs/mpss /data/vendor/tombstones/rfs/modem 2>/dev/null
}

wait_wlan0() {
    local i=0
    while [ $i -lt 25 ]; do
        if [ -e /sys/class/net/wlan0 ]; then
            log "wlan0 APPEARED after ${i}s"
            return 0
        fi
        sleep 1
        i=$((i + 1))
    done
    return 1
}

dump_diag() {
    log "net ifaces: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"
    log "subsys: $(for d in /sys/bus/msm_subsys/devices/subsys*; do echo -n "$(cat $d/name 2>/dev/null)=$(cat $d/state 2>/dev/null) "; done)"
    log "daemons: qrtr=$(pidof qrtr-ns) rmt=$(pidof rmt_storage) pd=$(pidof pd-mapper) tftp=$(pidof tftp_server) pm=$(pidof pm-service) pmproxy=$(pidof pm-proxy) cnss=$(pidof cnss-daemon)"
    log "firmware path: $(cat /sys/module/firmware_class/parameters/path 2>/dev/null)"
    log "--- helper logs ---"
    for f in "$TMP/logs"/*.log; do
        [ -f "$f" ] && { echo "--- $f ---"; tail -20 "$f"; } >> $LOG 2>/dev/null
    done
    log "--- rmnet/icnss dmesg ---"
    dmesg 2>/dev/null | grep -iE 'icnss|cnss|wlan|qcacld|tftp|pd-mapper|memshare|qrtr|subsys|firmware|wpss|mpss' | tail -80 >> $LOG
}

wlan_up() {
    log "startup (supplicant)"
    rm -rf "$TMP"
    mkdir -p "$BIN" "$TMP/logs" "$TMP/ramdumps" "$TMP/sockets" "$TMP/rw" /tmp/recovery/sockets
    chmod 0777 /tmp/recovery /tmp/recovery/sockets "$TMP" "$TMP/sockets"

    # [1] stop stale services/daemons (never touch icnss bind/unbind)
    stop_stale wpa_supplicant

    # [2] mount modem firmware world-readable
    mount_firmware || return 1
    log "modem firmware mounted; wlanmdsp=$(ls -l $FW_MNT/image/wlanmdsp.mbn 2>&1)"

    # [3] persist + complete /vendor/rfs tree
    prepare_rfs

    # [4] copy bundled local helpers to executable /tmp (same as test_wifi.sh)
    cp "$BUNDLE"/* "$BIN/" 2>> "$HELPERS"
    chmod 755 "$BIN/"* 2>> "$HELPERS"
    export LD_LIBRARY_PATH=/vendor/lib64:/system/lib64
    log "bundled helpers: $(ls "$BIN" 2>&1 | tr '\n' ' ')"
    if [ -x "$BIN/irsc_util" ] && [ -f "$BIN/sec_config" ]; then
        "$BIN/irsc_util" "$BIN/sec_config" >> "$HELPERS" 2>&1
        log "irsc_util rc=$?"
    else
        log "warning: irsc_util or sec_config missing"
    fi

    # [5] transport daemons + pm-service/pm-proxy, direct background like test
    /system/bin/qrtr-ns -f > "$TMP/logs/qrtr.log" 2>&1 &
    sleep 0.5
    /system/bin/rmt_storage > "$TMP/logs/rmt.log" 2>&1 &
    /system/bin/pd-mapper > "$TMP/logs/pd.log" 2>&1 &
    /system/bin/tftp_server > "$TMP/logs/tftp.log" 2>&1 &
    sleep 1
    if [ -x "$BIN/pm-service" ]; then
        "$BIN/pm-service" > "$TMP/logs/pm-service.log" 2>&1 &
        sleep 0.5
        [ -x "$BIN/pm-proxy" ] && "$BIN/pm-proxy" > "$TMP/logs/pm-proxy.log" 2>&1 &
        sleep 0.5
    fi
    log "daemons: qrtr=$(pidof qrtr-ns) rmt=$(pidof rmt_storage) pd=$(pidof pd-mapper) tftp=$(pidof tftp_server) pm=$(pidof pm-service) pmproxy=$(pidof pm-proxy)"

    # [6] boot modem by holding /dev/subsys_modem open (exact test method)
    ( exec 3</dev/subsys_modem; while true; do sleep 3600; done ) > "$TMP/logs/modem.log" 2>&1 &
    local i=0
    while [ $i -lt 30 ]; do
        [ "$(modem_state)" = "ONLINE" ] && break
        sleep 0.5
        i=$((i + 1))
    done
    log "modem state after $((i / 2))s: $(modem_state)"
    if [ "$(modem_state)" != "ONLINE" ]; then
        dump_diag
        return 1
    fi

    # firmware path ONLY after modem ONLINE
    if [ -f /vendor/firmware/wlan/qca_cld/WCNSS_qcom_cfg.ini ]; then
        echo /vendor/firmware > /sys/module/firmware_class/parameters/path 2>/dev/null
    fi
    log "firmware_class path: $(cat /sys/module/firmware_class/parameters/path 2>/dev/null)"

    # [7] cnss-daemon then ON to /dev/wlan
    /vendor/bin/cnss-daemon -n -l > "$TMP/logs/cnss.log" 2>&1 &
    sleep 3
    log "cnss-daemon pid=$(pidof cnss-daemon)"
    if [ -e /dev/wlan ]; then
        ( printf 'ON\000' > /dev/wlan ) >> "$LOG" 2>&1 &
        log "sent ON to /dev/wlan"
    else
        log "warning: /dev/wlan missing"
    fi

    # [8] wait up to 25s for wlan0
    if ! wait_wlan0; then
        log "wlan0 did not appear in 25s"
        dump_diag
        return 1
    fi
    return 0
}

wlan_down() {
    log "teardown"
    [ -e /dev/wlan ] && printf 'OFF\n' > /dev/wlan 2>/dev/null
    stop_stale aera-wlan-down
    rm -f /data/vendor/wifi/sockets/cnss_user_server /data/vendor/wifi/sockets/cnss_user_client 2>/dev/null
    umount /data/vendor/wifi/sockets 2>/dev/null
    umount /data/vendor/tombstones/rfs 2>/dev/null
    if [ -f "$MOUNTED_FLAG" ]; then
        umount "$FW_MNT" 2>/dev/null
        rm -f "$MOUNTED_FLAG"
    fi
    if [ -f "$PERSIST_FLAG" ]; then
        umount /persist 2>/dev/null
        rm -f "$PERSIST_FLAG"
    fi
    log "wlan stack stopped"
}

case "$1" in
    supplicant)
        wlan_up || exit 1
        exec /system/bin/wpa_supplicant -Dnl80211 -iwlan0 -dd \
            -O/tmp/recovery/sockets -c/vendor/etc/wifi/wpa_supplicant.conf
        ;;
    down)
        wlan_down
        ;;
    *)
        echo "usage: $0 supplicant|down" >&2
        exit 2
        ;;
esac
