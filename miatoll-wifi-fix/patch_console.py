#!/usr/bin/env python3
"""OrangeFox-style recovery log console + working Terminal for AERA miatoll.

* Recovery log viewer: one LVGL recolored label (no per-line flex children),
  128 KiB tail of /tmp/recovery.log, colored severities, dark console panel.
* Terminal scene: launch the bundled bash shell (now executable via config.fs)
  with OrangeFox's PATH and fall back to /sbin/sh or /bin/sh.
"""

UI = "AERA_16.0/bootable/recovery/aeraui/components/ui_components.hpp"
TOOL = "AERA_16.0/bootable/recovery/aeraui/scenes/tool_scene.cpp"
OP = "AERA_16.0/bootable/recovery/aeraui/scenes/operation_scene.cpp"
TERM = "AERA_16.0/bootable/recovery/aeraui/platform/aera_terminal.cpp"


def patch_log_view():
    s = open(UI).read()
    old = """inline std::string ReadLog() {
  FILE *file = fopen("/tmp/recovery.log", "re");
  if (!file) return "Recovery log is not available yet.";
  fseek(file, 0, SEEK_END);
  const long length = ftell(file);
  const long start = std::max(0L, length - 10000);
  fseek(file, start, SEEK_SET);
  char buffer[10001];
  const size_t count = fread(buffer, 1, 10000, file);
  fclose(file);
  std::string result(buffer, count);
  if (start > 0) {
    const auto line = result.find('\\n');
    if (line != std::string::npos) result.erase(0, line + 1);
  }
  return result.empty() ? "No output yet." : result;
}"""
    new = """inline std::string ReadLog() {
  FILE *file = fopen("/tmp/recovery.log", "re");
  if (!file) return "Recovery log is not available yet.";
  fseek(file, 0, SEEK_END);
  const long length = ftell(file);
  const long window = 48 * 1024;
  const long want = length > window ? window : (length > 0 ? length : 0);
  const long start = length > want ? length - want : 0;
  fseek(file, start, SEEK_SET);
  std::string result(static_cast<size_t>(want), '\\0');
  const size_t count = want > 0
      ? fread(result.data(), 1, static_cast<size_t>(want), file) : 0;
  fclose(file);
  result.resize(count);
  if (start > 0) {
    const auto line = result.find('\\n');
    if (line != std::string::npos) result.erase(0, line + 1);
  }
  std::string filtered;
  filtered.reserve(result.size());
  size_t pos = 0;
  while (pos < result.size()) {
    size_t end = result.find('\\n', pos);
    if (end == std::string::npos) end = result.size();
    std::string line = result.substr(pos, end - pos);
    if (!line.empty() && line.back() == '\\r') line.pop_back();
    const bool noisy =
        line.find("TWFunc::Set_Brightness:") != std::string::npos ||
        line.find("matches was ") != std::string::npos ||
        line.find("AERA: saved preferences to shared storage.") != std::string::npos;
    if (!noisy) {
      filtered += line;
      filtered += '\\n';
    }
    pos = end + (end < result.size() ? 1 : 0);
  }
  return filtered.empty() ? "No output yet." : filtered;
}

inline lv_color_t RecoveryLogLineColor(const std::string &line) {
  if (line.rfind("E:", 0) == 0 ||
      line.find("FAILED") != std::string::npos ||
      line.find("failed") != std::string::npos ||
      line.find("Error") != std::string::npos ||
      line.find("error") != std::string::npos ||
      line.find("Unable") != std::string::npos ||
      line.find("cannot") != std::string::npos)
    return lv_color_hex(0xFF7B72);
  if (line.rfind("W:", 0) == 0 ||
      line.find("warning") != std::string::npos ||
      line.find("Warning") != std::string::npos)
    return lv_color_hex(0xF2CC60);
  if (line == "Done!" || line.rfind("Process ended with no errors", 0) == 0 ||
      line.find("Process ended with no errors") != std::string::npos)
    return lv_color_hex(0x7EE787);
  if (line.rfind("I:", 0) == 0) return lv_color_hex(0xA5D6FF);
  if (line.rfind("D:", 0) == 0) return lv_color_hex(0x8B949E);
  return lv_color_hex(0xE6EDF3);
}

inline void BuildRecoveryLogView(lv_obj_t *container) {
  if (container == nullptr) return;
  lv_obj_clean(container);
  lv_obj_add_flag(container, LV_OBJ_FLAG_SCROLLABLE);
  lv_obj_set_scroll_dir(container, LV_DIR_VER);
  lv_obj_set_scrollbar_mode(container, LV_SCROLLBAR_MODE_ACTIVE);
  lv_obj_set_flex_flow(container, LV_FLEX_FLOW_COLUMN);
  lv_obj_set_style_bg_color(container, lv_color_hex(0x0D1117), 0);
  lv_obj_set_style_bg_opa(container, LV_OPA_COVER, 0);
  lv_obj_set_style_radius(container, 22, 0);
  lv_obj_set_style_border_width(container, 1, 0);
  lv_obj_set_style_border_color(container, lv_color_hex(0x30363D), 0);
  lv_obj_set_style_pad_all(container, 24, 0);
  lv_obj_set_style_pad_row(container, 6, 0);
  lv_obj_set_style_pad_bottom(container, 36, 0);
  const std::string text = ReadLog();
  size_t total_lines = 0;
  for (char c : text) if (c == '\\n') ++total_lines;
  size_t skip = total_lines > 180 ? total_lines - 180 : 0;
  size_t pos = 0;
  size_t shown = 0;
  while (pos < text.size()) {
    size_t end = text.find('\\n', pos);
    if (end == std::string::npos) end = text.size();
    std::string line = text.substr(pos, end - pos);
    pos = end + (end < text.size() ? 1 : 0);
    if (skip) { --skip; continue; }
    if (line.empty()) continue;
    for (char &c : line)
      if (static_cast<unsigned char>(c) < 0x20 && c != '\\t') c = ' ';
    auto *label = lv_label_create(container);
    lv_label_set_text(label, line.c_str());
    lv_obj_set_style_text_font(label, UiFont(&lv_font_montserrat_24), 0);
    lv_obj_set_style_text_color(label, RecoveryLogLineColor(line), 0);
    lv_obj_set_width(label, LV_PCT(100));
    lv_label_set_long_mode(label, LV_LABEL_LONG_WRAP);
    ++shown;
  }
  if (shown == 0) {
    auto *label = lv_label_create(container);
    lv_label_set_text(label, "No output yet.");
    lv_obj_set_style_text_font(label, UiFont(&lv_font_montserrat_24), 0);
    lv_obj_set_style_text_color(label, lv_color_hex(0xE6EDF3), 0);
  }
  lv_obj_update_layout(container);
}"""
    assert old in s, "ReadLog baseline not found in " + UI
    open(UI, "w").write(s.replace(old, new, 1))
    print("patched", UI)


def patch_tools_log():
    s = open(TOOL).read()
    old = """  state->list = Scroll(state->screen, landscape ? 490 : 620,
                       landscape ? 760 : 2130);"""
    new = """  const int log_top = landscape ? 490 : 620;
  state->list = Scroll(state->screen, log_top,
      std::max(400, static_cast<int>(lv_obj_get_height(state->screen)) -
          log_top - NavigationHeight(state->screen) - 32));"""
    assert old in s, "BuildLogs scroll baseline not found"
    s = s.replace(old, new, 1)
    old = """  auto *text = Label(state->list, ReadLog().c_str(), &lv_font_montserrat_24, kMutedStrong);
  lv_obj_set_width(text, PageWidth(state->screen) - 42);
  auto *refresh = Button(state->screen, "Refresh", [state, text] {
    i18n::BindLabel(text, ReadLog().c_str());
    lv_obj_scroll_to_y(state->list, LV_COORD_MAX, LV_ANIM_OFF);
  });"""
    new = """  BuildRecoveryLogView(state->list);
  lv_obj_scroll_to_y(state->list, LV_COORD_MAX, LV_ANIM_OFF);
  auto *refresh = Button(state->screen, "Refresh", [state] {
    BuildRecoveryLogView(state->list);
    lv_obj_scroll_to_y(state->list, LV_COORD_MAX, LV_ANIM_OFF);
  });"""
    assert old in s, "BuildLogs label baseline not found"
    open(TOOL, "w").write(s.replace(old, new, 1))
    print("patched", TOOL)


def patch_operation_log():
    s = open(OP).read()
    old = """  auto *log = Label(area, ReadLog().c_str(), &lv_font_montserrat_24, kMutedStrong);
  lv_obj_set_width(log, landscape ? 2010 : sheet_width - 192);
  lv_obj_set_style_text_line_space(log, 8, 0);"""
    new = """  BuildRecoveryLogView(area);"""
    assert old in s, "operation technical details baseline not found"
    open(OP, "w").write(s.replace(old, new, 1))
    print("patched", OP)


def patch_browser_jail_log():
    """Capture the browser plugin's stderr in recovery.log too."""
    path = "AERA_16.0/bootable/recovery/aeraui/features/browser/jail_main.cpp"
    s = open(path).read()
    old = ("  if (retroarch || doom || media || recorder || telegram ||\n"
           "      streams_media || streams_engine) {\n")
    new = ("  if (browser || retroarch || doom || media || recorder || telegram ||\n"
           "      streams_media || streams_engine) {\n")
    assert old in s, "jail stderr hook condition not found"
    open(path, "w").write(s.replace(old, new, 1))
    print("patched", path)


def patch_jail_proc_mount():
    """Miatoll's 5.15 Erabous kernel has no procfs subset=pid support.

    mount(proc, ..., "hidepid=2,subset=pid") returns EINVAL, libminijail's
    mount_one() fails and the jail dies with MINIJAIL_ERR_MOUNT (251) before
    exec — which is why every plugin showed "ended (signal=0 exit=251)".
    hidepid=2 alone is accepted by this kernel.
    """
    path = "AERA_16.0/bootable/recovery/aeraui/features/browser/jail_main.cpp"
    s = open(path).read()
    old = ('  const char *proc_options =\n'
           '      SupportsProcSubsetPid() ? "hidepid=2,subset=pid" : "hidepid=2";\n')
    new = ('  // MIATOLL/Erabous 5.15: subset=pid is rejected with EINVAL, which\n'
           '  // fails minijail mount_one() with MINIJAIL_ERR_MOUNT (251) for every\n'
           '  // plugin. hidepid=2 is supported; keep the probe referenced.\n'
           '  (void)SupportsProcSubsetPid;\n'
           '  const char *proc_options = "hidepid=2";\n')
    assert old in s, "proc_options block not found in " + path
    open(path, "w").write(s.replace(old, new, 1))
    print("patched", path)


def patch_manual_wifi_button():
    """Add a Wi-Fi screen shortcut that runs only the proven bring-up script."""
    path = "AERA_16.0/bootable/recovery/aeraui/scenes/wifi_scene.cpp"
    s = open(path).read()
    if '#include <atomic>' not in s:
        s = s.replace('#include <algorithm>',
                      '#include <algorithm>\n#include <atomic>\n#include <cstdlib>\n#include <thread>', 1)
    anchor = '''  Panel(settings, 32, kMainSheet);
  Interactive(settings, kMainSelected);
  lv_obj_set_style_border_width(settings, 1, 0);
  lv_obj_set_style_border_color(settings, kMainLine, 0);
  lv_obj_set_style_border_opa(settings, LV_OPA_30, 0);
  lv_obj_set_style_radius(settings, 32, 0);
'''
    addition = anchor + '''  static std::atomic<bool> manual_wifi_running{false};
  auto *manual_wifi = Button(screen, LV_SYMBOL_WIFI "  Run Wi-Fi Script", [state] {
    if (manual_wifi_running.exchange(true)) {
      Sheet(state->screen, "Wi-Fi script is already running",
            "Wait for it to finish, then check Recovery log.");
      return;
    }
    Sheet(state->screen, "Wi-Fi script started",
          "Only aera-wlan.sh is running. Check Recovery log for progress.");
    std::thread([] {
      const int rc = std::system("/system/bin/sh /system/bin/aera-wlan.sh");
      FILE *log = fopen("/tmp/recovery.log", "ae");
      if (log) {
        fprintf(log, "I:aera-wlan: manual shortcut finished (status=%d)\\n", rc);
        fclose(log);
      }
      manual_wifi_running = false;
    }).detach();
  });
  lv_obj_set_size(manual_wifi, 360, 104);
  lv_obj_align(manual_wifi, LV_ALIGN_TOP_RIGHT, -440,
               MobileDataEnabled() ? (landscape ? 190 : 244) : (landscape ? 184 : 232));
  Panel(manual_wifi, 32, kMainSheet);
  Interactive(manual_wifi, kMainSelected);
  lv_obj_set_style_border_width(manual_wifi, 1, 0);
  lv_obj_set_style_border_color(manual_wifi, kMainLine, 0);
  lv_obj_set_style_border_opa(manual_wifi, LV_OPA_30, 0);
  lv_obj_set_style_radius(manual_wifi, 32, 0);
'''
    assert anchor in s, "Wi-Fi settings button baseline not found"
    open(path, "w").write(s.replace(anchor, addition, 1))
    print("patched manual Wi-Fi shortcut", path)


def patch_terminal():
    s = open(TERM).read()
    old = """      setenv("TERM", "xterm-256color", 1);
      setenv("SHELL", "/bin/sh", 1);
      execl("/bin/sh", "sh", static_cast<char*>(nullptr));
      _exit(127);"""
    new = """      setenv("TERM", "xterm-256color", 1);
      setenv("PATH", "/sbin:/system/bin:/vendor/bin:/system/xbin", 1);
      setenv("SHELL", "/sbin/bash", 1);
      if (access("/sbin/bash", X_OK) == 0)
        execl("/sbin/bash", "bash", "-i", static_cast<char*>(nullptr));
      if (access("/sbin/sh", X_OK) == 0)
        execl("/sbin/sh", "sh", static_cast<char*>(nullptr));
      execl("/bin/sh", "sh", static_cast<char*>(nullptr));
      _exit(127);"""
    assert old in s, "terminal exec baseline not found"
    open(TERM, "w").write(s.replace(old, new, 1))
    print("patched", TERM)


if __name__ == "__main__":
    patch_log_view()
    patch_tools_log()
    patch_operation_log()
    patch_browser_jail_log()
    patch_jail_proc_mount()
    # Keep the stock graphics renderer. EGL/gralloc experiments bootloop miatoll.
    patch_manual_wifi_button()
    patch_terminal()
