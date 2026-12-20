# Device-specific AERA Recovery product configuration for Xiaomi miatoll.
# Copyright (C) 2020-2026 The OrangeFox Recovery Project contributors
# SPDX-License-Identifier: Apache-2.0

DEVICE_PATH := device/xiaomi/miatoll

$(call inherit-product, $(DEVICE_PATH)/aera_miatoll.mk)

# Dynamic partitions and storage
PRODUCT_USE_DYNAMIC_PARTITIONS := true
PRODUCT_SHIPPING_API_LEVEL := 30

# AERA/TWRP recovery services and Qualcomm FBE integration
PRODUCT_PACKAGES += \
    qcom_decrypt \
    qcom_decrypt_fbe \
    fastbootd \
    android.hardware.fastboot@1.0-impl-mock \
    android.hardware.fastboot@1.0-impl-mock.recovery

# Android 11+ Qualcomm display interfaces used by the device's vendor stack
PRODUCT_SOONG_NAMESPACES += \
    $(DEVICE_PATH) \
    vendor/qcom/opensource/commonsys-intf/display

# Device-name aliases accepted by ROM and installer metadata
TARGET_OTA_ASSERT_DEVICE := miatoll,curtana,excalibur,gram,joyeuse

# Bundle Qualcomm recovery init actions. Fstab is selected in BoardConfig.mk.
PRODUCT_COPY_FILES += \
    $(DEVICE_PATH)/recovery/root/init.recovery.qcom.rc:$(TARGET_COPY_OUT_RAMDISK)/init.recovery.qcom.rc \
    $(DEVICE_PATH)/recovery/root/init.recovery.usb.rc:$(TARGET_COPY_OUT_RAMDISK)/init.recovery.usb.rc \
    $(DEVICE_PATH)/recovery/root/ueventd.qcom.rc:$(TARGET_COPY_OUT_RAMDISK)/ueventd.qcom.rc \


BOARD_USES_METADATA_PARTITION := true
BOARD_USES_QCOM_FBE_DECRYPTION := true

# Recovery image and Qualcomm RTC
TARGET_RECOVERY_PIXEL_FORMAT := RGBX_8888
TARGET_USES_MKE2FS := true
TARGET_RECOVERY_QCOM_RTC_FIX := true
TARGET_USES_LOGD := true

# Stage the device's compatible Ion/display libraries for AERA's recovery linker.
TARGET_RECOVERY_DEVICE_MODULES += \
    libion \
    vendor.display.config@1.0 \
    vendor.display.config@2.0 \
    libdisplayconfig.qti
AERA_RECOVERY_ADDITIONAL_RELINK_LIBRARY_FILES += \
    $(TARGET_OUT_SHARED_LIBRARIES)/libion.so \
    $(TARGET_OUT_SYSTEM_EXT_SHARED_LIBRARIES)/vendor.display.config@1.0.so \
    $(TARGET_OUT_SYSTEM_EXT_SHARED_LIBRARIES)/vendor.display.config@2.0.so \
    $(TARGET_OUT_SYSTEM_EXT_SHARED_LIBRARIES)/libdisplayconfig.qti.so

# Package the variant's wrapped-key hook into recovery ramdisk.
ifeq ($(MIATOLL_FBE_VARIANT),FBEv2)
PRODUCT_COPY_FILES += \
    $(DEVICE_PATH)/recovery/FBEv2/wrappedkey-fix-fbev2.sh:$(TARGET_COPY_OUT_RAMDISK)/system/bin/wrappedkey-fix.sh
else ifeq ($(MIATOLL_FBE_VARIANT),FBEv1)
PRODUCT_COPY_FILES += \
    $(DEVICE_PATH)/recovery/FBEv1/wrappedkey-fix-fbev1.sh:$(TARGET_COPY_OUT_RAMDISK)/system/bin/wrappedkey-fix.sh \
    $(DEVICE_PATH)/recovery/FBEv1/recovery-fbev1.fstab:$(TARGET_COPY_OUT_RAMDISK)/etc/recovery-fbev1.fstab
endif

# Keep the process scheduling profiles required by logd and key services.
PRODUCT_COPY_FILES += \
    system/core/libprocessgroup/profiles/task_profiles.json:recovery/root/system/etc/task_profiles.json
