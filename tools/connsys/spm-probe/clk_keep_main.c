// SPDX-License-Identifier: MIT
/*
 * RAM-test helper: claim (prepare+enable) clocks that the kernel switches off
 * as unused, to find which ones the connectivity drivers rely on.
 * Providers are scanned by index; a clock is claimed when its name is in
 * "only" (default: every name the unused sweep disabled) and not in "skip".
 * Never loaded in the installed system.
 */
#include <linux/module.h>
#include <linux/clk.h>
#include <linux/clk-provider.h>
#include <linux/of.h>
#include <linux/of_clk.h>
#include <linux/string.h>

static char *only = "aes_fde_sel,apmixed_mdpll26m,apmixed_mipic026m,apmixed_mipic126m,apmixed_ufs26m,atb_sel,aud_1_sel,aud_22m,aud_24m,aud_adc,aud_afe,aud_apll_tuner,aud_dac,aud_dac_predis,aud_engen1_sel,aud_i2s1_bclk,aud_i2s2_bclk,aud_i2s3_bclk,aud_i2s4_bclk,aud_intbus_sel,aud_tml,audio_sel,cam,cam_ccu,cam_dfp_vad,cam_larb3,cam_sel,cam_seninf,camsv0,camsv1,camsv2,camtg,camtg1_sel,camtg2_sel,camtg3_sel,camtg_sel,camtm_sel,disp_pwm_sel,dxcc_sel,i2c_sel,img_dip,img_dpe,img_fdvt,img_larb2,img_rsc,infra_aes,infra_ap_dma,infra_ap_msdc0,infra_apxgpt,infra_audio,infra_audio26m,infra_auxadc_md,infra_btif,infra_ccif1_ap,infra_ccif1_md,infra_ccif2_ap,infra_ccif2_md,infra_ccif3_ap,infra_ccif3_md,infra_ccif_ap,infra_ccif_md,infra_cldmabclk,infra_cpum,infra_cq_dma,infra_dapc,infra_debugtop,infra_disp_pwm,infra_dma,infra_dramc26,infra_dxcc_ao,infra_faes_fde,infra_gce,infra_gce_26m,infra_gcpu,infra_hf_fsspm,infra_i2c1_imm,infra_i2c1a,infra_i2c2_imm,infra_i2c2a,infra_i2c4,infra_i2c5,infra_i2c5_imm,infra_i2c5a,infra_i2c6,infra_i2c_ap,infra_i2c_ccu,infra_i2c_rsv,infra_i2c_sspm,infra_mcu_pm_bclk,infra_md_msdc0,infra_mdtemp,infra_msdc0,infra_msdc0_clk,infra_msdc0sf,infra_msdc1,infra_msdc1_clk,infra_msdc1sf,infra_pmic_conn,infra_pmic_md,infra_pwm,infra_pwm1,infra_pwm2,infra_pwm3,infra_pwm4,infra_pwm5,infra_pwm_hclk,infra_pwmfb,infra_scp_core,infra_secore,infra_sej,infra_sej_f13m,infra_spi0,infra_spi1,infra_spi2,infra_spi3,infra_spi4,infra_spi5,infra_sspm_26m,infra_sspm_32k,infra_trng,infra_uart0,infra_uart1,md2_26m,md2_32k,mfg_sel,mfgpll,mipi0a_csr_0a,mipi0b_csr_0b,mipi1a_csr_1a,mipi1b_csr_1b,mipi2a_csr_2a,mipi2b_csr_2b,mm_smi_cam_ck,mm_smi_img_ck,msdc30_1_sel,msdc50_0_sel,msdc5hclk_sel,msdcpll,msdcpll_d2,pwm_sel,scp_sel,seninf_sel,spi_sel,sspm_sel,syspll1_d2,syspll1_d4,syspll3_d2,syspll_d5,uart_sel,ufs_sap,ulposc_sel,univpll3_d2,univpll_48m,univpll_d5,vdec_active,vdec_en_eng,vdec_larb1,vdec_vdec,venc_sel,venc_venc";
module_param(only, charp, 0);
static char *skip = "";
module_param(skip, charp, 0);

static const char *const providers[] = {
	"mediatek,mt6768-infracfg-ao", "mediatek,mt6768-topckgen",
	"mediatek,mt6768-apmixedsys",
};

static bool listed(const char *list, const char *name)
{
	char *copy = kstrdup(list, GFP_KERNEL), *p = copy, *tok;
	bool hit = false;

	while ((tok = strsep(&p, ",")))
		if (*tok && !strcmp(tok, name))
			hit = true;
	kfree(copy);
	return hit;
}

static int __init ck_init(void)
{
	int p, i, n = 0;

	for (p = 0; p < ARRAY_SIZE(providers); p++) {
		struct device_node *np = of_find_compatible_node(NULL, NULL, providers[p]);

		if (!np) {
			pr_warn("clk_keep: no provider %s\n", providers[p]);
			continue;
		}
		for (i = 0; i < 400; i++) {
			struct of_phandle_args a = { .np = np, .args_count = 1, .args = { i } };
			struct clk *c = of_clk_get_from_provider(&a);
			const char *nm;

			if (IS_ERR(c))
				continue;
			nm = clk_hw_get_name(__clk_get_hw(c));
			if (!listed(only, nm) || listed(skip, nm))
				continue;
			if (clk_prepare_enable(c))
				pr_warn("clk_keep: %s failed\n", nm);
			else
				n++;
		}
	}
	pr_info("clk_keep: claimed %d clocks\n", n);
	return 0;	/* stay loaded: the clocks stay enabled */
}
module_init(ck_init);
MODULE_LICENSE("GPL");
