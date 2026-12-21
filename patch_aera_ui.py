#!/usr/bin/env python3
"""Patch AERA UI sources before the recovery build.

Two miatoll/target-independent fixes:

1. gpu_renderer.cpp: the LV_EVENT_RESOLUTION_CHANGED handler reshaped the
   LVGL texture from inside LVGL's own rotation update. That reallocates the
   texture while LVGL is still swapping its layer, which corrupted the display
   when rotating. Record the new size and reshape between frames (in
   Present) instead.

2. engine.cpp: the software DRM scanout draws straight into panel-sized
   buffers, so rotating LVGL writes landscape rows into a portrait stride and
   corrupts the screen. Only the GPU presenter can apply the rotation; keep
   the portrait layout (no crash) when the GPU renderer is unavailable.
"""

import sys

GPU = "AERA_16.0/bootable/recovery/aeraui/core/gpu_renderer.cpp"
ENGINE = "AERA_16.0/bootable/recovery/aeraui/core/engine.cpp"


def patch_gpu():
    s = open(GPU).read()
    start = s.index("void DisplayResolutionChanged(lv_event_t* event) {")
    end = s.index("\n}\n", start) + 3
    new_cb = """int32_t g_pending_width = 0;
int32_t g_pending_height = 0;

void DisplayResolutionChanged(lv_event_t* event) {
  auto* display = static_cast<lv_display_t*>(lv_event_get_target(event));
  if (display == nullptr) return;
  const int32_t width = lv_display_get_horizontal_resolution(display);
  const int32_t height = lv_display_get_vertical_resolution(display);
  if (width <= 0 || height <= 0) return;
  // Deferred: never reallocate the texture inside LVGL's rotation update.
  g_pending_width = width;
  g_pending_height = height;
}
"""
    s = s[:start] + new_cb + s[end:]

    old = ("bool GpuRenderer::Present(lv_display_t* display) {\n"
           "  if (!ready_ || display == nullptr)\n"
           "    return false;\n")
    if old not in s:
        sys.exit("Present prologue not found in " + GPU)
    extra = """
  if (g_pending_width > 0 && g_pending_height > 0 &&
      (g_pending_width != logical_width_ ||
       g_pending_height != logical_height_)) {
    auto* texture = static_cast<lv_opengles_texture_t*>(
        lv_display_get_driver_data(display));
    const int32_t want_w = g_pending_width;
    const int32_t want_h = g_pending_height;
    g_pending_width = 0;
    g_pending_height = 0;
    if (texture != nullptr &&
        lv_opengles_texture_reshape(texture, display, want_w, want_h) ==
            LV_RESULT_OK) {
      logical_width_ = want_w;
      logical_height_ = want_h;
      const GLuint id = lv_opengles_texture_get_texture_id(display);
      glBindTexture(GL_TEXTURE_2D, id);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      __android_log_print(ANDROID_LOG_INFO, kLogTag,
                          "reshaped LVGL texture to %dx%d (deferred)", want_w,
                          want_h);
    } else {
      __android_log_print(ANDROID_LOG_ERROR, kLogTag,
                          "deferred reshape to %dx%d failed", want_w, want_h);
    }
  }
"""
    open(GPU, "w").write(s.replace(old, old + extra, 1))
    print("patched", GPU)


def patch_engine():
    s = open(ENGINE).read()
    old = ("  void ApplyDisplayRotation(bool landscape) {\n"
           "    landscape_ = landscape;\n")
    new = ("  void ApplyDisplayRotation(bool landscape) {\n"
           "    if (landscape && direct_scanout_ && !gpu_accelerated_) {\n"
           "      __android_log_print(ANDROID_LOG_WARN, kLogTag,\n"
           '                          "rotation needs the GPU renderer; "\n'
           '                          "keeping the portrait layout");\n'
           "      landscape_ = false;\n"
           "      SyncAudioRotation();\n"
           "      return;\n"
           "    }\n"
           "    landscape_ = landscape;\n")
    if old not in s:
        sys.exit("ApplyDisplayRotation prologue not found in " + ENGINE)
    open(ENGINE, "w").write(s.replace(old, new, 1))
    print("patched", ENGINE)




def patch_gpu_candidates():
    """Try more EGL/GLES locations and print the outcome into recovery.log.

    /vendor is the normal home of the Adreno blobs, but GPU setup runs from
    the recovery process before every partition is guaranteed visible. The
    ramdisk /system/lib64 copy and the generic vendor loader cover those
    cases. printf() lands in recovery.log; the ALOG lines only go to kmsg.
    """
    s = open(GPU).read()
    if "#include <cstdio>" not in s:
        s = s.replace("#include <cstring>", "#include <cstdio>\n#include <cstring>", 1)
    open(GPU, "w").write(s)
    s = open(GPU).read()
    old = (
        '  egl_library_ = dlopen(kEglDriver, RTLD_NOW | RTLD_GLOBAL);\n'
        '  if (egl_library_ == nullptr) {\n'
        '    __android_log_print(ANDROID_LOG_WARN, kLogTag,\n'
        '                        "Adreno EGL unavailable: %s", dlerror());\n'
        '    return false;\n'
        '  }\n'
        '  gles_library_ = dlopen(kGlesDriver, RTLD_NOW | RTLD_GLOBAL);\n'
        '  if (gles_library_ == nullptr) {\n'
        '    __android_log_print(ANDROID_LOG_WARN, kLogTag,\n'
        '                        "Adreno GLES unavailable: %s", dlerror());\n'
        '    Shutdown();\n'
        '    return false;\n'
        '  }\n'
    )
    new = (
        '  static const char* kEglCandidates[] = {\n'
        '      kEglDriver,\n'
        '      "/system/lib64/egl/libEGL_adreno.so",\n'
        '      "/vendor/lib64/egl/libEGL.so",\n'
        '      "/system/lib64/egl/libEGL.so",\n'
        '  };\n'
        '  static const char* kGlesCandidates[] = {\n'
        '      kGlesDriver,\n'
        '      "/system/lib64/egl/libGLESv2_adreno.so",\n'
        '      "/vendor/lib64/egl/libGLESv2.so",\n'
        '      "/system/lib64/egl/libGLESv2.so",\n'
        '  };\n'
        '  for (const char* path : kEglCandidates) {\n'
        '    egl_library_ = dlopen(path, RTLD_NOW | RTLD_GLOBAL);\n'
        '    if (egl_library_ != nullptr) {\n'
        '      printf("AeraGpu: EGL loaded from %s\\n", path);\n'
        '      break;\n'
        '    }\n'
        '  }\n'
        '  if (egl_library_ == nullptr) {\n'
        '    printf("AeraGpu: no EGL driver found (%s)\\n", dlerror());\n'
        '    __android_log_print(ANDROID_LOG_WARN, kLogTag,\n'
        '                        "Adreno EGL unavailable: %s", dlerror());\n'
        '    return false;\n'
        '  }\n'
        '  for (const char* path : kGlesCandidates) {\n'
        '    gles_library_ = dlopen(path, RTLD_NOW | RTLD_GLOBAL);\n'
        '    if (gles_library_ != nullptr) {\n'
        '      printf("AeraGpu: GLES loaded from %s\\n", path);\n'
        '      break;\n'
        '    }\n'
        '  }\n'
        '  if (gles_library_ == nullptr) {\n'
        '    printf("AeraGpu: no GLES driver found (%s)\\n", dlerror());\n'
        '    __android_log_print(ANDROID_LOG_WARN, kLogTag,\n'
        '                        "Adreno GLES unavailable: %s", dlerror());\n'
        '    Shutdown();\n'
        '    return false;\n'
        '  }\n'
    )
    if old not in s:
        sys.exit("EGL/GLES dlopen block not found in " + GPU)
    open(GPU, "w").write(s.replace(old, new, 1))
    print("patched", GPU)

    s = open(ENGINE).read()
    old = ("    gpu_accelerated_ =\n"
           "        direct_scanout_ &&\n"
           "        gpu_renderer_.Initialize(physical_width_, physical_height_);\n"
           "    lv_draw_opengles_set_enabled(gpu_accelerated_);\n")
    if old not in s:
        sys.exit("gpu_accelerated_ block not found in " + ENGINE)
    new = old + (
        '    printf("AERA-UI: renderer=%s drm=%d gpu=%d physical=%dx%d'
        ' logical=%dx%d\\n",\n'
        '           gpu_accelerated_ ? "gpu" : (direct_scanout_ ? "software-drm"'
        ' : "minui"),\n'
        '           direct_scanout_, gpu_accelerated_, physical_width_,\n'
        '           physical_height_, width_, height_);\n'
    )
    open(ENGINE, "w").write(s.replace(old, new, 1))
    print("patched", ENGINE)



def patch_plugin_errors():
    """Name the actual user action when a package is damaged.

    A truncated/resumed download keeps the .aerap size but corrupts the inner
    deflate stream, so extraction fails before the hash check and the user
    only saw "Could not extract the plugin package." without a hint.
    """
    p = "AERA_16.0/bootable/recovery/aeraui/features/plugins/plugin_manager.cpp"
    s = open(p).read()
    pairs = [
        ('progress.error = "Could not extract the plugin package.";',
         'progress.error = "The plugin package is damaged; download it again.";'),
        ('progress.error = "Plugin payload integrity check failed.";',
         'progress.error = "Plugin payload integrity check failed (the package is damaged; download it again).";'),
        ('error = "The selected .aerap file is not a valid package.";',
         'error = "The selected .aerap file is damaged (bad archive); download it again.";'),
    ]
    for old, new in pairs:
        if old not in s:
            sys.exit("pattern not found in " + p + ": " + old)
        s = s.replace(old, new, 1)
    open(p, "w").write(s)
    print("patched", p)

patch_gpu()
patch_engine()
patch_gpu_candidates()
patch_plugin_errors()
