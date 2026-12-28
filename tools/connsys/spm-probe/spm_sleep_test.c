// SPDX-License-Identifier: GPL-2.0-only
/*
 * Experiment: replay the stock MT6768 SPM sleep call sequence from a module.
 * Sequence taken from MediaTek's published GPL kernel (spm/plat_k68,
 * mtk_spm_suspend.c). Only meant for the RAM test image; a hang needs a
 * forced restart.
 *
 *   stage=0  only dump SPM state (no sleep)
 *   stage=1  light sleep: CPU, infra and DRAM-PHY power-down disabled, timer wake
 *
 * insmod spm_sleep_test.ko stage=1 sec=10   (all CPUs but cpu0 must be offline)
 */
#include <linux/module.h>
#include <linux/arm-smccc.h>
#include <linux/io.h>
#include <linux/irqflags.h>
#include <linux/cpumask.h>
#include <linux/delay.h>

#define AARCH		0x40000000
#define SIP(n)		((0x82000000 | (n)) | AARCH)
#define SIP_ARGS	SIP(0x22A)
#define SIP_LEGACY_SLEEP SIP(0x225)
#define SIP_SUSPEND_ARGS SIP(0x220)
#define A_SUSPEND	2
#define A_SUSPEND_FINISH 3
#define A_PCM_WDT	8

#define F_DIS_CPU_PDN	BIT(0)
#define F_DIS_INFRA_PDN	BIT(1)
#define F_DIS_DDRPHY_PDN BIT(2)
#define F_DIS_VCORE_DVS	BIT(3)
#define F_DIS_VCORE_DFS	BIT(4)
#define F_DIS_BUS_CLK_OFF BIT(6)
#define F_DIS_ATF_ABORT	BIT(7)
#define F_SUSPEND_OPT	BIT(19)

static int stage;
static bool ran;
static int sec = 10;
module_param(stage, int, 0);
module_param(sec, int, 0);

static u64 smc(u32 fn, u64 a1, u64 a2, u64 a3, u64 a4)
{
	struct arm_smccc_res r;

	arm_smccc_smc(fn, a1, a2, a3, a4, 0, 0, 0, &r);
	return r.a0;
}

static void dump(void __iomem *b, const char *tag)
{
	pr_info("spm_sleep_test: %s PCM_CON0=%08x PCM_REG13=%08x IRQ_STA=%08x WAKEUP_STA=%08x EXT=%08x SW_DEBUG=%08x SW_RSV0=%08x D0=%08x D1=%08x D2=%08x INI=%08x\n",
		tag, readl(b + 0x18), readl(b + 0x134), readl(b + 0x158),
		readl(b + 0x15c), readl(b + 0x160), readl(b + 0x604),
		readl(b + 0x608), readl(b + 0x41c), readl(b + 0x420),
		readl(b + 0x424), readl(b + 0x28));
}

static int __init t_init(void)
{
	void __iomem *b = ioremap(0x10006000, 0x1000);
	u32 flags = F_DIS_CPU_PDN | F_DIS_INFRA_PDN | F_DIS_DDRPHY_PDN |
		    F_DIS_VCORE_DVS | F_DIS_VCORE_DFS | F_DIS_BUS_CLK_OFF |
		    F_DIS_ATF_ABORT | F_SUSPEND_OPT;
	unsigned long irq;
	u64 c0, c1;

	u64 r[5];

	if (ran)	/* the loader calls init twice; one sleep only */
		return -ENODEV;
	ran = true;
	if (!b)
		return -ENOMEM;
	dump(b, "before");
	if (stage == 0)
		goto out;
	if (num_online_cpus() != 1) {
		pr_err("spm_sleep_test: take cpu1-7 offline first\n");
		goto out;
	}
	pr_info("spm_sleep_test: sleeping %d s, flags=%08x (wake_src from ATF default)\n", sec, flags);
	msleep(200);

	local_irq_save(irq);
	r[0] = smc(SIP_ARGS, A_PCM_WDT, 1, 30, 0);
	r[1] = smc(SIP_SUSPEND_ARGS, flags, 0, sec * 32768, 0);
	r[2] = smc(SIP_ARGS, A_SUSPEND, 0, 0, 0);
	c0 = read_sysreg(cntvct_el0);
	r[3] = smc(SIP_LEGACY_SLEEP, 0, 0, 0, 0);
	c1 = read_sysreg(cntvct_el0);
	r[4] = smc(SIP_ARGS, A_SUSPEND_FINISH, 0, 0, 0);
	smc(SIP_ARGS, A_PCM_WDT, 0, 0, 0);
	local_irq_restore(irq);
	pr_info("spm_sleep_test: smc results wdt=%llx susp_args=%llx suspend=%llx sleep=%llx finish=%llx\n",
		r[0], r[1], r[2], r[3], r[4]);

	pr_info("spm_sleep_test: back, counter delta %llu ticks (%llu ms at 13 MHz)\n",
		c1 - c0, (c1 - c0) / 13000);
	dump(b, "after ");
out:
	iounmap(b);
	return -ENODEV;
}
module_init(t_init);
MODULE_LICENSE("GPL");
