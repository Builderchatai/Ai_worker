# AERA Recovery device-specific configuration for Xiaomi miatoll.
# Copyright (C) 2026 AERA Recovery Project contributors
# SPDX-License-Identifier: Apache-2.0

AERA_MAINTAINER := Community port
AERA_DEVICE_VERSION := Xiaomi_miatoll
AERA_SCREEN_H := 2400
AERA_STATUS_H := 108
AERA_STATUS_INDENT_LEFT := 48
AERA_STATUS_INDENT_RIGHT := 48
AERA_OPTIONS_LIST_NUM := 11
AERA_NO_TREBLE_COMPATIBILITY_CHECK := 1
AERA_EXCLUDE_OFFLINE_ROOT_PROVIDERS := 1
AERA_ENABLE_WLAN := 1

# Flashlight: AERA auto-picks /sys/class/leds/flashlight (present on this device)
AERA_FLASHLIGHT_ENABLE := 1
