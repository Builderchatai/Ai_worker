#!/bin/bash

FDEVICE="miatoll"

aera_get_target_device() {
    local tree_path
    tree_path="${BASH_SOURCE[0]}"
    if [[ "$tree_path" == *"/$FDEVICE/"* ]] || [[ "$tree_path" == *"$FDEVICE"* ]]; then
        AERA_BUILD_DEVICE="$FDEVICE"
    elif set | grep -q "BASH_ARGV.*$FDEVICE"; then
        AERA_BUILD_DEVICE="$FDEVICE"
    fi
}

if [[ -z "${1:-}" && -z "${AERA_BUILD_DEVICE:-}" ]]; then
    aera_get_target_device
fi

if [[ "${1:-}" == "$FDEVICE" || "${AERA_BUILD_DEVICE:-}" == "$FDEVICE" ]]; then
    # Do not set AERA_BUILD_DEVICE here: the build caller must export it before
    # sourcing build/envsetup.sh, as required by AERA's build environment.
    export LC_ALL=C
    export AERA_PRODUCT_PREFIX=AERA
    export AERA_BUILD_STATUS=Unofficial
    export AERA_BUILD_TYPE=Alpha
    export AERA_VANILLA_BUILD=1
    export AERA_ENABLE_ROOT_MANAGER=0
    export AERA_DELETE_AROMAFM=1
    export AERA_DELETE_MAGISK_ADDON=1
    export AERA_USE_UPDATED_MAGISKBOOT=1
    export AERA_USE_BUSYBOX_BINARY=1
    export AERA_USE_DATE_BINARY=1
    export AERA_USE_GREP_BINARY=1
    export AERA_USE_SED_BINARY=1
    export AERA_USE_TAR_BINARY=1
    export AERA_USE_XZ_UTILS=1
    export AERA_USE_ZSTD_BINARY=1
    export AERA_USE_FSCK_EROFS_BINARY=1
    export AERA_SETTINGS_ROOT_DIRECTORY=/data/recovery
    export AERA_MISCELLANEOUS_ROOT_DIRECTORY=/sdcard

    export TARGET_DEVICE_ALT="curtana,joyeuse,gram,excalibur,miatoll"
    export AERA_TARGET_DEVICES="$TARGET_DEVICE_ALT"

    unset AERA_MAINTAINER_PATCH_VERSION
fi
