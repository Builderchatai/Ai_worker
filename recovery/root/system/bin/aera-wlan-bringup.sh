#!/system/bin/sh
# Bring up the Qualcomm modem/WLAN helper stack for miatoll.
# Invoked from init.recovery.wifi.rc on sys.aera.wlan.up=1.

/system/bin/sh /system/bin/aera-vendor.sh ensure

# pm-service needs /dev/subsys_modem (same ownership as stock) and cnss-daemon
# needs the wifi-owned /dev/wlan node.
[ -e /dev/subsys_modem ] && chown 1000:1000 /dev/subsys_modem && chmod 0640 /dev/subsys_modem
[ -e /dev/wlan ] && chown 1010:1010 /dev/wlan && chmod 0660 /dev/wlan

setprop ctl.start aera-qrtr-ns
i=0
while [ "$i" -lt 20 ] && [ "$(getprop init.svc.aera-qrtr-ns)" != "running" ]; do
    sleep 0.1
    i=$((i + 1))
done

setprop ctl.start aera-rmt-storage
setprop ctl.start aera-pd-mapper
setprop ctl.start aera-tftp-server
setprop ctl.start aera-pm-service
i=0
while [ "$i" -lt 20 ] && [ "$(getprop init.svc.aera-pm-service)" != "running" ]; do
    sleep 0.1
    i=$((i + 1))
done
setprop ctl.start aera-pm-proxy
setprop ctl.start aera-cnss-daemon

# Writes ON to /dev/wlan, waits for wlan0, then sets wifi.driver.ready=true.
setprop ctl.start aera-wlan-driver
