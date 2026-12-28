// SPDX-License-Identifier: GPL-2.0-only
/*
 * Read-only probe of the MT6768 secure firmware's SPM (system power manager)
 * interface. It only asks questions: no suspend, no writes.
 * Call numbers come from MediaTek's published GPL kernel (mtk_spm_sip.h).
 */
#include <linux/module.h>
#include <linux/arm-smccc.h>

#define SIP_AARCH	0x40000000
#define SIP_SPM_FIRMWARE_STATUS		(0x82000221 | SIP_AARCH)
#define SIP_SPM_GET_PWR_CTRL_ARGS	(0x8200022B | SIP_AARCH)
#define SPM_PWR_CTRL_SUSPEND		17
#define PW_WAKE_SRC			12
#define PW_PCM_FLAGS			0
#define PW_TIMER_VAL			8

static void q(const char *what, u32 fn, u64 a1, u64 a2, u64 a3)
{
	struct arm_smccc_res r;

	arm_smccc_smc(fn, a1, a2, a3, 0, 0, 0, 0, &r);
	pr_info("spm_probe: %-28s -> a0=0x%lx a1=0x%lx\n", what, r.a0, r.a1);
}

static int __init probe_init(void)
{
	q("firmware status", SIP_SPM_FIRMWARE_STATUS, 0, 0, 0);
	q("suspend wake_src", SIP_SPM_GET_PWR_CTRL_ARGS, SPM_PWR_CTRL_SUSPEND, PW_WAKE_SRC, 0);
	q("suspend pcm_flags", SIP_SPM_GET_PWR_CTRL_ARGS, SPM_PWR_CTRL_SUSPEND, PW_PCM_FLAGS, 0);
	q("suspend timer_val", SIP_SPM_GET_PWR_CTRL_ARGS, SPM_PWR_CTRL_SUSPEND, PW_TIMER_VAL, 0);
	q("bogus call (control)", 0x820002ff | SIP_AARCH, 0, 0, 0);
	return -ENODEV;	/* nothing stays loaded */
}
module_init(probe_init);
MODULE_LICENSE("GPL");
