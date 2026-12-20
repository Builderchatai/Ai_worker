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

# Flashlight: PM6150L dual LED flash needs torch_0/torch_1 + switch_2 driven in
# order. Use the virtual /tmp/flashlight node provided by miatoll_flashlight.sh
# (the legacy /sys/class/leds/flashlight node fails in qpnp-flash-v2).
AERA_FLASHLIGHT_ENABLE := 1
AERA_FL_PATH1 := /tmp/flashlight
