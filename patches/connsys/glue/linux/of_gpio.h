/* SPDX-License-Identifier: GPL-2.0 */
/*
 * Stand-in for the removed <linux/of_gpio.h>: the vendor code still asks for
 * global GPIO numbers. These cannot be provided any more; the code that uses
 * them has to move to gpiod descriptors.
 */
#ifndef _GLUE_OF_GPIO_H
#define _GLUE_OF_GPIO_H
#include <linux/errno.h>
#include <linux/of.h>
#include <linux/gpio/consumer.h>

static inline int of_get_named_gpio(const struct device_node *np,
				    const char *name, int index)
{
	return -ENOSYS;
}

static inline int of_get_gpio(const struct device_node *np, int index)
{
	return -ENOSYS;
}
#endif
