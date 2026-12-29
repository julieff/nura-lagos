/*
 * Ridge comparison for the small pictures of the Goodix GF3976
 *
 * The reader sees about 13 ridges of a finger. That is too little for the
 * minutiae comparison of libfprint, so whole pictures are correlated. First
 * the best places are searched with stiff pictures, then the pictures may
 * stretch a little there, as skin does. Two pictures of one finger then fit
 * almost perfectly, even if they share only a small part.
 *
 * This library is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 */

/* The comparison is only fast enough with vector instructions. */
#pragma GCC optimize ("O3", "fast-math")

#include <math.h>
#include <string.h>

#include "gf3976-match.h"

#define EDGE 2            /* columns at the left and right that are not used */
#define MAX_DX 70
#define MAX_DY 18
#define TURNS 5           /* to each side */
#define TURN_DEGREES 3
#define MIN_OVERLAP 900   /* pixels */
#define PLACES 2          /* that are tried with stretching */
#define MAX_STRETCH 0.10f
#define MAX_TURN 0.35f    /* radians */
#define SCALE 32

typedef float Plane[GF_HEIGHT][GF_WIDTH];

/* The mean of each pixel's neighbourhood, as far as it is in the picture. */
static void
box_mean (Plane in, Plane out, int radius)
{
  for (int y = 0; y < GF_HEIGHT; y++)
    for (int x = 0; x < GF_WIDTH; x++)
      {
        int y0 = MAX (y - radius, 0), y1 = MIN (y + radius, GF_HEIGHT - 1);
        int x0 = MAX (x - radius, 0), x1 = MIN (x + radius, GF_WIDTH - 1);
        float sum = 0;

        for (int j = y0; j <= y1; j++)
          for (int i = x0; i <= x1; i++)
            sum += in[j][i];
        out[y][x] = sum / ((y1 - y0 + 1) * (x1 - x0 + 1));
      }
}

void
gf_ridges (const gint16 *picture, gint8 *ridges)
{
  Plane a, b, c;

  for (int y = 0; y < GF_HEIGHT; y++)
    {
      float mean = 0;

      for (int x = 0; x < GF_WIDTH; x++)
        mean += picture[y * GF_WIDTH + x];
      mean /= GF_WIDTH;
      for (int x = 0; x < GF_WIDTH; x++)
        a[y][x] = picture[y * GF_WIDTH + x] - mean;
    }

  box_mean (a, b, 1);           /* less noise */
  box_mean (b, a, 7);           /* the slow changes, to be removed */
  for (int y = 0; y < GF_HEIGHT; y++)
    for (int x = 0; x < GF_WIDTH; x++)
      {
        a[y][x] = b[y][x] - a[y][x];
        b[y][x] = a[y][x] * a[y][x];
      }
  box_mean (b, c, 8);           /* even contrast */
  for (int y = 0; y < GF_HEIGHT; y++)
    for (int x = 0; x < GF_WIDTH; x++)
      ridges[y * GF_WIDTH + x] =
        CLAMP (lrintf (SCALE * a[y][x] / (sqrtf (c[y][x]) + 8)), -127, 127);
}

/* A close fit counts for more than a large common part: wrong fingers fit
 * moderately well over large parts. */
static float
rate (float ab, float aa, float bb, float n)
{
  float fit = ab / sqrtf (aa * bb + 1e-9f);

  if (fit <= 0)
    return 0;
  fit = MIN (fit, 0.999f);
  return -logf (1 - fit * fit) * sqrtf (n / GF_PIXELS);
}

/* How b, moved by the matrix m[0..3] and the shift m[4..5], fits on a. */
static float
rate_moved (Plane a, Plane b, const float *m)
{
  float ab = 0, aa = 0, bb = 0;
  int n = 0;

  for (int y = 0; y < GF_HEIGHT; y++)
    for (int x = EDGE; x < GF_WIDTH - EDGE; x++)
      {
        float dx = x - GF_WIDTH / 2, dy = y - GF_HEIGHT / 2;
        float u = m[0] * dx + m[1] * dy + m[4] + GF_WIDTH / 2;
        float v = m[2] * dx + m[3] * dy + m[5] + GF_HEIGHT / 2;
        float f, g, value;
        int i, j;

        if (u < EDGE || v < 0 || u >= GF_WIDTH - EDGE - 1 || v >= GF_HEIGHT - 1)
          continue;
        /* With fast-math, u and v may be rounded differently here than above. */
        i = CLAMP ((int) u, 0, GF_WIDTH - 2);
        j = CLAMP ((int) v, 0, GF_HEIGHT - 2);
        f = u - i;
        g = v - j;
        value = (1 - g) * ((1 - f) * b[j][i] + f * b[j][i + 1]) +
                g * ((1 - f) * b[j + 1][i] + f * b[j + 1][i + 1]);
        ab += a[y][x] * value;
        aa += a[y][x] * a[y][x];
        bb += value * value;
        n++;
      }
  return n < MIN_OVERLAP ? 0 : rate (ab, aa, bb, n);
}

/* Change the movement step by step while the pictures fit better. */
static float
improve (Plane a, Plane b, float *m)
{
  float best = rate_moved (a, b, m);

  for (float size = 1; size > 0.2f; size /= 2)
    {
      gboolean better = TRUE;

      for (int round = 0; better && round < 12; round++)
        {
          better = FALSE;
          for (int kind = 0; kind < 12; kind++)
            {
              float step = (kind & 1 ? size : -size) * (kind < 8 ? 0.025f : 1);
              float t[6], length_x, length_y, score;

              memcpy (t, m, sizeof (t));
              switch (kind / 2)
                {
                case 0:         /* turn */
                  t[0] -= step * m[2];
                  t[1] -= step * m[3];
                  t[2] += step * m[0];
                  t[3] += step * m[1];
                  break;

                case 1:         /* stretch along */
                  t[0] *= 1 + step;
                  t[2] *= 1 + step;
                  break;

                case 2:         /* stretch across */
                  t[1] *= 1 + step;
                  t[3] *= 1 + step;
                  break;

                case 3:         /* slant */
                  t[1] += step * m[0];
                  t[3] += step * m[2];
                  break;

                default:        /* shift */
                  t[kind / 2] += step;
                  break;
                }

              length_x = hypotf (t[0], t[2]);
              length_y = hypotf (t[1], t[3]);
              if (fabsf (length_x - 1) > MAX_STRETCH ||
                  fabsf (length_y - 1) > MAX_STRETCH ||
                  fabsf (t[0] * t[1] + t[2] * t[3]) > MAX_STRETCH * length_x * length_y ||
                  fabsf (atan2f (t[2], t[0])) > MAX_TURN)
                continue;

              score = rate_moved (a, b, t);
              if (score > best + 1e-5f)
                {
                  best = score;
                  memcpy (m, t, sizeof (t));
                  better = TRUE;
                }
            }
        }
    }
  return best;
}

typedef float Map[2 * TURNS + 1][2 * MAX_DY + 1][2 * MAX_DX + 1];

float
gf_compare (const gint8 *first, const gint8 *second)
{
  g_autofree Map *map_data = g_malloc0 (sizeof (Map));
  float (*map)[2 * MAX_DY + 1][2 * MAX_DX + 1] = *map_data;
  /* Pixels of the first picture; the second one, as it is and turned; and
   * which pixels exist after turning, also as sums over all above and left. */
  Plane a, aa, flat, b, ok;
  float bb_sum[GF_HEIGHT + 1][GF_WIDTH + 1] = { 0 };
  int ok_sum[GF_HEIGHT + 1][GF_WIDTH + 1] = { 0 };
  float result = 0;

  for (int y = 0; y < GF_HEIGHT; y++)
    for (int x = 0; x < GF_WIDTH; x++)
      {
        a[y][x] = first[y * GF_WIDTH + x] / (float) SCALE;
        aa[y][x] = a[y][x] * a[y][x];
        flat[y][x] = second[y * GF_WIDTH + x] / (float) SCALE;
      }

  for (int turn = -TURNS; turn <= TURNS; turn++)
    {
      float angle = turn * TURN_DEGREES * (float) G_PI / 180;
      float c = cosf (angle), s = sinf (angle);

      for (int y = 0; y < GF_HEIGHT; y++)
        for (int x = 0; x < GF_WIDTH; x++)
          {
            float u = c * (x - GF_WIDTH / 2) - s * (y - GF_HEIGHT / 2) + GF_WIDTH / 2;
            float v = s * (x - GF_WIDTH / 2) + c * (y - GF_HEIGHT / 2) + GF_HEIGHT / 2;
            int i = floorf (u), j = floorf (v);
            float f = u - i, g = v - j;
            gboolean inside = i >= EDGE && j >= 0 && i + 1 < GF_WIDTH - EDGE && j + 1 < GF_HEIGHT;

            ok[y][x] = inside;
            b[y][x] = !inside ? 0 :
                      (1 - g) * ((1 - f) * flat[j][i] + f * flat[j][i + 1]) +
                      g * ((1 - f) * flat[j + 1][i] + f * flat[j + 1][i + 1]);
            ok_sum[y + 1][x + 1] = ok_sum[y][x + 1] + ok_sum[y + 1][x] - ok_sum[y][x] + inside;
            bb_sum[y + 1][x + 1] = bb_sum[y][x + 1] + bb_sum[y + 1][x] - bb_sum[y][x] + b[y][x] * b[y][x];
          }

      for (int dy = -MAX_DY; dy <= MAX_DY; dy++)
        for (int dx = -MAX_DX; dx <= MAX_DX; dx++)
          {
            /* The part of the turned picture that lies on the first one. */
            int y0 = MAX (0, -dy), y1 = MIN (GF_HEIGHT, GF_HEIGHT - dy);
            int x0 = MAX (0, EDGE - dx), x1 = MIN (GF_WIDTH, GF_WIDTH - EDGE - dx);
            int n = ok_sum[y1][x1] - ok_sum[y0][x1] - ok_sum[y1][x0] + ok_sum[y0][x0];
            float ab_total = 0, aa_total = 0, bb_total;

            if (n < MIN_OVERLAP)
              continue;

            bb_total = bb_sum[y1][x1] - bb_sum[y0][x1] - bb_sum[y1][x0] + bb_sum[y0][x0];
            for (int y = y0; y < y1; y++)
              {
                const float *pa = a[y + dy] + dx, *paa = aa[y + dy] + dx;
                const float *pb = b[y], *pok = ok[y];

                for (int x = x0; x < x1; x++)
                  {
                    ab_total += pa[x] * pb[x];
                    aa_total += paa[x] * pok[x];
                  }
              }
            map[turn + TURNS][dy + MAX_DY][dx + MAX_DX] = rate (ab_total, aa_total, bb_total, n);
          }
    }

  for (int place = 0; place < PLACES; place++)
    {
      int turn = 0, dy = 0, dx = 0;
      float best = 0, angle, c, s, score;

      for (int t = 0; t <= 2 * TURNS; t++)
        for (int y = 0; y <= 2 * MAX_DY; y++)
          for (int x = 0; x <= 2 * MAX_DX; x++)
            if (map[t][y][x] > best)
              {
                best = map[t][y][x];
                turn = t;
                dy = y;
                dx = x;
              }
      if (best <= 0)
        break;

      /* The next place has to be a different one. */
      for (int t = MAX (turn - 3, 0); t <= MIN (turn + 3, 2 * TURNS); t++)
        for (int y = MAX (dy - 4, 0); y <= MIN (dy + 4, 2 * MAX_DY); y++)
          for (int x = MAX (dx - 4, 0); x <= MIN (dx + 4, 2 * MAX_DX); x++)
            map[t][y][x] = 0;

      dx -= MAX_DX;
      dy -= MAX_DY;
      angle = (turn - TURNS) * TURN_DEGREES * (float) G_PI / 180;
      c = cosf (angle);
      s = sinf (angle);
      score = improve (a, flat, (float[6]) { c, -s, s, c, -c * dx + s * dy, -s * dx - c * dy });
      result = MAX (result, score);
    }

  return result;
}

typedef struct
{
  const gint8 *touch, *saved;
  guint        n_saved;
  gint         next;
  gint         done;
  float        enough;
  float       *scores;
} Work;

static gpointer
compare_thread (gpointer data)
{
  Work *work = data;
  guint i;

  while (!g_atomic_int_get (&work->done) &&
         (i = g_atomic_int_add (&work->next, 1)) < work->n_saved)
    {
      work->scores[i] = gf_compare (work->saved + i * GF_PIXELS, work->touch);
      if (work->scores[i] >= work->enough)
        g_atomic_int_set (&work->done, TRUE);
    }
  return NULL;
}

float
gf_compare_many (const gint8 *touch, const gint8 *saved, guint n_saved, float enough)
{
  g_autofree float *scores = g_new0 (float, n_saved);
  Work work = { touch, saved, n_saved, 0, FALSE, enough, scores };
  GThread *threads[8];
  guint n_threads = CLAMP (g_get_num_processors (), 1, G_N_ELEMENTS (threads)) - 1;
  float best = 0;

  for (guint i = 0; i < n_threads; i++)
    threads[i] = g_thread_new ("gf3976", compare_thread, &work);
  compare_thread (&work);
  for (guint i = 0; i < n_threads; i++)
    g_thread_join (threads[i]);

  for (guint i = 0; i < n_saved; i++)
    best = MAX (best, scores[i]);
  return best;
}
