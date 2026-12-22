/*
 * Copyright (C) 2026 AERA Recovery Project contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Speaker-only ALSA audio bridge for Xiaomi miatoll (atoll / kona, TAS2562)
 * in recovery. Implements the AERA abstract-socket audio protocol using
 * bionic's <sound/asound.h> UAPI ioctls without tinyalsa. Audio is routed
 * only to the TERT_MI2S_RX / TAS2562 speaker path.
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#include <sound/asound.h>

static const uid_t kBrowserUid = 99090;
static const uid_t kMediaUid = 99092;
static const uid_t kDoomUid = 99094;
static const uint32_t kMagic = 0x41525041U;
static const uint32_t kRate = 48000U;
static const uint32_t kChannels = 2U;
static const uint32_t kBits = 16U;
static const char kSocketName[] = "aera-browser-audio-v1";
static const char kVolumePath[] = "/tmp/aera-audio-volume";
static const char kLogPath[] = "/tmp/recovery.log";
/* Written once ADSP proves unusable in recovery: it boots, raises
 * "rcinit:0x138" and is restarted at SYSTEM level forever, so one
 * attempt per session is all we ever make. */
static const char kAdspDisabledPath[] = "/tmp/.aera-adsp-unavailable";

static volatile sig_atomic_t g_stop = 0;
static int g_adsp_fd = -1;

static void HandleStop(int sig) {
  (void)sig;
  g_stop = 1;
}

static void LogMsg(const char* level, const char* fmt, ...) {
  char message[512];
  va_list args;
  va_start(args, fmt);
  vsnprintf(message, sizeof(message), fmt, args);
  va_end(args);

  char line[640];
  int length = snprintf(line, sizeof(line), "%s:aera-audio: %s\n", level, message);
  if (length <= 0) return;
  if ((size_t)length >= sizeof(line)) length = (int)sizeof(line) - 1;

  int fd = open(kLogPath, O_WRONLY | O_APPEND | O_CLOEXEC);
  if (fd < 0) return;
  ssize_t ignored = write(fd, line, (size_t)length);
  (void)ignored;
  close(fd);
}

static bool WriteText(const char* path, const char* text) {
  int fd = open(path, O_WRONLY | O_CLOEXEC);
  if (fd < 0) return false;
  size_t length = strlen(text);
  ssize_t written = write(fd, text, length);
  close(fd);
  return written == (ssize_t)length;
}

static bool ReadText(const char* path, char* buffer, size_t size) {
  if (size == 0) return false;
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  if (fd < 0) return false;
  ssize_t count = read(fd, buffer, size - 1);
  close(fd);
  if (count <= 0) return false;
  buffer[count] = '\0';
  return true;
}

static bool AdspIsOnline(void) {
  for (int i = 0; i < 16; ++i) {
    char dir[128];
    snprintf(dir, sizeof(dir), "/sys/bus/msm_subsys/devices/subsys%d", i);
    if (access(dir, F_OK) != 0) continue;

    char path[160];
    char name[32];
    snprintf(path, sizeof(path), "%s/name", dir);
    if (!ReadText(path, name, sizeof(name))) continue;
    if (strncmp(name, "adsp", 4) != 0) continue;

    snprintf(path, sizeof(path), "%s/state", dir);
    char state[32];
    if (ReadText(path, state, sizeof(state))) {
      return strncmp(state, "ONLINE", 6) == 0;
    }
  }
  return false;
}

static void EnsureFirmwareAvailable(void) {
  if (access("/vendor/firmware_mnt/image/adsp.mdt", R_OK) == 0) {
    WriteText("/sys/module/firmware_class/parameters/path",
              "/vendor/firmware_mnt/image");
    return;
  }

  mkdir("/vendor/firmware_mnt", 0755);
  if (mount("/dev/block/bootdevice/by-name/modem", "/vendor/firmware_mnt",
            "vfat", MS_RDONLY,
            "ro,shortname=lower,uid=1000,gid=1000,dmask=0022,fmask=0133") == 0) {
    LogMsg("I", "mounted modem firmware for ADSP");
  }
  if (access("/vendor/firmware_mnt/image/adsp.mdt", R_OK) == 0) {
    WriteText("/sys/module/firmware_class/parameters/path",
              "/vendor/firmware_mnt/image");
  } else {
    LogMsg("E", "ADSP firmware not found at /vendor/firmware_mnt/image");
  }
}

/* Booting ADSP costs power and, on this platform, the firmware can crash
 * (rcinit:0x138) and then be restarted at SYSTEM level every ~25s for the
 * rest of the session. Recovery only needs it while something is actually
 * playing, so bring it up on demand and remember a failure for the session.
 * Returns false when audio should be dropped instead of booting it again. */
static bool EnsureAdsp(void) {
  if (access(kAdspDisabledPath, F_OK) == 0) return false;
  if (AdspIsOnline()) return true;

  EnsureFirmwareAvailable();

  /* Opening the PIL device boots ADSP and keeps it powered while held. */
  if (g_adsp_fd < 0) g_adsp_fd = open("/dev/subsys_adsp", O_RDONLY | O_CLOEXEC);
  if (g_adsp_fd < 0) {
    WriteText("/sys/kernel/boot_adsp/boot", "1");
  }

  for (int i = 0; i < 50; ++i) {
    if (AdspIsOnline()) {
      LogMsg("I", "ADSP online (on demand)");
      return true;
    }
    struct timespec delay = {.tv_sec = 0, .tv_nsec = 100000000L};
    nanosleep(&delay, NULL);
  }
  LogMsg("E", "ADSP did not reach ONLINE; recovery audio disabled");
  WriteText(kAdspDisabledPath, "1");
  return false;
}

static void MaskSetBit(struct snd_mask* mask, unsigned int bit) {
  if (bit < SNDRV_MASK_MAX) {
    mask->bits[bit / 32U] |= (1U << (bit % 32U));
  }
}

static void HwParamInit(struct snd_pcm_hw_params* p) {
  memset(p, 0, sizeof(*p));
  p->rmask = ~0U;
  for (size_t i = 0; i < sizeof(p->masks) / sizeof(p->masks[0]); ++i) {
    memset(p->masks[i].bits, 0xff, sizeof(p->masks[i].bits));
  }
  for (size_t i = 0; i < sizeof(p->intervals) / sizeof(p->intervals[0]); ++i) {
    p->intervals[i].min = 0U;
    p->intervals[i].max = ~0U;
    p->intervals[i].openmin = 0;
    p->intervals[i].openmax = 0;
    p->intervals[i].integer = 0;
    p->intervals[i].empty = 0;
  }
}

static void HwParamSetMask(struct snd_pcm_hw_params* p, int param, unsigned int val) {
  struct snd_mask* m = &p->masks[param - SNDRV_PCM_HW_PARAM_FIRST_MASK];
  memset(m->bits, 0, sizeof(m->bits));
  MaskSetBit(m, val);
}

static void HwParamSetVal(struct snd_pcm_hw_params* p, int param, unsigned int val) {
  struct snd_interval* iv = &p->intervals[param - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  iv->min = val;
  iv->max = val;
  iv->openmin = 0;
  iv->openmax = 0;
  iv->integer = 1;
  iv->empty = 0;
}

static void HwParamSetMin(struct snd_pcm_hw_params* p, int param, unsigned int min_val) {
  struct snd_interval* iv = &p->intervals[param - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  if (iv->min < min_val) iv->min = min_val;
}

static unsigned int HwParamGetVal(const struct snd_pcm_hw_params* p, int param) {
  const struct snd_interval* iv = &p->intervals[param - SNDRV_PCM_HW_PARAM_FIRST_INTERVAL];
  return iv->min;
}

static int g_ctl = -1;
static struct snd_ctl_elem_id* g_ids = NULL;
static unsigned int g_id_count = 0;
static unsigned int g_id_used = 0;

static void CloseMixer(void) {
  free(g_ids);
  g_ids = NULL;
  g_id_count = 0;
  g_id_used = 0;
  if (g_ctl >= 0) {
    close(g_ctl);
    g_ctl = -1;
  }
}

static bool LoadMixerIds(void) {
  if (g_ctl >= 0 && g_ids != NULL) return true;
  CloseMixer();

  g_ctl = open("/dev/snd/controlC0", O_RDWR | O_CLOEXEC);
  if (g_ctl < 0) {
    LogMsg("E", "cannot open /dev/snd/controlC0: %s", strerror(errno));
    return false;
  }

  struct snd_ctl_elem_list list;
  memset(&list, 0, sizeof(list));
  if (ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0 || list.count == 0 ||
      list.count > 16384) {
    LogMsg("E", "cannot list mixer controls");
    CloseMixer();
    return false;
  }

  g_ids = calloc(list.count, sizeof(*g_ids));
  if (!g_ids) {
    CloseMixer();
    return false;
  }

  list.offset = 0;
  list.space = list.count;
  list.pids = g_ids;
  if (ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_LIST, &list) < 0) {
    LogMsg("E", "cannot read mixer control list");
    CloseMixer();
    return false;
  }
  g_id_count = list.count;
  g_id_used = list.used;
  return true;
}

/* The ADSP PIL state goes ONLINE before APR/GLINK connects and the ASoC
 * machine driver finishes registering card 0 (WCD937x SWR + TAS2562 I2C).
 * The old code opened controlC0 immediately and always hit ENOENT, so retry
 * for a while after booting ADSP, with a dmesg dump if the card never shows. */
static bool WaitForMixer(int timeout_ms) {
  int waited = 0;
  while (waited < timeout_ms) {
    if (access("/dev/snd/controlC0", R_OK | W_OK) == 0 &&
        LoadMixerIds()) {
      if (waited > 0) LogMsg("I", "sound card ready after %dms", waited);
      return true;
    }
    usleep(200000);
    waited += 200;
  }
  LogMsg("E", "sound card /dev/snd/controlC0 not ready after %dms", timeout_ms);
  LogMsg("E", "dev/snd: controlC0=%d pcmC0D0p=%d pcmC0D1p=%d",
         access("/dev/snd/controlC0", F_OK) == 0,
         access("/dev/snd/pcmC0D0p", F_OK) == 0,
         access("/dev/snd/pcmC0D1p", F_OK) == 0);
  char cards[512] = {0};
  if (ReadText("/proc/asound/cards", cards, sizeof(cards))) {
    char* newline = strchr(cards, '\n');
    if (newline) *newline = '\0';
    LogMsg("E", "asound cards: %s", cards);
  } else {
    LogMsg("E", "/proc/asound/cards unavailable");
  }
  system("dmesg | grep -iE 'audio|asoc|snd_|q6|apr|bolero|wcd937|tas25|lpass|swr_|adsp' | tail -120 >> /tmp/recovery.log 2>&1");
  system("logcat -d -t 300 2>/dev/null | grep -iE 'audio|asoc|q6|apr|bolero|wcd937|tas25|adsp|snd' | tail -80 >> /tmp/recovery.log 2>&1");
  return false;
}

static const struct snd_ctl_elem_id* FindMixerControl(const char* name) {
  if (!LoadMixerIds()) return NULL;
  for (unsigned int i = 0; i < g_id_used; ++i) {
    if (strncmp((const char*)g_ids[i].name, name,
                sizeof(g_ids[i].name)) == 0) {
      return &g_ids[i];
    }
  }
  return NULL;
}

static bool ReadControlInfo(const struct snd_ctl_elem_id* id,
                            struct snd_ctl_elem_info* info) {
  memset(info, 0, sizeof(*info));
  info->id = *id;
  return ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_INFO, info) == 0;
}

static bool SetControlBool(const char* name, long value, bool report_missing) {
  const struct snd_ctl_elem_id* id = FindMixerControl(name);
  if (!id) {
    if (report_missing) LogMsg("E", "mixer control missing: %s", name);
    return false;
  }

  struct snd_ctl_elem_info info;
  if (!ReadControlInfo(id, &info)) return false;
  if (!(info.access & SNDRV_CTL_ELEM_ACCESS_WRITE)) {
    if (report_missing) LogMsg("E", "mixer control not writable: %s", name);
    return false;
  }
  if (info.type != SNDRV_CTL_ELEM_TYPE_BOOLEAN &&
      info.type != SNDRV_CTL_ELEM_TYPE_INTEGER) {
    return false;
  }

  struct snd_ctl_elem_value val;
  memset(&val, 0, sizeof(val));
  val.id = *id;
  if (ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_READ, &val) < 0) return false;

  unsigned int count = info.count > 0 ? info.count : 1;
  if (count > 128) count = 128;
  long clamped = value;
  if (info.type == SNDRV_CTL_ELEM_TYPE_INTEGER) {
    if (clamped < info.value.integer.min) clamped = info.value.integer.min;
    if (clamped > info.value.integer.max) clamped = info.value.integer.max;
  } else if (clamped) {
    clamped = 1;
  }
  for (unsigned int i = 0; i < count; ++i) {
    val.value.integer.value[i] = clamped;
  }
  if (ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_WRITE, &val) < 0) {
    if (report_missing) LogMsg("E", "mixer write failed: %s (%s)", name, strerror(errno));
    return false;
  }
  return true;
}

static bool SetControlEnum(const char* name, const char* item_name,
                           bool report_missing) {
  const struct snd_ctl_elem_id* id = FindMixerControl(name);
  if (!id) {
    if (report_missing) LogMsg("E", "mixer control missing: %s", name);
    return false;
  }

  struct snd_ctl_elem_info info;
  if (!ReadControlInfo(id, &info)) return false;
  if (!(info.access & SNDRV_CTL_ELEM_ACCESS_WRITE) ||
      info.type != SNDRV_CTL_ELEM_TYPE_ENUMERATED) {
    if (report_missing) LogMsg("E", "mixer control not enum: %s", name);
    return false;
  }

  int found = -1;
  unsigned int items = info.value.enumerated.items;
  if (items > 64) items = 64;
  for (unsigned int i = 0; i < items; ++i) {
    /* ReadControlInfo() memsets the whole struct, which used to wipe the
     * item index set below, so every iteration re-read item 0. Only enums
     * whose wanted value happened to be item 0 (Format=S16_LE, Channels=One)
     * worked; SampleRate stayed KHZ_8 and the TAS2562 switches stayed Off,
     * which is why playback then timed out on every PCM write. */
    struct snd_ctl_elem_info query;
    memset(&query, 0, sizeof(query));
    query.id = *id;
    query.value.enumerated.item = i;
    if (ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_INFO, &query) < 0) break;
    if (strncmp(query.value.enumerated.name, item_name,
                sizeof(query.value.enumerated.name)) == 0) {
      found = (int)i;
      break;
    }
  }
  if (found < 0) {
    if (report_missing) LogMsg("E", "enum item %s not found in %s", item_name, name);
    return false;
  }

  struct snd_ctl_elem_value val;
  memset(&val, 0, sizeof(val));
  val.id = *id;
  val.value.enumerated.item[0] = (unsigned int)found;
  if (ioctl(g_ctl, SNDRV_CTL_IOCTL_ELEM_WRITE, &val) < 0) {
    if (report_missing) LogMsg("E", "mixer write failed: %s (%s)", name, strerror(errno));
    return false;
  }
  return true;
}

static void EnableSpeakerPath(void) {
  SetControlBool("TERT_MI2S_RX Audio Mixer MultiMedia1", 1, true);
  /* DAI link enable: Android turns this on for playback and off at idle. */
  SetControlBool("TERT_MI2S_RX_DL_HL Switch", 1, true);
  SetControlEnum("TERT_MI2S_RX Format", "S16_LE", true);
  SetControlEnum("TERT_MI2S_RX Channels", "One", true);
  SetControlEnum("TERT_MI2S_RX SampleRate", "KHZ_48", true);

  /* Mirror the values read back from this exact card on Android (where the
   * speaker works): the TAS2562 algorithm is DISABLED with profile NONE -
   * recovery has no calibration data, and enabling MUSIC/ENABLE made the
   * mixer write stall. IVSENSE on, left speaker on, then unmute. */
  SetControlEnum("TAS25XX_ALGO_PROFILE", "NONE", false);
  SetControlEnum("TAS25XX_SMARTPA_ENABLE", "DISABLE", false);
  SetControlEnum("TAS2562 IVSENSE ENABLE", "On", true);
  SetControlEnum("TAS2562 Left Speaker Switch", "On", true);
  SetControlEnum("TAS2562 Right Speaker Switch", "Off", false);
  SetControlBool("SmartPA System Mute", 0, true);
  SetControlBool("SmartPA Mute", 0, true);
  LogMsg("I", "speaker path configured (TERT_MI2S_RX + TAS2562)");
}

static void DisableSpeakerPath(void) {
  SetControlBool("SmartPA Mute", 1, false);
  SetControlBool("TERT_MI2S_RX_DL_HL Switch", 0, false);
  SetControlBool("TERT_MI2S_RX Audio Mixer MultiMedia1", 0, false);
}

static int OpenAlsaPlayback(unsigned int* out_period_frames) {
  for (int dev = 0; dev < 16; ++dev) {
    char path[32];
    snprintf(path, sizeof(path), "/dev/snd/pcmC0D%dp", dev);
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0) continue;

    struct snd_pcm_hw_params hw;
    HwParamInit(&hw);
    HwParamSetMask(&hw, SNDRV_PCM_HW_PARAM_ACCESS, SNDRV_PCM_ACCESS_RW_INTERLEAVED);
    HwParamSetMask(&hw, SNDRV_PCM_HW_PARAM_FORMAT, SNDRV_PCM_FORMAT_S16_LE);
    HwParamSetMask(&hw, SNDRV_PCM_HW_PARAM_SUBFORMAT, 0);
    HwParamSetVal(&hw, SNDRV_PCM_HW_PARAM_CHANNELS, kChannels);
    HwParamSetVal(&hw, SNDRV_PCM_HW_PARAM_RATE, kRate);
    HwParamSetMin(&hw, SNDRV_PCM_HW_PARAM_PERIOD_SIZE, 480);
    HwParamSetMin(&hw, SNDRV_PCM_HW_PARAM_PERIODS, 2);

    if (ioctl(fd, SNDRV_PCM_IOCTL_HW_PARAMS, &hw) < 0) {
      close(fd);
      continue;
    }

    unsigned int period_size = HwParamGetVal(&hw, SNDRV_PCM_HW_PARAM_PERIOD_SIZE);
    unsigned int buffer_size = HwParamGetVal(&hw, SNDRV_PCM_HW_PARAM_BUFFER_SIZE);
    if (period_size == 0) period_size = 960;
    if (buffer_size < period_size * 2U) buffer_size = period_size * 2U;

    struct snd_pcm_sw_params sw;
    memset(&sw, 0, sizeof(sw));
    sw.tstamp_mode = SNDRV_PCM_TSTAMP_NONE;
    sw.period_step = 1;
    sw.avail_min = period_size;
    sw.xfer_align = 1;
    sw.start_threshold = period_size;
    sw.stop_threshold = buffer_size;
    sw.silence_threshold = 0;
    sw.silence_size = 0;
    sw.boundary = buffer_size;

    if (ioctl(fd, SNDRV_PCM_IOCTL_SW_PARAMS, &sw) < 0 ||
        ioctl(fd, SNDRV_PCM_IOCTL_PREPARE) < 0) {
      close(fd);
      continue;
    }

    LogMsg("I", "using %s (period %u frames)", path, period_size);
    *out_period_frames = period_size;
    return fd;
  }
  return -1;
}

static int ReadAll(int fd, void* output, size_t size) {
  uint8_t* cursor = (uint8_t*)output;
  while (size && !g_stop) {
    const ssize_t count = read(fd, cursor, size);
    if (count > 0) {
      cursor += count;
      size -= (size_t)count;
      continue;
    }
    if (count < 0 && errno == EINTR) continue;
    return 0;
  }
  return size == 0;
}

static int ReadVolumePercent(void) {
  int fd = open(kVolumePath, O_RDONLY | O_CLOEXEC);
  if (fd < 0) return 30;
  char buf[16];
  ssize_t n = read(fd, buf, sizeof(buf) - 1);
  close(fd);
  if (n <= 0) return 30;
  buf[n] = '\0';
  long v = strtol(buf, NULL, 10);
  if (v < 0) v = 0;
  if (v > 100) v = 100;
  return (int)v;
}

static void ScaleS16Le(int16_t* samples, size_t count, int volume_pct) {
  if (volume_pct >= 100) return;
  if (volume_pct <= 0) {
    memset(samples, 0, count * sizeof(int16_t));
    return;
  }
  for (size_t i = 0; i < count; ++i) {
    int32_t s = (int32_t)samples[i] * volume_pct / 100;
    samples[i] = (int16_t)s;
  }
}

static bool WritePcmFrames(int pcm_fd, const uint8_t* bytes, size_t frame_count) {
  const size_t frame_bytes = kChannels * (kBits / 8U);
  size_t remaining = frame_count;
  const uint8_t* cursor = bytes;

  while (remaining > 0 && !g_stop) {
    struct snd_xferi xfer;
    memset(&xfer, 0, sizeof(xfer));
    xfer.buf = (void*)cursor;
    xfer.frames = (snd_pcm_uframes_t)remaining;
    if (ioctl(pcm_fd, SNDRV_PCM_IOCTL_WRITEI_FRAMES, &xfer) < 0) {
      if (errno == EINTR) continue;
      if (errno == EPIPE || errno == ESTRPIPE) {
        if (ioctl(pcm_fd, SNDRV_PCM_IOCTL_PREPARE) == 0) continue;
      }
      LogMsg("E", "PCM write failed: %s", strerror(errno));
      return false;
    }
    if (xfer.result <= 0) return false;
    cursor += (size_t)xfer.result * frame_bytes;
    remaining -= (size_t)xfer.result;
  }
  return true;
}

static void HandleClient(int client) {
  struct ucred credentials;
  memset(&credentials, 0, sizeof(credentials));
  socklen_t credentials_size = sizeof(credentials);
  if (getsockopt(client, SOL_SOCKET, SO_PEERCRED, &credentials,
                 &credentials_size) != 0 ||
      credentials_size != sizeof(credentials) ||
      (credentials.uid != kBrowserUid && credentials.uid != kMediaUid &&
       credentials.uid != kDoomUid && credentials.uid != 0)) {
    return;
  }

  uint32_t hello[4] = {0};
  if (!ReadAll(client, hello, sizeof(hello)) || hello[0] != kMagic ||
      hello[1] != kRate || hello[2] != kChannels || hello[3] != kBits) {
    return;
  }

  if (!EnsureAdsp()) {
    LogMsg("E", "dropping audio: ADSP unavailable in recovery");
    uint8_t sink[4096];
    while (!g_stop) {
      const ssize_t drained = read(client, sink, sizeof(sink));
      if (drained <= 0) break;
    }
    return;
  }

  if (!WaitForMixer(30000)) {
    LogMsg("E", "dropping audio: sound card never registered");
    uint8_t sink[4096];
    while (!g_stop) {
      const ssize_t drained = read(client, sink, sizeof(sink));
      if (drained <= 0) break;
    }
    return;
  }
  EnableSpeakerPath();
  unsigned int period_frames = 960;
  int pcm_fd = OpenAlsaPlayback(&period_frames);
  if (pcm_fd < 0) {
    LogMsg("E", "cannot open any ALSA playback PCM");
  } else {
    LogMsg("I", "playback started (period %u frames)", period_frames);
  }

  uint8_t buffer[8192];
  const size_t frame_bytes = kChannels * (kBits / 8U);
  size_t carry = 0;
  unsigned int tick = 0;
  int volume = ReadVolumePercent();

  while (!g_stop) {
    const ssize_t count = read(client, buffer + carry, sizeof(buffer) - carry);
    if (count < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (count == 0) break;

    size_t total = carry + (size_t)count;
    size_t frames = total / frame_bytes;
    size_t consumed = frames * frame_bytes;
    carry = total - consumed;

    if (pcm_fd >= 0 && frames > 0) {
      if ((tick++ & 7U) == 0) {
        volume = ReadVolumePercent();
      }
      ScaleS16Le((int16_t*)buffer, frames * kChannels, volume);
      if (!WritePcmFrames(pcm_fd, buffer, frames)) {
        close(pcm_fd);
        pcm_fd = -1;
      }
    }

    if (carry > 0 && consumed > 0) {
      memmove(buffer, buffer + consumed, carry);
    }
  }

  if (pcm_fd >= 0) {
    ioctl(pcm_fd, SNDRV_PCM_IOCTL_DRAIN);
    close(pcm_fd);
  }
  DisableSpeakerPath();
  LogMsg("I", "playback stopped");
}

int main(int argc, char** argv) {
  if (argc == 2 && strcmp(argv[1], "--bootstrap") == 0) {
    if (!EnsureAdsp()) return 0;
    EnableSpeakerPath();
    DisableSpeakerPath();
    CloseMixer();
    if (g_adsp_fd >= 0) close(g_adsp_fd);
    return 0;
  }

  if (argc != 2 || strcmp(argv[1], "--browser-audio") != 0 || getuid() != 0) {
    fprintf(stderr,
            "Usage (root recovery only): aera-audio-bridge --browser-audio|--bootstrap\n");
    return 64;
  }

  signal(SIGPIPE, SIG_IGN);
  signal(SIGTERM, HandleStop);
  signal(SIGINT, HandleStop);
  prctl(PR_SET_PDEATHSIG, SIGTERM, 0, 0, 0);

  const int server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (server < 0) return 70;

  struct sockaddr_un address;
  memset(&address, 0, sizeof(address));
  address.sun_family = AF_UNIX;
  memcpy(address.sun_path + 1, kSocketName, sizeof(kSocketName) - 1);
  const socklen_t address_size = (socklen_t)(
      offsetof(struct sockaddr_un, sun_path) + 1 + sizeof(kSocketName) - 1);

  if (bind(server, (const struct sockaddr*)&address, address_size) != 0 ||
      listen(server, 4) != 0) {
    LogMsg("E", "cannot bind audio socket: %s", strerror(errno));
    close(server);
    return 70;
  }

  LogMsg("I", "speaker bridge ready");
  while (!g_stop) {
    const int client = accept4(server, NULL, NULL, SOCK_CLOEXEC);
    if (client < 0) {
      if (errno == EINTR) continue;
      break;
    }
    HandleClient(client);
    close(client);
  }

  close(server);
  CloseMixer();
  if (g_adsp_fd >= 0) close(g_adsp_fd);
  return 0;
}
