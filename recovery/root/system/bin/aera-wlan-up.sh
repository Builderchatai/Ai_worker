#!/system/bin/sh
i=0
while [ "$i" -lt 90 ] && ! test -e /sys/class/net/wlan0; do
    printf 'ON\000' > /dev/wlan
    sleep 2
    i=$((i + 1))
done
test -e /sys/class/net/wlan0 && setprop wifi.driver.ready true
