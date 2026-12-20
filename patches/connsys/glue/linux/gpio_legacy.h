/* SPDX-License-Identifier: GPL-2.0 */
/*
 * The legacy global-GPIO-number calls are gone from the kernel. The pins the
 * on-SoC connectivity block uses must be moved to gpiod descriptors; until
 * then these stand-ins only let the code build and always fail.
 */
#ifndef _GLUE_GPIO_LEGACY_H
#define _GLUE_GPIO_LEGACY_H
#include <linux/errno.h>

static inline int gpio_to_irq(unsigned int gpio) { return -ENOSYS; }
static inline int gpio_direction_output(unsigned int gpio, int value) { return -ENOSYS; }
static inline int gpio_direction_input(unsigned int gpio) { return -ENOSYS; }
static inline int gpio_get_value(unsigned int gpio) { return -ENOSYS; }
static inline void gpio_set_value(unsigned int gpio, int value) { }
static inline int gpio_request(unsigned int gpio, const char *label) { return -ENOSYS; }
static inline void gpio_free(unsigned int gpio) { }
#endif
