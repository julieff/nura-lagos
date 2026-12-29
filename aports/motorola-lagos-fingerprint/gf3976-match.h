/* Ridge comparison for the small pictures of the Goodix GF3976 */
#pragma once

#include <glib.h>

#define GF_WIDTH 118
#define GF_HEIGHT 32
#define GF_PIXELS (GF_WIDTH * GF_HEIGHT)

/* Turn a picture (finger minus empty reader) into even ridges, in 1/32. */
void  gf_ridges (const gint16 *picture,
                 gint8        *ridges);

/* How alike two sets of ridges are, over all shifts, small turns and a
 * little stretching: 0 to about 6. */
float gf_compare (const gint8 *a,
                  const gint8 *b);

/* The best result of one touch against many, on several cores. It stops at the
 * first one that is good enough. */
float gf_compare_many (const gint8 *touch,
                       const gint8 *saved,
                       guint        n_saved,
                       float        enough);
