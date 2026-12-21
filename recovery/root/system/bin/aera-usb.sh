#!/system/bin/sh
# Switch the configfs USB gadget between none / adb / mtp / mtp,adb.
# configfs refuses link changes while a UDC is bound, so unbind first. Does
# nothing when the requested function set is already bound.

say() { echo "aera-usb: $*" >/dev/kmsg 2>/dev/null; }

G=/config/usb_gadget/g1
CFG=$G/configs/b.1

case "$1" in
    none) FUNCS="" ;;
    adb) FUNCS="ffs.adb"; PID=0x$(getprop ro.recovery.usb.adb.pid); NAME=adb ;;
    mtp) FUNCS="mtp.gs0"; PID=0xff60; NAME=mtp ;;
    mtp,adb) FUNCS="mtp.gs0 ffs.adb"; PID=0xff68; NAME=mtp_adb ;;
    *) echo "usage: $0 {none|adb|mtp|mtp,adb}" >&2; exit 2 ;;
esac

[ -d "$G" ] || exit 0

CUR=""
for l in "$CFG"/f1 "$CFG"/f2 "$CFG"/f3; do
    [ -L "$l" ] && CUR="$CUR ${l##*/}=$(readlink "$l" | sed 's|.*/||')"
done
WANT=""
i=1
for f in $FUNCS; do
    WANT="$WANT f$i=$f"
    i=$((i + 1))
done

UDC=$(cat "$G/UDC" 2>/dev/null)
if [ -n "$FUNCS" ] && [ -n "$UDC" ] && [ "$CUR" = "$WANT" ]; then
    say "$1 already bound to $UDC"
    exit 0
fi

[ -n "$UDC" ] && echo none > "$G/UDC"
rm -f "$CFG"/f1 "$CFG"/f2 "$CFG"/f3 "$CFG"/f4 "$CFG"/f5
[ -z "$FUNCS" ] && exit 0

[ "$PID" = "0x" ] && PID=0xff60
echo "$NAME" > "$CFG/strings/0x409/configuration"
echo 0x2717 > "$G/idVendor"
echo "$PID" > "$G/idProduct"
i=1
for f in $FUNCS; do
    ln -s "$G/functions/$f" "$CFG/f$i"
    i=$((i + 1))
done
if getprop sys.usb.controller | tr -d '\n' > "$G/UDC"; then
    say "$1 bound to $(cat "$G/UDC")"
else
    say "$1 bind failed (controller=$(getprop sys.usb.controller))"
fi
