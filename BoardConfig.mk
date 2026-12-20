#
# Copyright (C) 2019 The TwrpBuilder Open-Source Project
#
# Copyright (C) 2020-2026 OrangeFox Recovery Project
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
# http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

# Device-tree location; BoardConfig is evaluated before some product variables.
DEVICE_PATH := device/xiaomi/miatoll

# Architecture
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-2a-dotprod
TARGET_CPU_ABI := arm64-v8a
TARGET_CPU_ABI2 :=
TARGET_CPU_VARIANT := cortex-a76

TARGET_2ND_ARCH := arm
TARGET_2ND_ARCH_VARIANT := armv8-2a
TARGET_2ND_CPU_ABI := armeabi-v7a
TARGET_2ND_CPU_ABI2 := armeabi
TARGET_2ND_CPU_VARIANT := cortex-a55

ENABLE_CPUSETS := true
ENABLE_SCHEDBOOST := true

# 64-bit
TARGET_SUPPORTS_64_BIT_APPS := true
TARGET_IS_64_BIT := true

# Bootloader
PRODUCT_PLATFORM := atoll
TARGET_BOOTLOADER_BOARD_NAME := atoll
TARGET_NO_BOOTLOADER := true
TARGET_USES_UEFI := true

# Platform
TARGET_BOARD_PLATFORM := atoll
TARGET_BOARD_PLATFORM_GPU := qcom-adreno618
QCOM_BOARD_PLATFORMS += atoll
BOARD_USES_QCOM_HARDWARE := true
TARGET_USES_ION := true

# Kernel
BOARD_KERNEL_CMDLINE := console=ttyMSM0,115200n8 \
	androidboot.hardware=qcom \
	androidboot.console=ttyMSM0 \
	androidboot.memcg=1 \
	lpm_levels.sleep_disabled=1 \
	video=vfb:640x400,bpp=32,memsize=3072000 \
	msm_rtb.filter=0x237 \
	service_locator.enable=1 \
	androidboot.usbcontroller=a600000.dwc3 \
	swiotlb=2048 \
	cgroup.memory=nokmem,nosocket \
	androidboot.selinux=permissive \
	androidboot.init_fatal_reboot_target=recovery

BOARD_KERNEL_IMAGE_NAME := Image

BOARD_KERNEL_PAGESIZE := 4096
BOARD_BOOT_HEADER_VERSION := 2
BOARD_KERNEL_BASE          := 0x00000000
BOARD_KERNEL_TAGS_OFFSET   := 0x00000100
BOARD_KERNEL_OFFSET        := 0x00008000
BOARD_KERNEL_SECOND_OFFSET := 0x00f00000
BOARD_RAMDISK_OFFSET       := 0x01000000
BOARD_DTB_OFFSET           := 0x01f00000
TARGET_KERNEL_ARCH := arm64

BOARD_MKBOOTIMG_ARGS += --base $(BOARD_KERNEL_BASE)
BOARD_MKBOOTIMG_ARGS += --pagesize $(BOARD_KERNEL_PAGESIZE)
BOARD_MKBOOTIMG_ARGS += --ramdisk_offset $(BOARD_RAMDISK_OFFSET)
BOARD_MKBOOTIMG_ARGS += --tags_offset $(BOARD_KERNEL_TAGS_OFFSET)
BOARD_MKBOOTIMG_ARGS += --kernel_offset $(BOARD_KERNEL_OFFSET)
BOARD_MKBOOTIMG_ARGS += --second_offset $(BOARD_KERNEL_SECOND_OFFSET)
BOARD_MKBOOTIMG_ARGS += --dtb_offset $(BOARD_DTB_OFFSET)
BOARD_MKBOOTIMG_ARGS += --header_version $(BOARD_BOOT_HEADER_VERSION)

# Erabous is built by the CI kernel job and staged as a matched prebuilt.
# AERA recovery consumes the FBEv2 kernel/DTB set from this tree.
BOARD_INCLUDE_RECOVERY_DTBO := true
BOARD_INCLUDE_DTB_IN_BOOTIMG := true
MIATOLL_FBE_VARIANT ?= FBEv2
ifeq ($(MIATOLL_FBE_VARIANT),FBEv2)
    KERNEL_DIRECTORY := $(DEVICE_PATH)/prebuilt/fbev2
else ifeq ($(MIATOLL_FBE_VARIANT),FBEv1)
    KERNEL_DIRECTORY := $(DEVICE_PATH)/prebuilt
else
    $(error Unsupported MIATOLL_FBE_VARIANT='$(MIATOLL_FBE_VARIANT)')
endif
BOARD_PREBUILT_DTBOIMAGE := $(KERNEL_DIRECTORY)/dtbo.img
TARGET_PREBUILT_KERNEL := $(KERNEL_DIRECTORY)/Image.gz-dtb
BOARD_PREBUILT_DTBIMAGE_DIR := $(DEVICE_PATH)/prebuilt/dtbs

# Avb
BOARD_AVB_ENABLE := true
BOARD_AVB_ROLLBACK_INDEX := $(PLATFORM_SECURITY_PATCH_TIMESTAMP)

# Partitions: miatoll is A-only with a dedicated recovery partition.
AB_OTA_UPDATER := false
BOARD_FLASH_BLOCK_SIZE := 262144
BOARD_BOOTIMAGE_PARTITION_SIZE := 134217728
BOARD_RECOVERYIMAGE_PARTITION_SIZE := 134217728
BOARD_DTBOIMG_PARTITION_SIZE := 8388608

# Dynamic Partition
BOARD_SUPER_PARTITION_SIZE := 9126805504
BOARD_SUPER_PARTITION_GROUPS := qti_dynamic_partitions
BOARD_QTI_DYNAMIC_PARTITIONS_SIZE := 9126805504
BOARD_QTI_DYNAMIC_PARTITIONS_PARTITION_LIST := product vendor system system_ext

# System as root
BOARD_ROOT_EXTRA_FOLDERS := bluetooth dsp firmware persist
BOARD_SUPPRESS_SECURE_ERASE := true

# File systems
TARGET_USERIMAGES_USE_EXT4 := true
TARGET_USERIMAGES_USE_F2FS := true
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_PRODUCTIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_USERDATAIMAGE_FILE_SYSTEM_TYPE := f2fs
TARGET_COPY_OUT_VENDOR := vendor

# Recovery
BOARD_HAS_LARGE_FILESYSTEM := true

# AERA Recovery 16.0 device configuration
AERA_INCLUDE_CRYPTO := true
AERA_INCLUDE_CRYPTO_FBE := true
AERA_USE_FSCRYPT_POLICY := 1
AERA_SKIP_ADDITIONAL_FSTAB := true
AERA_INCLUDE_LOGCAT := true
AERA_INCLUDE_RESETPROP := true
AERA_INCLUDE_LIBRESETPROP := true
AERA_INCLUDE_REPACKTOOLS := true
AERA_INCLUDE_NTFS_3G := true
AERA_EXCLUDE_APEX := true
AERA_EXCLUDE_DEFAULT_USB_INIT := true
AERA_DEFAULT_LANGUAGE := en
AERA_INPUT_BLACKLIST := "hbtp_vm"
AERA_NO_TREBLE_COMPATIBILITY_CHECK := 1
AERA_USE_TOOLBOX := true
AERA_UI_ADAPTIVE_RESOLUTION := true
AERA_BRIGHTNESS_PATH := "/sys/class/backlight/panel0-backlight/brightness"
AERA_FRAMERATE := 60
AERA_NO_SCREEN_BLANK := true
AERA_SCREEN_BLANK_ON_BOOT := true
AERA_THEME := portrait_hdpi
AERA_DEVICE_VERSION := Xiaomi_miatoll
AERA_EXCLUDE_OFFLINE_ROOT_PROVIDERS := 1

# AERA source builds this legacy 4.14 device with its software renderer until
# a matching GPU path is confirmed on hardware. Do not copy Chiron's KGSL flag.

# building
LC_ALL := C
ALLOW_MISSING_DEPENDENCIES := true

# AVB stuff
BOARD_AVB_RECOVERY_KEY_PATH := external/avb/test/data/testkey_rsa4096.pem
BOARD_AVB_RECOVERY_ALGORITHM := SHA256_RSA4096
BOARD_AVB_RECOVERY_ROLLBACK_INDEX := 1
BOARD_AVB_RECOVERY_ROLLBACK_INDEX_LOCATION := 1
BOARD_AVB_MAKE_VBMETA_IMAGE_ARGS += --set_hashtree_disabled_flag
BOARD_AVB_MAKE_VBMETA_IMAGE_ARGS += --flags 3

#
TARGET_COPY_OUT_PRODUCT := product

# cure for "ELF binaries" problems
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true

# deal with "error: overriding commands for target" problems
BUILD_BROKEN_DUP_RULES := true

# Select matching encryption metadata, fstab, and wrapped-key compatibility.
# AERA bring-up defaults to FBEv2; select FBEv1 only for a ROM verified to use it.
MIATOLL_FBE_VARIANT ?= FBEv2
ifeq ($(MIATOLL_FBE_VARIANT),FBEv2)
    TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/recovery/FBEv2/recovery-fbev2.fstab
    PRODUCT_COPY_FILES += $(DEVICE_PATH)/recovery/FBEv2/recovery-fbev2.fstab:$(TARGET_COPY_OUT_RAMDISK)/etc/recovery.fstab
    PRODUCT_COPY_FILES += $(DEVICE_PATH)/recovery/FBEv2/recovery-fbev2-wrap0.fstab:$(TARGET_COPY_OUT_RAMDISK)/etc/recovery-fbev2-wrap0.fstab
    AERA_DEFAULT_BRIGHTNESS := 1638
    AERA_MAX_BRIGHTNESS := 4095
else ifeq ($(MIATOLL_FBE_VARIANT),FBEv1)
    TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/recovery/FBEv1/recovery-fbev1.fstab
    PRODUCT_COPY_FILES += $(DEVICE_PATH)/recovery/FBEv1/recovery-fbev1.fstab:$(TARGET_COPY_OUT_RAMDISK)/etc/recovery.fstab
    AERA_DEFAULT_BRIGHTNESS := 1200
    AERA_MAX_BRIGHTNESS := 2047
else
    $(error Unsupported MIATOLL_FBE_VARIANT='$(MIATOLL_FBE_VARIANT)'; choose FBEv1 or FBEv2)
endif
#
# debug for backups
# AERA_LIBTAR_DEBUG := true
#
