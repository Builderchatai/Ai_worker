#!/system/bin/sh
# Trigger the QCA WLAN driver once /dev/wlan and its firmware are ready, then
# publish wifi.driver.ready so init starts wpa_supplicant.
/system/bin/sh /system/bin/aera-vendor.sh ensure
[ -e /dev/wlan ] && chown 1010:1010 /dev/wlan && chmod 0660 /dev/wlan

i=0
while [ "$i" -lt 150 ] && ! [ -e /sys/class/net/wlan0 ]; do
    if [ "$i" -eq 0 ] || [ $((i % 10)) -eq 0 ]; then
        printf 'ON\000' > /dev/wlan
    fi
    sleep 0.2
    i=$((i + 1))
done
if [ -e /sys/class/net/wlan0 ]; then
    setprop wifi.driver.ready true
fi
