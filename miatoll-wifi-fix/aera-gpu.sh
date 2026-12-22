#!/system/bin/sh
# Boot the Adreno zap shader and (re)probe kgsl before the first EGL open.
#
# kgsl probes from kernel init, but a615_zap.mdt lives on the vendor partition,
# which Android mounts at /vendor before init runs and recovery does not mount
# at all. The probe therefore ends in -EPROBE_DEFER and every GPU node stays
# OFFLINE: "AERA-UI: renderer=software-drm ... gpu=0" in the R1.0 logs.
#
# a615_zap.mdt, a618_gmu.bin and a630_sqe.fw are now bundled in the recovery
# ramdisk under /vendor/firmware, so the zap subsystem can be booted and kgsl
# can request the GMU/SQE images exactly like it does on Android.
LOG=/tmp/recovery.log
log() { echo "I:aera-gpu: $*" >> $LOG; }
# Adreno EGL/GLES and the browser plugin need writable GPU dirs and an ION
# node usable by the non-root browser jail (0664 system:system blocks it).
mkdir -p /data/vendor/gpu /data/misc/gpu 2>/dev/null
chmod 0777 /data/vendor/gpu /data/misc/gpu 2>/dev/null
chmod 0666 /dev/kgsl-3d0 /dev/ion 2>/dev/null

FW=/vendor/firmware
ZAP=
for d in "$FW" /aera-vendor/firmware; do
    if [ -f "$d/a615_zap.mdt" ]; then ZAP="$d"; break; fi
done
if [ -z "$ZAP" ]; then
    log "a615_zap.mdt not found, keeping the software renderer"
    exit 1
fi
log "zap firmware: $ZAP (gmu=$( [ -f $ZAP/a618_gmu.bin ] && echo yes || echo no ) sqe=$( [ -f $ZAP/a630_sqe.fw ] && echo yes || echo no ))"
# kgsl asks request_firmware() for a615_zap.mdt, a618_gmu.bin and a630_sqe.fw
# once the subsystem is up. Point the loader at the ramdisk copy; anything it
# still cannot find (modem.mdt and friends) falls back to ueventd, which keeps
# searching /vendor/firmware_mnt/image.
echo "$ZAP" > /sys/module/firmware_class/parameters/path 2>/dev/null

if [ ! -e /dev/subsys_a615_zap ]; then
    log "/dev/subsys_a615_zap missing, keeping the software renderer"
    exit 1
fi

# The holder process keeps the subsystem powered; see aera-gpu-hold.sh.
if [ "$(getprop init.svc.aera-gpu-hold)" != "running" ]; then
    setprop ctl.start aera-gpu-hold
fi

zap_state() {
    for d in /sys/bus/msm_subsys/devices/subsys*; do
        [ "$(cat $d/firmware_name 2>/dev/null)" = "a615_zap" ] && {
            cat $d/state 2>/dev/null; return 0; }
    done
    return 1
}

i=0
while [ $i -lt 50 ]; do
    [ "$(zap_state)" = "ONLINE" ] && break
    sleep 0.2
    i=$((i + 1))
done
if [ "$(zap_state)" != "ONLINE" ]; then
    log "a615_zap did not reach ONLINE (state=$(zap_state)), keeping the software renderer"
    exit 1
fi
log "a615_zap ONLINE"

# Re-probe kgsl now that the zap shader is loaded. kgsl deferred at boot, so
# the unbind normally fails and the bind does the work.
DRV=/sys/bus/platform/drivers/kgsl-3d
DEV=5000000.qcom,kgsl-3d0
if [ -w $DRV/unbind ]; then
    echo $DEV > $DRV/unbind 2>/dev/null && log "kgsl unbound"
    sleep 1
    echo $DEV > $DRV/bind 2>/dev/null && log "kgsl rebound" || log "kgsl rebind failed"
fi

j=0
while [ $j -lt 15 ] && [ ! -e /dev/kgsl-3d0 ]; do
    sleep 0.2
    j=$((j + 1))
done
if [ -r /sys/class/kgsl/kgsl-3d0/gpu_model ]; then
    log "kgsl model: $(cat /sys/class/kgsl/kgsl-3d0/gpu_model 2>/dev/null)"
fi
if [ -e /dev/kgsl-3d0 ]; then
    log "/dev/kgsl-3d0 present"
else
    log "/dev/kgsl-3d0 still missing after zap"
fi
log "nodes: $(ls -l /dev/kgsl-3d0 /dev/ion 2>&1 | tr '\n' ' ')"
log "egl-subdriver: $(ls -l /vendor/lib64/egl/eglSubDriverAndroid.so 2>&1)"
dmesg 2>/dev/null | grep -iE 'kgsl|gmu|sqe|zap|smmu|iommu' | tail -50 >> $LOG
dmesg 2>/dev/null | tail -30 >> $LOG
exit 0
