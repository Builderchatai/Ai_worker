# AERA Recovery device tree for Xiaomi miatoll

Experimental community bring-up for the Xiaomi Redmi Note 9 family (`miatoll`: `curtana`, `joyeuse`, `excalibur`, `gram`) on AERA Recovery Android 16 (`aera-16.0`). This tree is **not official AERA support**. A successful build is not evidence of boot, touch, display, USB, or decryption compatibility; keep a tested stock restore path and validate on the exact device/firmware before flashing.

## Device baseline

| Property | miatoll |
| --- | --- |
| SoC | Qualcomm SM7125 / Snapdragon 720G (`atoll`) |
| GPU | Adreno 618 |
| Layout | A-only, dedicated recovery partition, dynamic `super` |
| Recovery partition budget | 128 MiB (134,217,728 bytes) |
| Boot image header | v2, embedded kernel/DTB and recovery DTBO |
| Storage | UFS plus MicroSDXC |
| Encryption | Separate FBEv1 and FBEv2 fstab data; AERA workflow defaults to FBEv2 |
| Kernel | Erabous 4.14.357 source build for the FBEv2 workflow; tree prebuilts remain for recovery-only/FBEv1 builds |

The AERA Chiron tree is used as a **structural reference** for a non-A/B Qualcomm device, not as a source of Chiron-specific boot parameters, vendor blobs, display paths, keymaster versions, or partition sizes. miatoll uses its own SM7125 boot layout, dynamic-partition geometry, display stack, and Keymaster 4.x/Gatekeeper services.

## AERA build workflow

Run **Build AERA Recovery (miatoll)** from GitHub Actions on this branch. The workflow:

1. Builds the Erabous kernel using the existing Erabous-aware kernel workflow (for FBEv2 builds).
2. Syncs AERA Android 16 (`aera-16.0`), checks out this device tree into `device/xiaomi/miatoll`, and stages the matching kernel.
3. Sets `AERA_BUILD_DEVICE=miatoll` and the selected `MIATOLL_FBE_VARIANT` before `build/envsetup.sh`, then builds `twrp_miatoll-bp2a-eng` and `recoveryimage`.
4. Checks for a non-empty recovery image and checks that it fits the configured 128 MiB partition budget.

The AERA Android 16 manifest and its required AERA forks are currently public; HTTPS source sync does not need a GitHub token.

For a manual local build, use an AERA 16.0 checkout with the required private-source access:

```sh
repo init -u https://github.com/AERA-Recovery/android_manifest.git -b aera-16.0 --depth=1
repo sync -c --force-sync --no-clone-bundle --no-tags -j4
git clone -b arena/39f3296d-ofox-builder-miatoll \
  https://github.com/Nihal-live/Ofox_Builder_miatoll.git \
  device/xiaomi/miatoll
export AERA_BUILD_DEVICE=miatoll
export MIATOLL_FBE_VARIANT=FBEv2
export ALLOW_MISSING_DEPENDENCIES=true
export LC_ALL=C
source build/envsetup.sh
lunch aera_miatoll-eng
mka adbd recoveryimage
```

Expected output is under `out/target/product/miatoll/`.

## Device-specific integration

- `BoardConfig.mk` retains miatoll's own header-v2 offsets, dedicated recovery/DTBO budgets, dynamic-partition layout, prebuilt DTBs, display brightness node and FBE-aware fstab selection. It declares `AB_OTA_UPDATER := false` for the A-only layout.
- `device.mk` keeps Qualcomm decryption packages, miatoll display dependencies, and recovery library relinking. Device vendor services and blobs remain in `recovery/root/`.
- `aera_miatoll.mk` contains the AERA UI/device settings; `vendorsetup.sh` guards AERA packaging exports for this device.
- WLAN, mobile data, audio, early settings, and Root Manager are not enabled as a claim of working support. Add them only after packaging the device-matched firmware/modules and testing their service ordering.
- FBEv1 and FBEv2 must not be mixed. Select the variant matching the installed ROM; the Erabous full-kernel workflow is paired with the FBEv2 kernel/DTB set.

## AERA source/configuration scope

AERA uses `AERA_` configuration and its own Android 16 manifest/source forks. OrangeFox `FOX_` and `OF_` flags are not AERA build switches. Shared-source patches from Chiron are intentionally not copied wholesale: they include hardware-specific MSM8998/KGSL and legacy-key handling and require matching source baselines. Port shared behavior only when miatoll needs it and validate it independently.
