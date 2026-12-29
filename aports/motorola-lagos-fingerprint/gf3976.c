/*
 * Goodix GF3976 (GF3976ZS1) fingerprint reader for libfprint
 *
 * A capacitive reader of 118 x 32 pixels, found in the power keys of phones.
 * It only takes pictures; they are compared here (see gf3976-match.c).
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 */

#define FP_COMPONENT "gf3976"

#include <fcntl.h>
#include <linux/gpio.h>
#include <linux/spi/spidev.h>
#include <math.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include "drivers_api.h"
#include "fpi-byte-utils.h"
#include "gf3976-match.h"

#ifndef GF_SYSFS
#define GF_SYSFS "/sys"
#define GF_DEV "/dev"
#endif

G_DECLARE_FINAL_TYPE (FpiDeviceGf3976, fpi_device_gf3976, FPI, DEVICE_GF3976, FpDevice)

/* Single-byte commands; the last two start a register access. */
#define CMD_IDLE 0xc0
#define CMD_PICTURE 0xc2
#define CMD_REGISTER 0xf0
#define CMD_READ 0xf1

#define REG_ID 0x000
#define REG_VARIANT 0x01a
#define REG_SETTINGS 0x022
#define REG_CALIBRATION 0x100   /* one-time programmable memory: never touched */
#define REG_LEVEL_0 0x220
#define REG_LEVEL_1 0x236
#define REG_PICTURE 0xaaaa

#define CHIP_ID 0x05030201

/* What the chip sends: the first lines and outer columns are no fingerprint. */
#define RAW_LINES 35
#define RAW_COLUMNS 120
#define RAW_BYTES (RAW_LINES * RAW_COLUMNS * 3 / 2)
#define FIRST_LINE (RAW_LINES - GF_HEIGHT)
#define FIRST_COLUMN 1

/* Four levels set the brightness of every fourth line each. More is darker. */
#define N_LEVELS 4
#define LEVEL_MAX 511
#define LEVEL_STEP 16
#define WHITE_LEVEL 4095
#define MIDDLE 2048
#define MIDDLE_ERROR 250

/* A finger makes a pixel about 700 darker; noise is about 6. */
#define PATCH_COLUMNS 8
#define PATCH_ROWS 3
#define PATCH_EMPTY 100         /* up to here nothing touches this patch */
#define PATCH_COVERED -400
#define PATCH_REVERSED 250      /* brighter than when empty: it was not empty */
#define TEXTURE_EMPTY 20
#define TEXTURE_RIDGES 25
#define STEADY 40               /* mean change between two pictures */
#define STEADY_PICTURES 3
#define PICTURE_PAUSE_MS 25
#define CONTACT_LIMIT_MS 1200   /* for a touch to become whole and steady */
#define FLAT_LIMIT_MS 4000      /* no ridges for so long: not a finger */

#define ENROLL_STAGES 20
#define MATCH_LIMIT 1.30f

#define PRINT_VERSION 1
#define PRINT_FORMAT "(q@ay)"

typedef enum {
  LOOKS_EMPTY,
  LOOKS_COVERED,
  LOOKS_PARTIAL,
  LOOKS_REVERSED,
  LOOKS_FLAT,
} Look;

typedef enum {
  PHASE_LIFT,
  PHASE_TOUCH,
} Phase;

struct _FpiDeviceGf3976
{
  FpDevice   parent;

  int        spi_fd;
  int        reset_fd;
  guint8     settings[266];
  guint16    levels[N_LEVELS];
  gboolean   empty_sure;        /* no finger was on the empty picture */
  gboolean   first_touch;       /* a finger that is there already counts */
  gboolean   touched_at_open;

  /* The worker thread owns these while it runs. */
  gint16     picture[GF_PIXELS];
  gint16     previous[GF_PIXELS];
  gint16     empty[GF_PIXELS];
  gint8      ridges[GF_PIXELS];
  guint      change;            /* from the previous picture */

  Phase      phase;
  gint64     contact_since;
  gint64     flat_since;
  guint      n_steady;
  GByteArray *enrolled;
};

G_DEFINE_TYPE (FpiDeviceGf3976, fpi_device_gf3976, FP_TYPE_DEVICE)

/* The stock settings of the registers from REG_SETTINGS on. */
static const guint8 stock_settings[266] = {
  0x00, 0x01, 0xff, 0xff, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x19, 0x78, 0x05, 0x06, 0x05, 0x00, 0x00, 0x00, 0x00, 0x01,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05, 0x01,
  0x00, 0x08, 0x01, 0x00, 0x10, 0x04, 0x00, 0x02, 0xaf, 0xa1, 0x01, 0x00,
  0x00, 0x14, 0x00, 0x00, 0x02, 0x00, 0x00, 0x10, 0x00, 0x03, 0x00, 0x03,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x56, 0x78, 0x12, 0x34,
  0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0xbc, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x28, 0x80, 0xb3, 0x15, 0xc4, 0x00, 0xba, 0x00, 0xb2, 0x00, 0xaa, 0x00,
  0xc1, 0x00, 0xbb, 0x00, 0xb1, 0x00, 0xa8, 0x00, 0xb6, 0x00, 0x28, 0x00,
  0x28, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x01, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xc7, 0x00, 0x00,
  0x00, 0x00, 0x00, 0x00, 0x08, 0x0b, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02,
  0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x00, 0x04, 0x00, 0x00, 0x05, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00,
  0x00, 0x18,
};

/* What the empty reader looked like, for the next time it is opened. Finding
 * out takes seconds and needs a reader without a finger. */
#define KNOWN_FILE "gf3976.empty"
#define KNOWN_VERSION 0x67660001

typedef struct
{
  guint32 version;
  guint16 levels[N_LEVELS];
  gint16  empty[GF_PIXELS];
  guint32 crc;                  /* of all before it */
} Known;

static Known known;
static gboolean have_known = FALSE;

static Look gf_look (FpiDeviceGf3976 *self);

/* ---- the chip; all of this runs in a worker thread ---- */

static gboolean
gf_transfer (FpiDeviceGf3976 *self, const guint8 *out, gsize n_out,
             guint8 *in, gsize n_in, GError **error)
{
  g_autoptr(FpiSpiTransfer) transfer = fpi_spi_transfer_new (FP_DEVICE (self), self->spi_fd);

  fpi_spi_transfer_write_full (transfer, (guint8 *) out, n_out, NULL);
  if (n_in)
    fpi_spi_transfer_read_full (transfer, in, n_in, NULL);
  return fpi_spi_transfer_submit_sync (transfer, error);
}

static gboolean
gf_command (FpiDeviceGf3976 *self, guint8 command, GError **error)
{
  if (!gf_transfer (self, &command, 1, NULL, 0, error))
    return FALSE;
  g_usleep (2000);
  return TRUE;
}

static gboolean
gf_write (FpiDeviceGf3976 *self, guint16 address, const guint8 *data, gsize length, GError **error)
{
  guint8 out[5 + sizeof (self->settings)] = {
    CMD_REGISTER, address >> 8, address & 0xff, length / 2 >> 8, length / 2 & 0xff
  };

  g_assert (length <= sizeof (self->settings) && length % 2 == 0);
  /* Opening the calibration memory could change it for good. */
  g_assert (address > REG_CALIBRATION || address + length <= REG_CALIBRATION ||
            (data[REG_CALIBRATION - address] == 0 && data[REG_CALIBRATION - address + 1] == 0));

  memcpy (out + 5, data, length);
  return gf_transfer (self, out, 5 + length, NULL, 0, error);
}

static gboolean
gf_set (FpiDeviceGf3976 *self, guint16 address, guint16 value, GError **error)
{
  guint8 data[2] = { value >> 8, value & 0xff };

  return gf_write (self, address, data, 2, error);
}

static gboolean
gf_read (FpiDeviceGf3976 *self, guint16 address, guint8 *data, gsize length, GError **error)
{
  guint8 out[3] = { CMD_REGISTER, address >> 8, address & 0xff };
  guint8 command = CMD_READ;

  return gf_transfer (self, out, 3, NULL, 0, error) &&
         gf_transfer (self, &command, 1, data, length, error);
}

static gboolean
gf_get (FpiDeviceGf3976 *self, guint16 address, guint16 *value, GError **error)
{
  guint8 data[2];

  if (!gf_read (self, address, data, 2, error))
    return FALSE;
  *value = data[0] << 8 | data[1];
  return TRUE;
}

static gboolean
gf_hold_reset (FpiDeviceGf3976 *self, gboolean hold, GError **error)
{
  struct gpio_v2_line_values values = { .bits = hold, .mask = 1 };

  if (ioctl (self->reset_fd, GPIO_V2_LINE_SET_VALUES_IOCTL, &values) == 0)
    return TRUE;
  g_set_error (error, G_IO_ERROR, g_io_error_from_errno (errno),
               "Cannot switch the reset line: %s", g_strerror (errno));
  return FALSE;
}

static gboolean
gf_start_chip (FpiDeviceGf3976 *self, GError **error)
{
  guint8 id[4];
  guint16 variant, value = 0;

  if (!gf_hold_reset (self, TRUE, error))
    return FALSE;
  g_usleep (20 * 1000);
  if (!gf_hold_reset (self, FALSE, error))
    return FALSE;
  g_usleep (50 * 1000);

  if (!gf_command (self, CMD_IDLE, error) ||
      !gf_set (self, 0x140, 0x8001, error) ||
      !gf_read (self, REG_ID, id, 4, error) ||
      !gf_get (self, REG_VARIANT, &variant, error))
    return FALSE;
  if (FP_READ_UINT32_BE (id) != CHIP_ID)
    {
      g_propagate_error (error, fpi_device_error_new_msg (FP_DEVICE_ERROR_NOT_SUPPORTED,
                                                          "Unknown chip %08x",
                                                          FP_READ_UINT32_BE (id)));
      return FALSE;
    }
  variant >>= 8;
  fp_dbg ("Chip variant 0x%02x", variant);

  memcpy (self->settings, stock_settings, sizeof (stock_settings));
  switch (variant)
    {
    case 0x00:
      value = 0x0505;
      break;

    case 0x01:
    case 0x10:
      value = 0x00c7;
      break;

    case 0x02:
    case 0x30:
      break;

    default:
      g_propagate_error (error, fpi_device_error_new_msg (FP_DEVICE_ERROR_NOT_SUPPORTED,
                                                          "Unknown chip variant 0x%02x", variant));
      return FALSE;
    }
  FP_WRITE_UINT16_BE (self->settings + 0x102 - REG_SETTINGS, value);
  FP_WRITE_UINT16_BE (self->settings + 0x104 - REG_SETTINGS,
                      variant == 0x02 || variant == 0x30 ? 0xffff : 0);

  for (int i = 0; i < 10; i++)
    {
      if (!gf_set (self, 0x020, 0x4010, error))
        return FALSE;
      g_usleep (2000);
      if (!gf_get (self, 0x020, &value, error))
        return FALSE;
      if (value == 0x4010)
        break;
    }
  if (value != 0x4010)
    {
      g_propagate_error (error, fpi_device_error_new_msg (FP_DEVICE_ERROR_PROTO,
                                                          "The chip does not keep its settings"));
      return FALSE;
    }

  return gf_set (self, 0x012, 0x1303, error) &&
         gf_set (self, 0x210, variant == 0x10 ? 0x0202 : 0x0204, error) &&
         gf_set (self, 0x130, 0x8064, error);
}

static gboolean
gf_set_levels (FpiDeviceGf3976 *self, const guint16 *levels, GError **error)
{
  guint8 data[2 * (N_LEVELS - 1)];

  for (int i = 1; i < N_LEVELS; i++)
    FP_WRITE_UINT16_BE (data + 2 * (i - 1), levels[i]);
  return gf_set (self, REG_LEVEL_0, levels[0] << 4 | 8, error) &&
         gf_write (self, REG_LEVEL_1, data, sizeof (data), error);
}

/* CRC-32/MPEG-2 */
static guint32
gf_crc (const guint8 *data, gsize length)
{
  guint32 crc = 0xffffffff;

  while (length--)
    {
      crc ^= (guint32) *data++ << 24;
      for (int i = 0; i < 8; i++)
        crc = crc << 1 ^ (crc & 0x80000000 ? 0x04c11db7 : 0);
    }
  return crc;
}

/* The folder that systemd made for the service, if it did. */
static char *
gf_known_path (void)
{
  const char *folder = g_getenv ("CACHE_DIRECTORY");

  return folder && *folder ? g_build_filename (folder, KNOWN_FILE, NULL) : NULL;
}

static void
gf_load_known (void)
{
  g_autofree char *path = gf_known_path ();
  g_autofree char *data = NULL;
  gsize length;
  Known loaded;

  if (!path || !g_file_get_contents (path, &data, &length, NULL) || length != sizeof (loaded))
    return;
  memcpy (&loaded, data, sizeof (loaded));
  if (loaded.version != KNOWN_VERSION ||
      loaded.crc != gf_crc ((guint8 *) &loaded, offsetof (Known, crc)))
    {
      fp_dbg ("%s is damaged", path);
      return;
    }
  for (int i = 0; i < N_LEVELS; i++)
    if (loaded.levels[i] > LEVEL_MAX)
      return;
  for (int i = 0; i < GF_PIXELS; i++)
    if (loaded.empty[i] < 0 || loaded.empty[i] > WHITE_LEVEL)
      return;
  known = loaded;
  have_known = TRUE;
}

static void
gf_keep_known (FpiDeviceGf3976 *self)
{
  g_autofree char *path = gf_known_path ();
  g_autoptr(GError) error = NULL;
  Known now = { .version = KNOWN_VERSION };
  guint change = 0;

  memcpy (now.levels, self->levels, sizeof (now.levels));
  memcpy (now.empty, self->empty, sizeof (now.empty));
  now.crc = gf_crc ((guint8 *) &now, offsetof (Known, crc));
  for (int i = 0; i < GF_PIXELS; i++)
    change += ABS (now.empty[i] - known.empty[i]);

  /* Spare the storage: small changes stay in memory. */
  if (path && (!have_known || change / GF_PIXELS > TEXTURE_EMPTY ||
               memcmp (now.levels, known.levels, sizeof (now.levels)) != 0 ||
               !g_file_test (path, G_FILE_TEST_EXISTS)) &&
      !g_file_set_contents_full (path, (char *) &now, sizeof (now),
                                 G_FILE_SET_CONTENTS_CONSISTENT, 0600, &error))
    fp_dbg ("Cannot keep the empty picture: %s", error->message);
  known = now;
  have_known = TRUE;
}

/* Take a picture into self->picture and keep the one before. */
static gboolean
gf_take_picture (FpiDeviceGf3976 *self, GCancellable *cancellable, GError **error)
{
  g_autofree guint8 *raw = g_malloc (RAW_BYTES + 4);
  const guint8 *sum = raw + RAW_BYTES;
  guint64 change = 0;

  for (int try = 0; try < 3; try++)
    {
      guint16 status = 0;
      gint64 start;

      if (g_cancellable_set_error_if_cancelled (cancellable, error))
        return FALSE;

      if (!gf_command (self, CMD_IDLE, error) ||
          !gf_set (self, 0x124, 0xffff, error) ||
          !gf_write (self, REG_SETTINGS, self->settings, sizeof (self->settings), error))
        return FALSE;
      g_usleep (1000);
      if (!gf_command (self, CMD_PICTURE, error) ||
          !gf_set (self, 0x054, 0x0110, error))
        return FALSE;

      start = g_get_monotonic_time ();
      while (!status && g_get_monotonic_time () - start < 500 * 1000)
        {
          g_usleep (2000);
          if (!gf_get (self, 0x060, &status, error))
            return FALSE;
        }
      if (!gf_read (self, REG_PICTURE, raw, RAW_BYTES + 4, error))
        return FALSE;

      if (gf_crc (raw, RAW_BYTES) ==
          ((guint32) sum[2] << 24 | sum[3] << 16 | sum[0] << 8 | sum[1]))
        {
          memcpy (self->previous, self->picture, sizeof (self->picture));
          for (int y = 0; y < GF_HEIGHT; y++)
            for (int x = 0; x < GF_WIDTH; x++)
              {
                int i = (y + FIRST_LINE) * RAW_COLUMNS + x + FIRST_COLUMN;
                const guint8 *p = raw + i / 4 * 6;
                gint16 *pixel = &self->picture[y * GF_WIDTH + x];

                switch (i % 4)
                  {
                  case 0:
                    *pixel = (p[0] & 15) << 8 | p[1];
                    break;

                  case 1:
                    *pixel = p[3] << 4 | p[0] >> 4;
                    break;

                  case 2:
                    *pixel = (p[5] & 15) << 8 | p[2];
                    break;

                  default:
                    *pixel = p[4] << 4 | p[5] >> 4;
                    break;
                  }
              }
          for (int i = 0; i < GF_PIXELS; i++)
            change += ABS (self->picture[i] - self->previous[i]);
          self->change = change / GF_PIXELS;
          return TRUE;
        }
      fp_dbg ("Wrong checksum, status %04x", status);
    }

  g_propagate_error (error, fpi_device_error_new_msg (FP_DEVICE_ERROR_PROTO,
                                                      "The pictures arrive damaged"));
  return FALSE;
}

static int
compare_pixels (const void *a, const void *b)
{
  return *(const gint16 *) a - *(const gint16 *) b;
}

/* Take a picture at some levels: the middle value of every fourth line. */
static gboolean
gf_try_levels (FpiDeviceGf3976 *self, const guint16 *levels, int *middle,
               GCancellable *cancellable, GError **error)
{
  if (!gf_set_levels (self, levels, error) ||
      !gf_take_picture (self, cancellable, error))
    return FALSE;

  for (int group = 0; group < N_LEVELS; group++)
    {
      gint16 pixels[GF_PIXELS / N_LEVELS];

      for (int y = group; y < GF_HEIGHT; y += N_LEVELS)
        memcpy (pixels + y / N_LEVELS * GF_WIDTH, self->picture + y * GF_WIDTH,
                GF_WIDTH * sizeof (gint16));
      qsort (pixels, G_N_ELEMENTS (pixels), sizeof (gint16), compare_pixels);
      middle[group] = pixels[G_N_ELEMENTS (pixels) / 2];
    }
  return TRUE;
}

static gboolean
gf_try_one_level (FpiDeviceGf3976 *self, guint16 level, int *middle,
                  GCancellable *cancellable, GError **error)
{
  guint16 levels[N_LEVELS] = { level, level, level, level };

  return gf_try_levels (self, levels, middle, cancellable, error);
}

static int
largest_error (const int *middle)
{
  int error = 0;

  for (int i = 0; i < N_LEVELS; i++)
    error = MAX (error, ABS (middle[i] - MIDDLE));
  return error;
}

static gboolean
is_grey (int middle)
{
  return middle > 300 && middle < WHITE_LEVEL - 300;
}

/* Find levels at which the empty reader is of a medium grey. */
static gboolean
gf_find_levels (FpiDeviceGf3976 *self, GCancellable *cancellable, GError **error)
{
  int found[N_LEVELS], distance[N_LEVELS], above[N_LEVELS];
  int middle[N_LEVELS], owner[N_LEVELS];
  float slope[N_LEVELS];
  guint16 levels[N_LEVELS] = { 0 };
  int best = G_MAXINT;
  guint used = 0;

  for (int g = 0; g < N_LEVELS; g++)
    {
      found[g] = above[g] = -1;
      distance[g] = G_MAXINT;
    }

  /* All four together, from bright to dark. */
  for (int level = 0; level <= LEVEL_MAX; level += LEVEL_STEP)
    {
      gboolean all_dark = TRUE;

      if (!gf_try_one_level (self, level, middle, cancellable, error))
        return FALSE;
      fp_dbg ("Level %d: %d %d %d %d", level, middle[0], middle[1], middle[2], middle[3]);
      for (int g = 0; g < N_LEVELS; g++)
        {
          if (is_grey (middle[g]) && ABS (middle[g] - MIDDLE) < distance[g])
            {
              found[g] = level;
              distance[g] = ABS (middle[g] - MIDDLE);
            }
          if (middle[g] >= MIDDLE)
            above[g] = level;
          all_dark &= above[g] >= 0 && middle[g] < 300;
        }
      if (all_dark)
        break;
    }

  /* The change from white to black can fall between two steps. */
  for (int g = 0; g < N_LEVELS; g++)
    {
      int low = above[g], high = above[g] + LEVEL_STEP;

      while (found[g] < 0 && low >= 0 && high - low > 1)
        {
          int level = (low + high) / 2;

          if (!gf_try_one_level (self, level, middle, cancellable, error))
            return FALSE;
          if (is_grey (middle[g]))
            found[g] = level;
          else if (middle[g] >= MIDDLE)
            low = level;
          else
            high = level;
        }
      if (found[g] < 0)
        goto failed;
    }

  /* Which level belongs to which lines, and how strong is it? */
  for (int g = 0; g < N_LEVELS; g++)
    {
      int step = found[g] > LEVEL_MAX - 3 ? -3 : 3;
      int base;

      if (!gf_try_one_level (self, found[g], middle, cancellable, error))
        return FALSE;
      base = middle[g];
      slope[g] = 0;
      owner[g] = 0;
      for (int i = 0; i < N_LEVELS; i++)
        {
          guint16 one[N_LEVELS] = { found[g], found[g], found[g], found[g] };
          float change;

          one[i] += step;
          if (!gf_try_levels (self, one, middle, cancellable, error))
            return FALSE;
          change = (middle[g] - base) / (float) step;
          if (ABS (change) > ABS (slope[g]))
            {
              slope[g] = change;
              owner[g] = i;
            }
        }
      fp_dbg ("Lines %d: level %d, control %d, %.0f per step", g, found[g], owner[g], slope[g]);
      if (ABS (slope[g]) < 5)
        goto failed;
      used |= 1 << owner[g];
      levels[owner[g]] = found[g];
    }
  if (used != (1 << N_LEVELS) - 1)
    goto failed;

  for (int round = 0; round < 8 && best >= MIDDLE_ERROR; round++)
    {
      if (!gf_try_levels (self, levels, middle, cancellable, error))
        return FALSE;
      if (largest_error (middle) < best)
        {
          best = largest_error (middle);
          memcpy (self->levels, levels, sizeof (levels));
        }
      for (int g = 0; g < N_LEVELS; g++)
        {
          float missing = MIDDLE - middle[g];
          int step = CLAMP (lrintf (missing / slope[g]), -24, 24);

          if (step == 0 && ABS (missing) > MIDDLE_ERROR)
            step = missing / slope[g] > 0 ? 1 : -1;
          levels[owner[g]] = CLAMP (levels[owner[g]] + step, 0, LEVEL_MAX);
        }
    }
  fp_dbg ("Levels %d %d %d %d, off by %d",
          self->levels[0], self->levels[1], self->levels[2], self->levels[3], best);
  if (best < MIDDLE - 300)
    return TRUE;

failed:
  g_propagate_error (error, fpi_device_error_new_msg (FP_DEVICE_ERROR_GENERAL,
                                                      "No usable brightness found"));
  return FALSE;
}

static void
gf_open_thread (GTask *task, gpointer source, gpointer data, GCancellable *cancellable)
{
  FpiDeviceGf3976 *self = source;
  GError *error = NULL;

  self->empty_sure = self->first_touch = FALSE;
  if (!gf_start_chip (self, &error))
    goto out;

  if (!have_known)
    gf_load_known ();
  if (have_known)
    {
      Look look = LOOKS_REVERSED;

      memcpy (self->levels, known.levels, sizeof (known.levels));
      memcpy (self->empty, known.empty, sizeof (known.empty));
      if (!gf_set_levels (self, self->levels, &error))
        goto out;
      /* A key that is being pressed can spoil a picture: ask again before
       * measuring the reader anew, which a finger on it would spoil too. */
      for (int i = 0; i < 4 && look == LOOKS_REVERSED; i++)
        {
          if (!gf_take_picture (self, cancellable, &error))
            goto out;
          look = gf_look (self);
          fp_dbg ("Opened: looks %d", look);
        }
      /* Something flat and dark is taken care of while waiting for a touch. */
      if (look != LOOKS_REVERSED)
        {
          self->touched_at_open = look != LOOKS_EMPTY;
          self->empty_sure = self->first_touch = TRUE;
          goto out;
        }
    }

  /* If a finger is on the reader now, it will look reversed later. */
  if (!gf_find_levels (self, cancellable, &error) ||
      !gf_set_levels (self, self->levels, &error) ||
      !gf_take_picture (self, cancellable, &error))
    goto out;
  memcpy (self->empty, self->picture, sizeof (self->empty));

out:
  if (error)
    g_task_return_error (task, error);
  else
    g_task_return_boolean (task, TRUE);
}

/* ---- what is on the reader? ---- */

static Look
gf_look (FpiDeviceGf3976 *self)
{
  int low = G_MAXINT, high = G_MININT, texture = 0, n = 0;
  int sums[PATCH_ROWS][PATCH_COLUMNS] = { 0 }, counts[PATCH_ROWS][PATCH_COLUMNS] = { 0 };

  for (int y = 0; y < GF_HEIGHT; y++)
    for (int x = 0; x < GF_WIDTH; x++)
      {
        int i = y * GF_WIDTH + x;
        int value = self->picture[i] - self->empty[i];

        sums[y * PATCH_ROWS / GF_HEIGHT][x * PATCH_COLUMNS / GF_WIDTH] += value;
        counts[y * PATCH_ROWS / GF_HEIGHT][x * PATCH_COLUMNS / GF_WIDTH]++;
        /* Ridges are about 9 pixels apart. */
        if (x + 4 < GF_WIDTH)
          {
            texture += ABS (self->picture[i + 4] - self->empty[i + 4] - value);
            n++;
          }
      }
  texture /= n;
  for (int j = 0; j < PATCH_ROWS; j++)
    for (int i = 0; i < PATCH_COLUMNS; i++)
      {
        low = MIN (low, sums[j][i] / counts[j][i]);
        high = MAX (high, sums[j][i] / counts[j][i]);
      }

  if (high > PATCH_REVERSED)
    return LOOKS_REVERSED;
  if (texture < TEXTURE_EMPTY)
    return low > -PATCH_EMPTY && high < PATCH_EMPTY ? LOOKS_EMPTY : LOOKS_FLAT;
  if (high < PATCH_COVERED && texture >= TEXTURE_RIDGES)
    {
      fp_dbg ("Covered: patches %d to %d, texture %d, change %u", low, high, texture, self->change);
      return LOOKS_COVERED;
    }
  return LOOKS_PARTIAL;
}

/* ---- touches ---- */

static void gf_next_picture (FpiDeviceGf3976 *self);

static void
gf_finish (FpiDeviceGf3976 *self, GError *error)
{
  FpDevice *dev = FP_DEVICE (self);
  FpiDeviceAction action = fpi_device_get_current_action (dev);
  FpPrint *print = NULL;

  fpi_device_report_finger_status (dev, FP_FINGER_STATUS_NONE);
  if (action == FPI_DEVICE_ACTION_VERIFY)
    {
      fpi_device_verify_complete (dev, error);
      return;
    }
  if (action == FPI_DEVICE_ACTION_IDENTIFY)
    {
      fpi_device_identify_complete (dev, error);
      return;
    }

  if (!error)
    {
      GVariant *touches = g_variant_new_fixed_array (G_VARIANT_TYPE_BYTE,
                                                     self->enrolled->data,
                                                     self->enrolled->len, 1);

      fpi_device_get_enroll_data (dev, &print);
      fpi_print_set_type (print, FPI_PRINT_RAW);
      g_object_set (print, "fpi-data",
                    g_variant_new (PRINT_FORMAT, PRINT_VERSION, touches), NULL);
      g_object_ref (print);
    }
  g_clear_pointer (&self->enrolled, g_byte_array_unref);
  fpi_device_enroll_complete (dev, print, error);
}

static void
gf_wait_for_lift (FpiDeviceGf3976 *self)
{
  self->phase = PHASE_LIFT;
  self->flat_since = 0;
  gf_next_picture (self);
}

/* The touch was no good: ask for another one. */
static void
gf_retry (FpiDeviceGf3976 *self, FpDeviceRetry reason)
{
  FpDevice *dev = FP_DEVICE (self);
  FpiDeviceAction action = fpi_device_get_current_action (dev);
  GError *error = fpi_device_retry_new (reason);

  fp_dbg ("Not a usable touch: %s", error->message);
  if (action == FPI_DEVICE_ACTION_ENROLL)
    {
      fpi_device_enroll_progress (dev, self->enrolled->len / GF_PIXELS, NULL, error);
      gf_wait_for_lift (self);
      return;
    }

  if (action == FPI_DEVICE_ACTION_VERIFY)
    fpi_device_verify_report (dev, FPI_MATCH_ERROR, NULL, error);
  else
    fpi_device_identify_report (dev, NULL, NULL, error);
  gf_finish (self, NULL);
}

/* The touches saved in a print, or NULL if it is not ours. */
static const gint8 *
gf_saved_touches (FpPrint *print, GVariant **data, guint *n_touches)
{
  g_autoptr(GVariant) all = NULL;
  const gint8 *touches;
  guint16 version;
  gsize length;

  g_object_get (print, "fpi-data", &all, NULL);
  if (!all || !g_variant_check_format_string (all, PRINT_FORMAT, FALSE))
    return NULL;
  g_variant_get (all, PRINT_FORMAT, &version, data);
  touches = g_variant_get_fixed_array (*data, &length, 1);
  if (version != PRINT_VERSION || length == 0 || length % GF_PIXELS)
    {
      g_clear_pointer (data, g_variant_unref);
      return NULL;
    }
  *n_touches = length / GF_PIXELS;
  return touches;
}

/* The saved print that fits best, if it fits well enough: its place in the
 * list, or -1. */
static void
gf_match_thread (GTask *task, gpointer source, gpointer data, GCancellable *cancellable)
{
  FpiDeviceGf3976 *self = source;
  GPtrArray *prints = data;
  gssize match = -1;
  float best = 0;
  gint64 start = g_get_monotonic_time ();

  for (guint i = 0; i < prints->len; i++)
    {
      g_autoptr(GVariant) touches = NULL;
      const gint8 *saved;
      guint n_saved;
      float score;

      saved = gf_saved_touches (g_ptr_array_index (prints, i), &touches, &n_saved);
      if (!saved)
        {
          fp_warn ("A saved print cannot be read");
          continue;
        }
      score = gf_compare_many (self->ridges, saved, n_saved, MATCH_LIMIT);
      fp_dbg ("Print %u: score %.3f", i, score);
      if (score >= MATCH_LIMIT && score > best)
        {
          best = score;
          match = i;
        }
    }
  fp_dbg ("Compared in %d ms", (int) ((g_get_monotonic_time () - start) / 1000));
  g_task_return_int (task, match);
}

static void
gf_match_done (GObject *source, GAsyncResult *result, gpointer user_data)
{
  FpiDeviceGf3976 *self = FPI_DEVICE_GF3976 (source);
  FpDevice *dev = FP_DEVICE (source);
  GPtrArray *prints = g_task_get_task_data (G_TASK (result));
  GError *error = NULL;
  gssize match = g_task_propagate_int (G_TASK (result), NULL);

  if (g_cancellable_set_error_if_cancelled (fpi_device_get_cancellable (dev), &error))
    {
      gf_finish (self, error);
      return;
    }
  if (fpi_device_get_current_action (dev) == FPI_DEVICE_ACTION_VERIFY)
    fpi_device_verify_report (dev, match >= 0 ? FPI_MATCH_SUCCESS : FPI_MATCH_FAIL, NULL, NULL);
  else
    fpi_device_identify_report (dev, match >= 0 ? g_ptr_array_index (prints, match) : NULL,
                                NULL, NULL);
  gf_finish (self, NULL);
}

/* A whole, steady touch is in self->picture. */
static void
gf_use_touch (FpiDeviceGf3976 *self)
{
  FpDevice *dev = FP_DEVICE (self);
  FpiDeviceAction action = fpi_device_get_current_action (dev);
  gint16 finger[GF_PIXELS];

  for (int i = 0; i < GF_PIXELS; i++)
    finger[i] = (self->picture[i] + self->previous[i]) / 2 - self->empty[i];
  gf_ridges (finger, self->ridges);

  if (action == FPI_DEVICE_ACTION_ENROLL)
    {
      int stage;

      g_byte_array_append (self->enrolled, (guint8 *) self->ridges, GF_PIXELS);
      stage = self->enrolled->len / GF_PIXELS;
      fpi_device_enroll_progress (dev, stage, NULL, NULL);
      if (stage == ENROLL_STAGES)
        gf_finish (self, NULL);
      else
        gf_wait_for_lift (self);
    }
  else
    {
      g_autoptr(GTask) task = g_task_new (self, NULL, gf_match_done, NULL);
      g_autoptr(GPtrArray) prints = g_ptr_array_new_with_free_func (g_object_unref);

      if (action == FPI_DEVICE_ACTION_VERIFY)
        {
          FpPrint *print;

          fpi_device_get_verify_data (dev, &print);
          g_ptr_array_add (prints, g_object_ref (print));
        }
      else
        {
          GPtrArray *gallery;

          fpi_device_get_identify_data (dev, &gallery);
          for (guint i = 0; i < gallery->len; i++)
            g_ptr_array_add (prints, g_object_ref (g_ptr_array_index (gallery, i)));
        }
      g_task_set_task_data (task, g_steal_pointer (&prints), (GDestroyNotify) g_ptr_array_unref);
      g_task_run_in_thread (task, gf_match_thread);
    }
}

static void
gf_picture_done (GObject *source, GAsyncResult *result, gpointer user_data)
{
  FpiDeviceGf3976 *self = FPI_DEVICE_GF3976 (source);
  FpDevice *dev = FP_DEVICE (source);
  GError *error = NULL;
  gint64 now = g_get_monotonic_time ();
  Look look;

  if (!g_task_propagate_boolean (G_TASK (result), &error))
    {
      gf_finish (self, error);
      return;
    }

  look = gf_look (self);

  /* Something was on the reader when the empty picture was taken, or there is
   * something without ridges for long, such as a wet spot: start anew. */
  if (look != LOOKS_FLAT)
    self->flat_since = 0;
  else if (!self->flat_since)
    self->flat_since = now;
  if ((look == LOOKS_REVERSED && self->change < TEXTURE_EMPTY) ||
      (look == LOOKS_FLAT && now - self->flat_since > FLAT_LIMIT_MS * 1000))
    {
      fp_dbg ("New empty picture");
      memcpy (self->empty, self->picture, sizeof (self->empty));
      self->empty_sure = FALSE;
      look = LOOKS_EMPTY;
      self->flat_since = 0;
      self->contact_since = 0;
    }
  else if (look == LOOKS_EMPTY)
    {
      /* Follow slow changes. */
      for (int i = 0; i < GF_PIXELS; i++)
        self->empty[i] += (self->picture[i] - self->empty[i]) / 4;
    }

  /* Had a finger been on the empty picture, lifting it would look reversed and
   * no other finger could be darker everywhere. */
  if (look == LOOKS_COVERED)
    self->empty_sure = TRUE;

  if (self->phase == PHASE_LIFT)
    {
      if (look == LOOKS_EMPTY)
        {
          fpi_device_report_finger_status (dev, FP_FINGER_STATUS_NEEDED);
          self->phase = PHASE_TOUCH;
          self->contact_since = 0;
          self->n_steady = 0;
        }
      gf_next_picture (self);
      return;
    }

  if (look == LOOKS_EMPTY)
    {
      if (self->contact_since)
        {
          self->contact_since = 0;
          self->n_steady = 0;
          gf_retry (self, FP_DEVICE_RETRY_TOO_SHORT);
          return;
        }
      self->n_steady = 0;
      gf_next_picture (self);
      return;
    }

  /* Contact starts with the second picture that shows it. */
  if (!self->contact_since)
    {
      if (++self->n_steady >= 2)
        {
          self->contact_since = now;
          self->n_steady = 0;
          fpi_device_report_finger_status_changes (dev, FP_FINGER_STATUS_PRESENT,
                                                   FP_FINGER_STATUS_NONE);
        }
      gf_next_picture (self);
      return;
    }

  if (look == LOOKS_COVERED && self->change < STEADY)
    self->n_steady++;
  else
    self->n_steady = 0;

  if (self->n_steady >= STEADY_PICTURES)
    gf_use_touch (self);
  else if (now - self->contact_since > CONTACT_LIMIT_MS * 1000)
    gf_retry (self, look == LOOKS_PARTIAL ? FP_DEVICE_RETRY_CENTER_FINGER : FP_DEVICE_RETRY_REMOVE_FINGER);
  else
    gf_next_picture (self);
}

static void
gf_picture_thread (GTask *task, gpointer source, gpointer data, GCancellable *cancellable)
{
  GError *error = NULL;

  g_usleep (PICTURE_PAUSE_MS * 1000);
  if (gf_take_picture (source, cancellable, &error))
    g_task_return_boolean (task, TRUE);
  else
    g_task_return_error (task, error);
}

static void
gf_next_picture (FpiDeviceGf3976 *self)
{
  g_autoptr(GTask) task = g_task_new (self, fpi_device_get_cancellable (FP_DEVICE (self)),
                                      gf_picture_done, NULL);

  g_task_run_in_thread (task, gf_picture_thread);
}

/* Enroll, verify and identify */
static void
gf_start_action (FpDevice *dev)
{
  FpiDeviceGf3976 *self = FPI_DEVICE_GF3976 (dev);

  gboolean first = self->first_touch;

  self->first_touch = FALSE;
  if (fpi_device_get_current_action (dev) == FPI_DEVICE_ACTION_ENROLL)
    {
      self->enrolled = g_byte_array_new ();
      first = FALSE;
    }

  /* In a power key the finger is often there before the reader is on. */
  if (first)
    {
      fpi_device_report_finger_status (dev, FP_FINGER_STATUS_NEEDED);
      self->phase = PHASE_TOUCH;
      self->contact_since = self->flat_since = 0;
      self->n_steady = 0;
      if (self->touched_at_open)
        {
          self->contact_since = g_get_monotonic_time ();
          fpi_device_report_finger_status_changes (dev, FP_FINGER_STATUS_PRESENT,
                                                   FP_FINGER_STATUS_NONE);
        }
      gf_next_picture (self);
    }
  else
    {
      gf_wait_for_lift (self);
    }
}

/* ---- opening and closing ---- */

/* The reset line is described in the device tree, but spidev does not use it. */
static int
gf_open_reset_line (const char *spidev, GError **error)
{
  g_autofree char *name = g_path_get_basename (spidev);
  g_autofree char *path = g_build_filename (GF_SYSFS "/class/spidev", name,
                                            "device/of_node/reset-gpios", NULL);
  g_autofree char *line = NULL;
  g_autoptr(GDir) chips = NULL;
  const char *chip;
  gsize length;

  if (!g_file_get_contents (path, &line, &length, error))
    return -1;
  chips = g_dir_open (GF_SYSFS "/bus/gpio/devices", 0, error);
  if (!chips)
    return -1;

  while (length == 12 && (chip = g_dir_read_name (chips)))
    {
      g_autofree char *phandle_path = g_build_filename (GF_SYSFS "/bus/gpio/devices", chip,
                                                        "of_node/phandle", NULL);
      g_autofree char *chip_path = g_build_filename (GF_DEV, chip, NULL);
      g_autofree char *phandle = NULL;
      struct gpio_v2_line_request request = { .num_lines = 1 };
      gsize phandle_length;
      int fd, saved_errno;

      if (!g_file_get_contents (phandle_path, &phandle, &phandle_length, NULL) ||
          phandle_length != 4 || memcmp (phandle, line, 4) != 0)
        continue;

      fd = open (chip_path, O_RDWR | O_CLOEXEC);
      if (fd >= 0)
        {
          request.offsets[0] = FP_READ_UINT32_BE (line + 4);
          strcpy (request.consumer, "gf3976");
          request.config.flags = GPIO_V2_LINE_FLAG_OUTPUT;
          if (FP_READ_UINT32_BE (line + 8) & 1)
            request.config.flags |= GPIO_V2_LINE_FLAG_ACTIVE_LOW;
          /* Hold the reader in reset for now. */
          request.config.num_attrs = 1;
          request.config.attrs[0].attr.id = GPIO_V2_LINE_ATTR_ID_OUTPUT_VALUES;
          request.config.attrs[0].attr.values = 1;
          request.config.attrs[0].mask = 1;
          if (ioctl (fd, GPIO_V2_GET_LINE_IOCTL, &request) < 0)
            request.fd = -1;
          saved_errno = errno;
          close (fd);
          if (request.fd >= 0)
            return request.fd;
          errno = saved_errno;
        }
      g_set_error (error, G_IO_ERROR, g_io_error_from_errno (errno),
                   "Cannot use the reset line on %s: %s", chip_path, g_strerror (errno));
      return -1;
    }

  g_set_error (error, G_IO_ERROR, G_IO_ERROR_NOT_FOUND, "No GPIO chip for the reset line");
  return -1;
}

static void
gf_release (FpiDeviceGf3976 *self)
{
  if (self->reset_fd >= 0)
    {
      g_autoptr(GError) error = NULL;

      if (!gf_hold_reset (self, TRUE, &error))
        fp_warn ("%s", error->message);
      close (self->reset_fd);
    }
  if (self->spi_fd >= 0)
    close (self->spi_fd);
  self->spi_fd = self->reset_fd = -1;

  /* No fingerprints are kept while the reader is not in use. */
  memset (self->picture, 0, sizeof (self->picture));
  memset (self->previous, 0, sizeof (self->previous));
  memset (self->ridges, 0, sizeof (self->ridges));
}

static void
gf_open_done (GObject *source, GAsyncResult *result, gpointer user_data)
{
  GError *error = NULL;

  if (!g_task_propagate_boolean (G_TASK (result), &error))
    gf_release (FPI_DEVICE_GF3976 (source));
  fpi_device_open_complete (FP_DEVICE (source), error);
}

static void
gf_open (FpDevice *dev)
{
  FpiDeviceGf3976 *self = FPI_DEVICE_GF3976 (dev);
  const char *path = fpi_device_get_udev_data (dev, FPI_DEVICE_UDEV_SUBTYPE_SPIDEV);
  g_autoptr(GTask) task = NULL;
  GError *error = NULL;
  guint8 mode = SPI_MODE_0;

  self->spi_fd = open (path, O_RDWR | O_CLOEXEC);
  if (self->spi_fd < 0 || ioctl (self->spi_fd, SPI_IOC_WR_MODE, &mode) < 0)
    g_set_error (&error, G_IO_ERROR, g_io_error_from_errno (errno),
                 "Cannot open %s: %s", path, g_strerror (errno));
  else
    self->reset_fd = gf_open_reset_line (path, &error);
  if (error)
    {
      gf_release (self);
      fpi_device_open_complete (dev, error);
      return;
    }

  task = g_task_new (self, fpi_device_get_cancellable (dev), gf_open_done, NULL);
  g_task_run_in_thread (task, gf_open_thread);
}

static void
gf_close (FpDevice *dev)
{
  FpiDeviceGf3976 *self = FPI_DEVICE_GF3976 (dev);

  if (self->empty_sure)
    gf_keep_known (self);
  gf_release (self);
  fpi_device_close_complete (dev, NULL);
}

static void
gf_cancel (FpDevice *dev)
{
  /* The worker thread looks at the cancellable before each picture. */
}

static const FpIdEntry gf_ids[] = {
  { .udev_types = FPI_DEVICE_UDEV_SUBTYPE_SPIDEV, .spi_acpi_id = "spi:gf3976" },
  { .udev_types = 0 },
};

static void
fpi_device_gf3976_init (FpiDeviceGf3976 *self)
{
  self->spi_fd = self->reset_fd = -1;
}

static void
fpi_device_gf3976_class_init (FpiDeviceGf3976Class *klass)
{
  FpDeviceClass *dev_class = FP_DEVICE_CLASS (klass);

  dev_class->id = "gf3976";
  dev_class->full_name = "Goodix GF3976";
  dev_class->type = FP_DEVICE_TYPE_UDEV;
  dev_class->id_table = gf_ids;
  dev_class->scan_type = FP_SCAN_TYPE_PRESS;
  dev_class->nr_enroll_stages = ENROLL_STAGES;
  dev_class->temp_hot_seconds = -1;     /* it does not get warm */

  dev_class->open = gf_open;
  dev_class->close = gf_close;
  dev_class->enroll = gf_start_action;
  dev_class->verify = gf_start_action;
  dev_class->identify = gf_start_action;
  dev_class->cancel = gf_cancel;

  fpi_device_class_auto_initialize_features (dev_class);
}
