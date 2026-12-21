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


patch_gpu()
patch_engine()
