#!/system/bin/sh
#
# Wi-Fi bring-up / teardown for miatoll in AERA recovery.
# Started from init.recovery.wifi.rc as "aera-wlan.sh supplicant|down".
#
# WCN3990 has no firmware of its own: it runs as a process on the modem. So
# the modem has to be booted, with the helpers it needs:
#   qrtr-ns     - QRTR name service (QMI transport)
#   rmt_storage - modem EFS access
#   pd-mapper   - tells the kernel which modem process hosts the WLAN service
#   tftp_server - serves wlanmdsp.mbn / bdwlan.* from the modem partition
#   aera-modem  - holds /dev/subsys_modem open, which keeps the modem powered
# On a completely clean boot every helper output goes to
# /tmp/aera-wlan/helpers.log (not recovery.log).
#
# Start order matters: cnss-daemon has to be a registered WLFW client before
# the modem announces its wlan protection domain. On a cold boot that
# announcement happens once, during modem bring-up; a daemon started after it
# sat in wlfw_service_request forever and wlan0 never appeared (seen in the
# R1.0 logs). Android starts cnss-daemon and the modem at practically the same
# instant, so mirror that: helpers -> cnss-daemon -> modem.
#
# Once the kernel icnss driver receives WLFW "FW ready" over QMI it probes
# qcacld, which loads wlanmdsp.mbn and creates wlan0. Writing ON to /dev/wlan
# only notifies hdd/wpa_supplicant state; it does not start the firmware, so
# wlan0 is waited for before writing it.

LOG=/tmp/recovery.log
FW_MNT=/vendor/firmware_mnt
MODEM_DEV=/dev/block/bootdevice/by-name/modem
PERSIST_DEV=/dev/block/bootdevice/by-name/persist
RFS=/vendor/rfs/msm/mpss
HELPERS=/tmp/aera-wlan/helpers.log
TMP=/tmp/aera-wlan
export LD_LIBRARY_PATH=/vendor/lib64:/vendor/lib:/system/lib64:/system/lib:/sbin
MOUNTED_FLAG=$TMP/.modem_mounted
PERSIST_FLAG=$TMP/.persist_mounted
ICNSS_DEV=18800000.qcom,icnss
ICNSS_DRV=/sys/bus/platform/drivers/icnss

log() {
    echo "I:aera-wlan: $*" >> $LOG
}

# svc_wait <service> <state> <tries of 0.2s>
svc_wait() {
    local i=0
    while [ $i -lt $3 ]; do
        [ "$(getprop init.svc.$1)" = "$2" ] && return 0
        sleep 0.2
        i=$((i + 1))
    done
    return 1
}

mount_persist() {
    grep -q " /persist " /proc/mounts && return 0
    mkdir -p /persist 2>/dev/null
    mount -t ext4 -o rw,nosuid,nodev,noatime $PERSIST_DEV /persist || return 1
    touch $PERSIST_FLAG
}

# The ROM's /vendor/rfs tree links hlos/readwrite/shared/ramdumps to
# /mnt/vendor/persist, /data/vendor/tombstones and /vendor/firmware_mnt.
# Recovery mounts persist at /persist and has no decrypted /data, so make
# every target exist; otherwise tftp_server cannot initialize its folders and
# the modem never gets wlanmdsp.mbn.
prepare_rfs() {
    mkdir -p $TMP/readwrite $TMP/shared $TMP/hlos $TMP/ramdumps
    if [ ! -e /mnt/vendor/persist ] || [ -z "$(ls -A /mnt/vendor/persist 2>/dev/null)" ]; then
        mkdir -p /mnt/vendor
        rmdir /mnt/vendor/persist 2>/dev/null
        ln -sfn /persist /mnt/vendor/persist
    fi
    mkdir -p /persist/hlos_rfs/shared /persist/rfs/shared 2>/dev/null

    # Session-only tmpfs for daemon sockets and modem ramdumps: nothing must
    # survive on /data after rebooting back to Android.
    mkdir -p /data/vendor/wifi/sockets /data/vendor/tombstones/rfs 2>/dev/null
    grep -q " /data/vendor/wifi/sockets " /proc/mounts || \
        mount -t tmpfs -o mode=0777,size=2m tmpfs /data/vendor/wifi/sockets 2>/dev/null
    grep -q " /data/vendor/tombstones/rfs " /proc/mounts || \
        mount -t tmpfs -o mode=0777,size=4m tmpfs /data/vendor/tombstones/rfs 2>/dev/null
    chmod 0777 /data/vendor/wifi/sockets /data/vendor/tombstones/rfs 2>/dev/null

    # tftp_server serves each protection domain from /vendor/rfs/<soc>/<sub>.
    # The WLAN firmware runs in the modem's wpss PD (modemuw.jsn:
    # msm/modem/wlan_pd -> wlan/fw). Rebuild the complete tree exactly like
    # Android: every tree needs readonly/firmware, readonly/vendor/firmware,
    # hlos, shared, readwrite and ramdumps before tftp_server starts.
    for sub in msm/mpss msm/wpss msm/adsp msm/cdsp mdm/mpss mdm/wpss mdm/adsp mdm/cdsp apq/gnss; do
        base=$(basename $sub)
        t=/vendor/rfs/$sub
        mkdir -p $t/readonly/vendor /data/vendor/tombstones/rfs/$base $TMP/rw/$sub 2>/dev/null
        ln -sfn $FW_MNT $t/readonly/firmware 2>/dev/null
        ln -sfn /vendor/firmware $t/readonly/vendor/firmware 2>/dev/null
        ln -sfn /persist/hlos_rfs/shared $t/hlos 2>/dev/null
        ln -sfn /persist/rfs/shared $t/shared 2>/dev/null
        if [ -d /persist/rfs/$sub ]; then
            ln -sfn /persist/rfs/$sub $t/readwrite 2>/dev/null
        else
            ln -sfn $TMP/rw/$sub $t/readwrite 2>/dev/null
        fi
        ln -sfn /data/vendor/tombstones/rfs/$base $t/ramdumps 2>/dev/null
    done
    ln -sfn /data/vendor/tombstones/rfs/mpss /data/vendor/tombstones/rfs/modem 2>/dev/null
    chmod -R 0777 /data/vendor/tombstones/rfs 2>/dev/null
}

modem_state() {
    for d in /sys/bus/msm_subsys/devices/subsys*; do
        [ "$(cat $d/name 2>/dev/null)" = "modem" ] && cat $d/state 2>/dev/null && return 0
    done
    return 1
}

mount_modem() {
    if ! grep -q " $FW_MNT " /proc/mounts; then
        mkdir -p $FW_MNT 2>/dev/null
        # tftp_server drops to uid 2903 (vendor_rfs), which has no supplementary
        # group 1000 in recovery. Keep the modem firmware world-readable so it
        # can open wlanmdsp.mbn and the modem metadata .jsn files.
        mount -t vfat -o ro,shortname=lower,dmask=0222,fmask=0333 \
            $MODEM_DEV $FW_MNT || return 1
        touch $MOUNTED_FLAG
    fi
    mkdir -p /firmware 2>/dev/null
    ln -sfn $FW_MNT/image /firmware/image 2>/dev/null
    return 0
}

# icnss probes qcacld from kernel init, long before recovery can mount the
# modem partition, so its WLFW/QMI client is parked and waits for the modem.
# Never unbind it to "refresh" that: icnss_remove() never clears the global
# penv, so a rebind fails with -EEXIST and the driver is dead for the session
# (icnss.c: icnss_probe()/icnss_remove(), 5.15). The kernel log from R1.0
# shows exactly that: "Removing driver: state: 0x180" then
# "Driver is already initialized / probe failed with error -17".
#
# The daemon's WLFW lookup is what gets the modem's wlan PD going, so the modem
# has to be up first (see wlan_up for the Android boot timeline).
cnss_starts() {
    local n
    n=$(dmesg 2>/dev/null | grep -c "wlfw_service_request: Start the pthread")
    echo "${n:-0}"
}

# WLFW progress markers. On Android's own boot the order inside one second is
#   modem: Brought out of reset
#   memshare_alloc ... 5242880        (the modem's wpss/wlan PD taking FW RAM)
#   icnss_qmi: QMI Server Connected   (WLFW service now exists)
#   wlfw_build_cal_table / icnss: WLAN FW is ready
# If the memshare allocation never happens the PD itself failed to start; if
# it happens but no QMI server appears, cnss-daemon never got its client in.
wlfw_servers() {
    local n
    n=$(dmesg 2>/dev/null | grep -c "icnss_qmi: QMI Server Connected")
    echo "${n:-0}"
}

pd_allocations() {
    local n
    n=$(dmesg 2>/dev/null | grep -c "memshare_alloc: memory alloc request")
    echo "${n:-0}"
}

# wait_growth <marker> <baseline> <tenths of a second>
wait_growth() {
    local marker="$1" baseline="$2" limit="$3" i=0
    while [ $i -lt $limit ]; do
        [ "$($marker)" -gt "$baseline" ] && return 0
        sleep 0.1
        i=$((i + 1))
    done
    return 1
}

wait_cnss_client() {
    local baseline="$1" limit="$2" i=0
    while [ $i -lt $limit ]; do
        [ "$(cnss_starts)" -gt "$baseline" ] && return 0
        sleep 0.5
        i=$((i + 1))
    done
    return 1
}

# cnss-daemon performs one WLFW service lookup and then waits. A lookup made
# while the modem was still down (the old "cnss before modem" order) never
# reaches the modem, and nothing asks again. Restarting the daemon makes a
# fresh lookup, which is what brings the WLFW server up on Android.
cnss_cycle() {
    setprop ctl.stop aera-cnss-daemon
    local i=0
    while [ $i -lt 50 ] && \
          [ "$(getprop init.svc.aera-cnss-daemon)" = "running" ]; do
        sleep 0.2
        i=$((i + 1))
    done
    local before=$(cnss_starts)
    setprop ctl.start aera-cnss-daemon
    svc_wait aera-cnss-daemon running 25 || log "cnss-daemon did not start"
    wait_cnss_client "$before" 60 && log "cnss WLFW pthread up" || \
        log "warning: cnss WLFW pthread missing"
}

# modem_state is OFFLINE while the helper is not holding /dev/subsys_modem.
restart_modem() {
    log "restarting modem (same order as the first boot)"
    setprop ctl.stop aera-modem
    local i=0
    while [ $i -lt 50 ]; do
        case "$(modem_state)" in OFFLINE|"") break;; esac
        sleep 0.2
        i=$((i + 1))
    done
    sleep 1
    setprop ctl.start aera-modem
    i=0
    while [ $i -lt 225 ]; do
        [ "$(modem_state)" = "ONLINE" ] && { log "modem ONLINE again"; return 0; }
        sleep 0.2
        i=$((i + 1))
    done
    log "modem restart did not reach ONLINE (state=$(modem_state))"
    return 1
}

dump_wlan_diag() {
    local reason="$1"
    log "wlan0 did not appear ($reason)"
    log "services: modem=$(getprop init.svc.aera-modem) qrtr=$(getprop init.svc.aera-qrtr-ns) rmt=$(getprop init.svc.aera-rmt-storage) pd=$(getprop init.svc.aera-pd-mapper) tftp=$(getprop init.svc.aera-tftp-server) pm=$(getprop init.svc.aera-pm-service) pmproxy=$(getprop init.svc.aera-pm-proxy) cnss=$(getprop init.svc.aera-cnss-daemon)"
    log "icnss driver: $(readlink /sys/bus/platform/devices/$ICNSS_DEV/driver 2>/dev/null)"
    log "rfs: hlos=$(ls -ld $RFS/hlos 2>/dev/null) readwrite=$(ls -ld $RFS/readwrite 2>/dev/null) shared=$(ls -ld $RFS/shared 2>/dev/null) ramdumps=$(ls -ld $RFS/ramdumps 2>/dev/null) firmware=$(ls -ld $RFS/readonly/firmware 2>/dev/null)"
    log "wpss: hlos=$(ls -ld /vendor/rfs/mdm/wpss/hlos 2>/dev/null) readwrite=$(ls -ld /vendor/rfs/mdm/wpss/readwrite 2>/dev/null) firmware=$(ls -ld /vendor/rfs/mdm/wpss/readonly/firmware/image/wlanmdsp.mbn 2>/dev/null) tomb=$(ls -ld /data/vendor/tombstones/rfs/wpss 2>/dev/null)"
    log "jsn: $(ls $FW_MNT/image/*.jsn 2>/dev/null | tr '\n' ' ')"
    log "wlan fw: $(ls $FW_MNT/image/wlanmdsp.mbn $FW_MNT/image/wlanmdsp.b00 2>/dev/null | tr '\n' ' ')"
    log "subsys: $(for d in /sys/bus/msm_subsys/devices/subsys*; do echo -n "$(cat $d/name 2>/dev/null)=$(cat $d/state 2>/dev/null) "; done)"
    log "wlfw: pd-alloc=$(pd_allocations) qmi-servers=$(wlfw_servers) cnss-pthreads=$(cnss_starts)"
    log "firmware path: $(cat /sys/module/firmware_class/parameters/path 2>/dev/null)"
    log "fw files: zap=$(ls /vendor/firmware/a615_zap.mdt 2>/dev/null) gmu=$(ls /vendor/firmware/a618_gmu.bin 2>/dev/null) sqe=$(ls /vendor/firmware/a630_sqe.fw 2>/dev/null) cfg=$(ls /vendor/firmware/wlan/qca_cld/WCNSS_qcom_cfg.ini 2>/dev/null)"
    log "kgsl: $(cat /sys/class/kgsl/kgsl-3d0/gpu_model 2>/dev/null) dev=$(ls /dev/kgsl-3d0 2>/dev/null)"
    log "qrtr: $(ls /sys/class/net 2>/dev/null | tr '\n' ' ')"
    log "--- helpers.log ---"
    tail -30 $HELPERS >> $LOG 2>/dev/null
    log "kgsl: $(ls -l /dev/kgsl-3d0 2>/dev/null) state=$(cat /sys/bus/msm_subsys/devices/subsys*/state 2>/dev/null | tr '\n' ' ')"
    log "--- dmesg (filtered) ---"
    dmesg | grep -iE "icnss|wlfw|wlanmdsp|wlan|cnss|subsys|modem|pil|qrtr|qmi|glink|ipa|elf|locator|notifier|tftp|wpss|memshare" | tail -160 >> $LOG
    log "--- dmesg (raw tail) ---"
    dmesg | tail -200 >> $LOG
}

wait_wlan0() {
    local limit="$1" i=0
    while [ $i -lt $limit ]; do
        if [ -e /sys/class/net/wlan0 ]; then
            log "wlan0 is up after $((i * 2))s"
            return 0
        fi
        sleep 2
        i=$((i + 1))
    done
    return 1
}

wlan_up() {
    svc_wait aera-wlan-down running 1 && svc_wait aera-wlan-down stopped 50

    mkdir -p $TMP /tmp/recovery/sockets
    chmod 0777 /tmp/recovery /tmp/recovery/sockets

    if [ "$(getprop init.svc.aera-modem)" != "running" ]; then
        if ! mount_modem; then
            log "cannot mount $MODEM_DEV on $FW_MNT, giving up"
            return 1
        fi
        if mount_persist; then
            log "persist mounted at /persist"
        else
            log "warning: could not mount persist at /persist"
        fi
        prepare_rfs
        [ -f $FW_MNT/image/wlanmdsp.mbn ] || log "wlanmdsp.mbn not found in $FW_MNT/image"
        [ -f $FW_MNT/image/modem.mdt ] || log "modem.mdt not found in $FW_MNT/image"
        # The kernel firmware loader needs the path; recovery has nothing set it
        echo "$FW_MNT/image" > /sys/module/firmware_class/parameters/path 2>/dev/null
        log "firmware path: $(cat /sys/module/firmware_class/parameters/path 2>/dev/null)"

        setprop persist.vendor.pd_locater_debug 1 2>/dev/null

        # Program the modem's IRSC rules before the modem is brought online.
        {
            echo "=== start irsc-util: /vendor/bin/irsc_util /vendor/etc/sec_config"
            /vendor/bin/irsc_util /vendor/etc/sec_config
            echo "=== irsc-util rc=$?"
        } >> $HELPERS 2>&1
        log "irsc_util done"

        setprop ctl.start aera-qrtr-ns
        svc_wait aera-qrtr-ns running 25 || log "qrtr-ns did not start"
        setprop ctl.start aera-rmt-storage
        setprop ctl.start aera-pd-mapper
        setprop ctl.start aera-tftp-server
        svc_wait aera-rmt-storage running 25 || log "rmt_storage did not start"
        svc_wait aera-pd-mapper running 25 || log "pd-mapper did not start"
        svc_wait aera-tftp-server running 25 || log "tftp_server did not start"
        # Both bind their QRTR services a moment after init reports the
        # process as running; the modem asks for its PD definitions as soon
        # as it boots.
        sleep 1

        # pm-service/pm-proxy must be up before the modem boots: they own the
        # service-notifier client for msm/modem/wlan_pd, and without them the
        # modem never announces wlan_pd or its WLFW QMI service (return 180).
        setprop ctl.start aera-pm-service
        svc_wait aera-pm-service running 25 || log "pm-service did not start"
        sleep 0.5
        setprop ctl.start aera-pm-proxy
        sleep 0.5
    fi

    # cnss-daemon binds a pathname socket in /data/vendor/wifi/sockets.
    # Left on persistent /data it is root-owned and unlabeled, so after
    # rebooting to Android the ROM's cnss-daemon hits EADDRINUSE and SELinux
    # refuses its unlink, leaving Wi-Fi permanently off. Clear any stale
    # socket, then hide the directory behind a tmpfs so nothing survives a
    # recovery session (even an unclean reboot).
    mkdir -p /data/vendor/wifi/sockets 2>/dev/null
    if grep -q ' /data ' /proc/mounts; then
        rm -f /data/vendor/wifi/sockets/cnss_user_server /data/vendor/wifi/sockets/cnss_user_client
        if ! grep -q ' /data/vendor/wifi/sockets ' /proc/mounts; then
            mount -t tmpfs -o mode=0777,size=1m tmpfs /data/vendor/wifi/sockets 2>/dev/null || \
                log "warning: could not tmpfs-mount /data/vendor/wifi/sockets"
        fi
        chmod 0777 /data/vendor/wifi/sockets 2>/dev/null
    else
        log "warning: /data not mounted, cnss socket may persist"
    fi

    # The WLFW sequence on Android (kernel logcat from this very phone):
    #   13:29:28.395  modem start
    #   13:29:30.460  modem: Brought out of reset
    #   13:29:30.498  cnss-daemon: wlfw_service_request: Start the pthread
    #   13:29:30.717  memshare_alloc ... 5242880   (modem's wlan PD)
    #   13:29:31.445  icnss_qmi: QMI Server Connected
    #   13:29:36.318  icnss: WLAN FW is ready
    # The modem goes first, cnss-daemon right after it, and the WLFW server
    # appears about a second later. The R1.0/current recovery logs show the
    # daemon's lookup happening *before* the modem is out of reset and the WLFW
    # server never appearing at all, so mirror Android's order here.
    if [ "$(getprop init.svc.aera-modem)" != "running" ]; then
        setprop ctl.start aera-modem
        log "modem start requested"
        # Opening /dev/subsys_modem runs pil_boot() before open() returns, so
        # the modem is ONLINE only after modem.mdt and modem.bXX were loaded.
        local mi=0
        while [ $mi -lt 225 ]; do
            [ "$(modem_state)" = "ONLINE" ] && break
            if [ "$(getprop init.svc.aera-modem)" = "stopped" ]; then
                log "aera-modem exited before modem came online"
                dump_wlan_diag "modem service exited"
                return 1
            fi
            sleep 0.2
            mi=$((mi + 1))
        done
        if [ "$(modem_state)" != "ONLINE" ]; then
            log "modem did not reach ONLINE (state=$(modem_state))"
            dump_wlan_diag "modem offline"
            return 1
        fi
        log "modem ONLINE"
    fi

    # qcacld (built into this kernel) reads /vendor/firmware/wlan/qca_cld/
    # WCNSS_qcom_cfg.ini as soon as icnss reports "WLAN FW is ready". Android
    # always has /vendor mounted; recovery ships that file in the ramdisk, so
    # point the loader there now that the modem firmware has been loaded.
    if [ -f /vendor/firmware/wlan/qca_cld/WCNSS_qcom_cfg.ini ]; then
        echo /vendor/firmware > /sys/module/firmware_class/parameters/path 2>/dev/null
        log "qcacld firmware path: /vendor/firmware"
    else
        log "warning: WCNSS_qcom_cfg.ini missing, qcacld may fail to start"
    fi

    local pd_before=$(pd_allocations)
    local srv_before=$(wlfw_servers)

    if [ "$(getprop init.svc.aera-cnss-daemon)" != "running" ]; then
        local cnss_before=$(cnss_starts)
        setprop ctl.start aera-cnss-daemon
        svc_wait aera-cnss-daemon running 25 || log "cnss-daemon did not start"
        wait_cnss_client "$cnss_before" 40 && log "cnss WLFW pthread up" || \
            log "warning: cnss WLFW pthread missing"
    fi

    # Tell /dev/wlan to power on the WLAN driver (same 3-byte NUL string
    # the working recovery test wrote). Run it in the background so a blocking
    # character-device write cannot stall the bring-up script.
    sleep 3
    if [ -e /dev/wlan ]; then
        ( printf 'ON\000' > /dev/wlan ) 2>/dev/null &
        log "wrote ON to /dev/wlan"
    else
        log "warning: /dev/wlan missing"
    fi

    # A fresh WLFW lookup from the daemon is what starts the modem's wlan PD.
    if ! wait_growth wlfw_servers "$srv_before" 200; then
        log "no WLFW server 20s after modem ONLINE (pd-alloc=$(pd_allocations))"
        cnss_cycle
        if ! wait_growth wlfw_servers "$srv_before" 100; then
            log "still no WLFW server after a cnss restart (pd-alloc=$(pd_allocations))"
            if restart_modem; then
                if ! wait_growth wlfw_servers "$srv_before" 150; then
                    cnss_cycle
                    wait_growth wlfw_servers "$srv_before" 100 || \
                        log "no WLFW server after modem restart"
                fi
            fi
        fi
    fi

    log "wlfw: pd-alloc=$(pd_allocations) qmi-servers=$(wlfw_servers)"

    # wlan0 appears once qcacld has loaded wlanmdsp.mbn and the calibrations;
    # that takes several seconds after "WLAN FW is ready".
    if wait_wlan0 45; then
        return 0
    fi
    dump_wlan_diag "wlan0 missing after WLFW bring-up"
    return 1
}

wlan_down() {
    [ -e /dev/wlan ] && printf 'OFF\n' > /dev/wlan 2>/dev/null

    # Let the modem shut down while rmt_storage can still take its final sync.
    setprop ctl.stop aera-cnss-daemon
    sleep 1
    rm -f /data/vendor/wifi/sockets/cnss_user_server /data/vendor/wifi/sockets/cnss_user_client 2>/dev/null
    umount /data/vendor/wifi/sockets 2>/dev/null
    setprop ctl.stop aera-pm-proxy
    setprop ctl.stop aera-pm-service
    setprop ctl.stop aera-modem
    sleep 3
    setprop ctl.stop aera-tftp-server
    setprop ctl.stop aera-pd-mapper
    setprop ctl.stop aera-rmt-storage
    setprop ctl.stop aera-qrtr-ns
    umount /data/vendor/tombstones/rfs 2>/dev/null

    if [ -f $MOUNTED_FLAG ]; then
        umount $FW_MNT 2>/dev/null
        rm -f $MOUNTED_FLAG
    fi
    if [ -f $PERSIST_FLAG ]; then
        umount /persist 2>/dev/null
        rm -f $PERSIST_FLAG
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
