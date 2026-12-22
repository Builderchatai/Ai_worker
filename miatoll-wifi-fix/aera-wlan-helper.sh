#!/system/bin/sh
# Capture a Wi-Fi helper's stderr/stdout into /tmp/aera-wlan/helpers.log so a
# failed firmware bring-up can be diagnosed from recovery.log.
name="$1"
shift
mkdir -p /tmp/aera-wlan
chmod 0777 /tmp/aera-wlan 2>/dev/null
# Recovery's ramdisk vendor helpers need the vendor and system lib directories
# on the linker path (pm-service pulls libperipheral_client/qmi from vendor).
export LD_LIBRARY_PATH=/vendor/lib64:/vendor/lib:/system/lib64:/system/lib:/sbin
{
    echo "=== start $name: $*"
    exec "$@"
} >> /tmp/aera-wlan/helpers.log 2>&1
