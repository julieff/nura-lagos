// SPDX-License-Identifier: GPL-2.0 OR MIT
/*
 * btif_selftest - push data through the MT6768 BTIF in internal loopback
 * mode, without the connectivity chip. Tells whether the AP side of the
 * link (BTIF + AP DMA + interrupts) works.
 *
 * Load with only btif_drv present (wmt_drv must not hold the BTIF):
 *   insmod btif_selftest.ko; dmesg | grep btif_selftest; rmmod btif_selftest
 */
#include <linux/delay.h>
#include <linux/module.h>
#include <linux/string.h>
#include <linux/wait.h>
#include "mtk_btif_exp.h"

#define BUF_SZ 4096

static bool hold;
module_param(hold, bool, 0444);
MODULE_PARM_DESC(hold, "keep the BTIF open in loopback until rmmod");
static unsigned long held_id;

static unsigned char rx_buf[BUF_SZ];
static unsigned int rx_len;
static DEFINE_SPINLOCK(rx_lock);
static DECLARE_WAIT_QUEUE_HEAD(rx_wq);

static int rx_cb(unsigned char *p, unsigned int len)
{
	unsigned long flags;
	unsigned int n;

	spin_lock_irqsave(&rx_lock, flags);
	n = min(len, BUF_SZ - rx_len);
	memcpy(rx_buf + rx_len, p, n);
	rx_len += n;
	spin_unlock_irqrestore(&rx_lock, flags);
	wake_up(&rx_wq);
	return 0;
}

static unsigned int rx_count(void)
{
	unsigned long flags;
	unsigned int n;

	spin_lock_irqsave(&rx_lock, flags);
	n = rx_len;
	spin_unlock_irqrestore(&rx_lock, flags);
	return n;
}

static int one_size(unsigned long id, unsigned int size)
{
	static unsigned char tx[BUF_SZ];
	unsigned int i, sent = 0, got;
	int r, tries = 0;

	for (i = 0; i < size; i++)
		tx[i] = (unsigned char)(i * 7 + size);
	spin_lock_irq(&rx_lock);
	rx_len = 0;
	spin_unlock_irq(&rx_lock);

	while (sent < size && tries++ < 100) {
		r = mtk_wcn_btif_write(id, tx + sent, size - sent);
		if (r < 0) {
			pr_err("btif_selftest: size %u: write error %d after %u bytes\n",
			       size, r, sent);
			return -EIO;
		}
		sent += r;
		if (sent < size)
			usleep_range(1000, 2000);
	}
	wait_event_timeout(rx_wq, rx_count() >= size, msecs_to_jiffies(1000));
	got = rx_count();
	if (got == size && !memcmp(tx, rx_buf, size)) {
		pr_info("btif_selftest: size %u: PASS\n", size);
		return 0;
	}
	for (i = 0; i < min(got, size) && rx_buf[i] == tx[i]; i++)
		;
	pr_err("btif_selftest: size %u: FAIL, sent %u, received %u, first mismatch at %u\n",
	       size, sent, got, i);
	return -EIO;
}

static int __init btif_selftest_init(void)
{
	static const unsigned int sizes[] = { 1, 2, 7, 8, 9, 24, 26, 100, 1000 };
	unsigned long id = 0;
	unsigned int i, fails = 0;
	int r;

	r = mtk_wcn_btif_open("btif_selftest", &id);
	if (r) {
		pr_err("btif_selftest: open failed %d\n", r);
		return 0;
	}
	r = mtk_wcn_btif_rx_cb_register(id, rx_cb);
	if (!r)
		r = mtk_wcn_btif_loopback_ctrl(id, BTIF_LPBK_ENABLE);
	if (r) {
		pr_err("btif_selftest: setup failed %d\n", r);
		goto out;
	}
	for (i = 0; i < ARRAY_SIZE(sizes); i++)
		if (one_size(id, sizes[i]))
			fails++;
	pr_info("btif_selftest: %s (%u of %zu sizes failed)\n",
		fails ? "FAIL" : "PASS", fails, ARRAY_SIZE(sizes));
	if (fails) {
		mtk_wcn_btif_dbg_ctrl(id, BTIF_DUMP_BTIF_REG);
		mtk_wcn_btif_dbg_ctrl(id, BTIF_DUMP_BTIF_IRQ);
	}
	if (hold) {
		held_id = id;
		pr_info("btif_selftest: holding the BTIF open until rmmod\n");
		return 0;
	}
	mtk_wcn_btif_loopback_ctrl(id, BTIF_LPBK_DISABLE);
out:
	mtk_wcn_btif_close(id);
	return 0;
}

static void __exit btif_selftest_exit(void)
{
	if (held_id) {
		mtk_wcn_btif_loopback_ctrl(held_id, BTIF_LPBK_DISABLE);
		mtk_wcn_btif_close(held_id);
	}
}

module_init(btif_selftest_init);
module_exit(btif_selftest_exit);
MODULE_DESCRIPTION("MT6768 BTIF loopback self-test");
MODULE_LICENSE("Dual MIT/GPL");
