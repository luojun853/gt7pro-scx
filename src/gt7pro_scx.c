// SPDX-License-Identifier: GPL-2.0-only
/*
 * gt7pro_scx - Realme GT7 Pro (RMX5010, 6.6.118) HMBIRD_OGKI / SCX enabler LKM
 * Scheme-A kernel-side enabler:
 *   1. kretprobe on of_find_node_opts_by_path -> virtual HMBIRD_OGKI DT node
 *      (for Stage-3 vendor_dlkm modules: oplus_bsp_game_opt, oplus_bsp_sched_ext,
 *       msm_drm, oplus_bsp_synaptics_tcm2).
 *   2. Initialize shadow_tick_timer_init() + shadow_tick_timer_init_flag = 1,
 *      then reconstruct /proc/hmbird_sched (all 38 entries verified against 6.6.118 Image).
 *   3. Patch Stage-1 vendor_boot modules (sched_walt & oplus_bsp_sched_assist):
 *      pre-validate originals -> populate hmbird_ops, sa_hmbird_ops, per-CPU hrq pointers
 *      -> synchronize_rcu() -> flip all hmbird_version_type caches to HMBIRD_OGKI_VERSION (2).
 */
#include "kabi_gt7pro.h"

#define TARGET_DT_PATH     "/soc/oplus,hmbird/version_type"
#define TARGET_DT_PATH_LEN 30
#define HMBIRD_PROC_PERM   0666
#define ARM64_INSN_PACIASP 0xd503233fU

static bool enabled = true;
static bool observe;
static unsigned int dt_hits;
static unsigned int proc_entries_created;
static bool shadow_tick_inited;
static bool walt_ops_patched;
static bool sa_ops_patched;
static unsigned int hrq_cpus_patched;
static unsigned int walt_ver_patched;
static unsigned int sa_ver_patched;

DEFINE_MODULE_PARAM(enabled, param_ops_bool, 0600);
DEFINE_MODULE_PARAM(observe, param_ops_bool, 0600);
DEFINE_MODULE_PARAM(dt_hits, param_ops_uint, 0444);
DEFINE_MODULE_PARAM(proc_entries_created, param_ops_uint, 0444);
DEFINE_MODULE_PARAM(shadow_tick_inited, param_ops_bool, 0444);
DEFINE_MODULE_PARAM(walt_ops_patched, param_ops_bool, 0444);
DEFINE_MODULE_PARAM(sa_ops_patched, param_ops_bool, 0444);
DEFINE_MODULE_PARAM(hrq_cpus_patched, param_ops_uint, 0444);
DEFINE_MODULE_PARAM(walt_ver_patched, param_ops_uint, 0444);
DEFINE_MODULE_PARAM(sa_ver_patched, param_ops_uint, 0444);

/* ---------------- 1. Virtual DT node kretprobe ---------------- */

static char virtual_prop_name[] = "type";
static char virtual_prop_val[]  = "HMBIRD_OGKI";

static struct property virtual_hmbird_prop = {
	.name   = virtual_prop_name,
	.length = sizeof(virtual_prop_val),
	.value  = virtual_prop_val,
	.next   = NULL,
};

static struct device_node virtual_hmbird_node = {
	.name       = "version_type",
	.phandle    = 0,
	.full_name  = TARGET_DT_PATH,
	.properties = &virtual_hmbird_prop,
};

/*
 * Returning non-zero from entry_handler prevents kretprobes from arming the
 * return instance, so of_find_node_ret() only runs on exact path matches.
 */
int of_find_node_entry(struct kretprobe_instance *ri, struct pt_regs *regs)
{
	const char *path = (const char *)regs->regs[0];
	char buf[TARGET_DT_PATH_LEN + 2];

	if (!READ_ONCE(enabled) || !path)
		return 1;

	if (copy_from_kernel_nofault(buf, path, TARGET_DT_PATH_LEN + 1) != 0)
		return 1;
	buf[TARGET_DT_PATH_LEN + 1] = '\0';

	if (strncmp(buf, TARGET_DT_PATH, TARGET_DT_PATH_LEN + 1) != 0)
		return 1;

	return 0;
}

int of_find_node_ret(struct kretprobe_instance *ri, struct pt_regs *regs)
{
	if (!READ_ONCE(enabled))
		return 0;

	if (regs->regs[0] == 0) {
		unsigned int hits = __atomic_add_fetch(&dt_hits, 1, __ATOMIC_RELAXED);
		regs->regs[0] = (u64)&virtual_hmbird_node;
		if (READ_ONCE(observe) && hits <= 32)
			pr_info("dt_hook: returned virtual HMBIRD_OGKI node (hits=%u)\n", hits);
	}
	return 0;
}

static struct kretprobe of_find_krp = {
	.kp.symbol_name = "of_find_node_opts_by_path",
	.entry_handler  = of_find_node_entry,
	.handler        = of_find_node_ret,
	.data_size      = 0,
	.maxactive      = 32,
};

static bool of_krp_registered;

/* ---------------- 2. Kallsyms helpers ---------------- */

static kallsyms_lookup_name_fn fn_kallsyms_lookup_name;
static kallsyms_on_each_symbol_fn fn_kallsyms_each;
static module_kallsyms_on_each_symbol_fn fn_mod_ksym_each;
static unsigned long kseg_text;
static unsigned long kseg_etext;
static unsigned long kseg_sdata;
static unsigned long kseg_end;

static inline bool addr_in_range(unsigned long addr, unsigned long start, unsigned long end)
{
	return addr >= start && addr < end;
}

static __nocfi __attribute__((noinline)) unsigned long lookup_sym(const char *name)
{
	return fn_kallsyms_lookup_name(name);
}

static __nocfi __attribute__((noinline)) int iter_vmlinux_syms(ksym_iter_cb_t cb, void *data)
{
	return fn_kallsyms_each(cb, data);
}

static __nocfi __attribute__((noinline)) int iter_mod_syms(const char *modname, ksym_iter_cb_t cb, void *data)
{
	return fn_mod_ksym_each(modname, cb, data);
}

static __nocfi __attribute__((noinline)) void call_shadow_tick_timer_init(shadow_tick_timer_init_fn fn)
{
	fn();
}

static __attribute__((noinline)) int resolve_kallsyms(void)
{
	struct kprobe kp;
	unsigned long lookup_addr, each_addr, mod_each_addr;
	int ret;

	for (size_t i = 0; i < sizeof(kp); i++)
		((u8 *)&kp)[i] = 0;
	kp.symbol_name = "kallsyms_lookup_name";

	ret = register_kprobe(&kp);
	if (ret < 0) {
		pr_err("register_kprobe(kallsyms_lookup_name) failed: %d\n", ret);
		return ret;
	}
	fn_kallsyms_lookup_name = (kallsyms_lookup_name_fn)kp.addr;
	lookup_addr = (unsigned long)kp.addr;
	unregister_kprobe(&kp);

	if (!fn_kallsyms_lookup_name)
		return -ENOENT;

	kseg_text  = lookup_sym("_text");
	kseg_etext = lookup_sym("_etext");
	kseg_sdata = lookup_sym("_sdata");
	kseg_end   = lookup_sym("_end");
	if (!kseg_text || !kseg_etext || !kseg_sdata || !kseg_end ||
	    !(kseg_text < kseg_etext && kseg_etext <= kseg_sdata && kseg_sdata < kseg_end)) {
		pr_err("invalid vmlinux segment bounds (_text=%px _etext=%px _sdata=%px _end=%px)\n",
		       (void *)kseg_text, (void *)kseg_etext,
		       (void *)kseg_sdata, (void *)kseg_end);
		return -ENOENT;
	}

	if (!addr_in_range(lookup_addr, kseg_text, kseg_etext)) {
		pr_err("kallsyms_lookup_name=%px outside [_text, _etext)\n", (void *)lookup_addr);
		return -EINVAL;
	}

	each_addr = lookup_sym("kallsyms_on_each_symbol");
	mod_each_addr = lookup_sym("module_kallsyms_on_each_symbol");
	if (!each_addr || !mod_each_addr)
		return -ENOENT;

	if (!addr_in_range(each_addr, kseg_text, kseg_etext) ||
	    !addr_in_range(mod_each_addr, kseg_text, kseg_etext)) {
		pr_err("kallsyms iterators outside [_text, _etext) (each=%px mod_each=%px)\n",
		       (void *)each_addr, (void *)mod_each_addr);
		return -EINVAL;
	}

	fn_kallsyms_each = (kallsyms_on_each_symbol_fn)each_addr;
	fn_mod_ksym_each = (module_kallsyms_on_each_symbol_fn)mod_each_addr;
	return 0;
}

/* ---------------- 3. vmlinux procfs & shadow_tick table ---------------- */

enum proc_parent_id {
	DIR_ROOT = 0,
	DIR_SLIM_WALT,
	DIR_SLIM_FREQ_GOV,
};

struct hmbird_proc_spec {
	const char *entry_name;
	enum proc_parent_id parent;
	const char *ops_sym;
	const char *data_sym;
};

static const struct hmbird_proc_spec proc_specs[] = {
	{ "scx_enable",             DIR_ROOT,          "scx_enable_proc_ops",                     "scx_enable" },
	{ "partial_ctrl",           DIR_ROOT,          "hmbird_common_proc_ops",                  "partial_enable" },
	{ "cpuctrl_high",           DIR_ROOT,          "hmbird_common_proc_ops",                  "cpuctrl_high_ratio" },
	{ "cpuctrl_low",            DIR_ROOT,          "hmbird_common_proc_ops",                  "cpuctrl_low_ratio" },
	{ "slim_stats",             DIR_ROOT,          "hmbird_common_proc_ops",                  "slim_stats" },
	{ "hmbirdcore_debug",       DIR_ROOT,          "hmbird_common_proc_ops",                  "hmbirdcore_debug" },
	{ "slim_for_app",           DIR_ROOT,          "hmbird_common_proc_ops",                  "slim_for_app" },
	{ "misfit_ds",              DIR_ROOT,          "hmbird_common_proc_ops",                  "misfit_ds" },
	{ "scx_shadow_tick_enable", DIR_ROOT,          "hmbird_common_proc_ops",                  "highres_tick_ctrl" },
	{ "highres_tick_ctrl_dbg",  DIR_ROOT,          "hmbird_common_proc_ops",                  "highres_tick_ctrl_dbg" },
	{ "cpu7_tl",                DIR_ROOT,          "hmbird_common_proc_ops",                  "cpu7_tl" },
	{ "cpu_cluster_masks",      DIR_ROOT,          "cpu_cluster_masks_proc_ops",              "cpu_cluster_masks" },
	{ "save_gov",               DIR_ROOT,          "save_gov_proc_ops",                       "save_gov" },
	{ "heartbeat",              DIR_ROOT,          "hmbird_common_proc_ops",                  "heartbeat" },
	{ "heartbeat_enable",       DIR_ROOT,          "hmbird_common_proc_ops",                  "heartbeat_enable" },
	{ "watchdog_enable",        DIR_ROOT,          "hmbird_common_proc_ops",                  "watchdog_enable" },
	{ "isolate_ctrl",           DIR_ROOT,          "hmbird_common_proc_ops",                  "isolate_ctrl" },
	{ "parctrl_high_ratio",     DIR_ROOT,          "hmbird_common_proc_ops",                  "parctrl_high_ratio" },
	{ "parctrl_low_ratio",      DIR_ROOT,          "hmbird_common_proc_ops",                  "parctrl_low_ratio" },
	{ "isoctrl_high_ratio",     DIR_ROOT,          "hmbird_common_proc_ops",                  "isoctrl_high_ratio" },
	{ "isoctrl_low_ratio",      DIR_ROOT,          "hmbird_common_proc_ops",                  "isoctrl_low_ratio" },
	{ "iso_free_rescue",        DIR_ROOT,          "hmbird_common_proc_ops",                  "iso_free_rescue" },
	{ "parctrl_high_ratio_l",   DIR_ROOT,          "hmbird_common_proc_ops",                  "parctrl_high_ratio_l" },
	{ "parctrl_low_ratio_l",    DIR_ROOT,          "hmbird_common_proc_ops",                  "parctrl_low_ratio_l" },
	{ "hmbird_stats",           DIR_ROOT,          "hmbird_stats_proc_ops",                   NULL },
	{ "yield_opt",              DIR_ROOT,          "yield_opt_proc_ops",                      "yield_opt_params" },
	{ "boost_policy",           DIR_ROOT,          "boost_policy_proc_ops",                   "boost_policy_params" },
	{ "tick_hit",               DIR_ROOT,          "tick_hit_proc_ops",                       "tick_hit_params" },
	{ "hmbird_preempt_policy",  DIR_ROOT,          "hmbird_common_proc_ops",                  "hmbird_preempt_policy" },
	{ "light_preiod_thres",     DIR_ROOT,          "hmbird_common_proc_ops",                  "light_preiod_thres" },
	{ "slim_walt_ctrl",         DIR_SLIM_WALT,     "slim_walt_ctrl_proc_ops",                 "slim_walt_ctrl" },
	{ "slim_walt_dump",         DIR_SLIM_WALT,     "hmbird_common_proc_ops",                  "slim_walt_dump" },
	{ "slim_walt_policy",       DIR_SLIM_WALT,     "hmbird_common_proc_ops",                  "slim_walt_policy" },
	{ "frame_per_sec",          DIR_SLIM_WALT,     "sched_ravg_window_frame_per_sec_proc_ops","sched_ravg_window_frame_per_sec" },
	{ "slim_gov_debug",         DIR_SLIM_FREQ_GOV, "hmbird_common_proc_ops",                  "slim_gov_debug" },
	{ "scx_gov_ctrl",           DIR_SLIM_FREQ_GOV, "hmbird_common_proc_ops",                  "scx_gov_ctrl" },
	{ "cluster_separate",       DIR_ROOT,          "hmbird_common_proc_ops",                  "cluster_separate" },
	{ "uclamp_ctrl",            DIR_ROOT,          "hmbird_common_proc_ops",                  "uclamp_ctrl" },
};

struct vmlinux_sym_ctx {
	unsigned long text;
	unsigned long etext;
	unsigned long sdata;
	unsigned long kend;
	unsigned long ops_addrs[ARRAY_SIZE(proc_specs)];
	unsigned long data_addrs[ARRAY_SIZE(proc_specs)];
	unsigned long shadow_tick_init_fn;
	unsigned long shadow_tick_flag_addr;
	unsigned long vm_hmbird_ver_addr;
	unsigned long scx_enable_addr;
	unsigned long highres_tick_ctrl_addr;
	unsigned long runqueues_addr;
	unsigned long hmbird_module_loaded_addr;
};

struct watchdog_sym_ctx {
	unsigned long sdata;
	unsigned long kend;
	unsigned long addr;
};

/*
 * All target vmlinux symbols except watchdog_enable are unique in vmlinux
 * (watchdog_enable collides between a static .text function and the writable
 * .bss variable in [_sdata, _end)). Scan until we hit the writable variable
 * and return 1 immediately to stop kallsyms_on_each_symbol() early.
 */
int vmlinux_ksym_collect_cb(void *data, const char *name, unsigned long addr)
{
	struct watchdog_sym_ctx *ctx = (struct watchdog_sym_ctx *)data;

	if (!name || !addr_in_range(addr, ctx->sdata, ctx->kend))
		return 0;

	if (strcmp(name, "watchdog_enable") == 0) {
		ctx->addr = addr;
		return 1;
	}
	return 0;
}

/* ---------------- 4. Stage-1 vendor_boot module patching ---------------- */

struct mod_collect_ctx {
	unsigned long hmbird_ver_addrs[16];
	unsigned int hmbird_ver_cnt;
	bool ver_overflow;
	unsigned long hmbird_ops_addr;
	unsigned long sa_hmbird_ops_addr;
	unsigned long walt_rq_addr;
};

int mod_ksym_collect_cb(void *data, const char *name, unsigned long addr)
{
	struct mod_collect_ctx *ctx = (struct mod_collect_ctx *)data;

	if (!name || !addr)
		return 0;

	if (strcmp(name, "hmbird_version_type") == 0) {
		if (ctx->hmbird_ver_cnt < ARRAY_SIZE(ctx->hmbird_ver_addrs))
			ctx->hmbird_ver_addrs[ctx->hmbird_ver_cnt++] = addr;
		else
			ctx->ver_overflow = true;
	} else if (strcmp(name, "hmbird_ops") == 0 && !ctx->hmbird_ops_addr) {
		ctx->hmbird_ops_addr = addr;
	} else if (strcmp(name, "sa_hmbird_ops") == 0 && !ctx->sa_hmbird_ops_addr) {
		ctx->sa_hmbird_ops_addr = addr;
	} else if (strcmp(name, "walt_rq") == 0 && !ctx->walt_rq_addr) {
		ctx->walt_rq_addr = addr;
	}
	return 0;
}

struct vendor_patch_plan {
	struct mod_collect_ctx walt_ctx;
	struct mod_collect_ctx sa_ctx;
	u64 canonical_ops;
	u64 walt_ops_cur;
	u64 sa_ops_cur;
	u64 cpu_hrq[32];
	u64 cpu_wrq[32];
	u32 cpu_mask;
};

static struct vmlinux_sym_ctx g_vctx;
static struct vendor_patch_plan g_vplan;
static bool we_created_procfs;
static bool we_patched_vm_ver;
static u32 orig_vm_hmbird_ver;

static __attribute__((noinline)) int resolve_and_validate_vmlinux(u32 *out_vm_ver)
{
	struct watchdog_sym_ctx wd_ctx;
	unsigned long common_ops_addr;
	u32 vm_ver = 0, hml = 0, st_insn = 0;
	size_t i;

	for (i = 0; i < sizeof(g_vctx); i++)
		((u8 *)&g_vctx)[i] = 0;

	g_vctx.text  = kseg_text;
	g_vctx.etext = kseg_etext;
	g_vctx.sdata = kseg_sdata;
	g_vctx.kend  = kseg_end;
	if (!g_vctx.text || !g_vctx.etext || !g_vctx.sdata || !g_vctx.kend ||
	    !(g_vctx.text < g_vctx.etext && g_vctx.etext <= g_vctx.sdata && g_vctx.sdata < g_vctx.kend)) {
		pr_err("invalid vmlinux segment bounds\n");
		return -ENOENT;
	}

	/* Resolve unique core vmlinux symbols directly via lookup_sym() */
	g_vctx.shadow_tick_init_fn       = lookup_sym("shadow_tick_timer_init");
	g_vctx.shadow_tick_flag_addr     = lookup_sym("shadow_tick_timer_init_flag");
	g_vctx.vm_hmbird_ver_addr        = lookup_sym("hmbird_version_type");
	g_vctx.hmbird_module_loaded_addr = lookup_sym("hmbird_module_loaded");
	g_vctx.runqueues_addr            = lookup_sym("runqueues");

	/* Resolve hmbird_common_proc_ops ONCE and reuse across all 28 entries */
	common_ops_addr = lookup_sym("hmbird_common_proc_ops");
	if (!common_ops_addr) {
		pr_err("missing vmlinux symbol hmbird_common_proc_ops\n");
		return -ENOENT;
	}
	if (!addr_in_range(common_ops_addr, g_vctx.etext, g_vctx.kend)) {
		pr_err("hmbird_common_proc_ops=%px outside [_etext, _end)\n",
		       (void *)common_ops_addr);
		return -EINVAL;
	}

	/* Resolve colliding watchdog_enable inside [_sdata, _end) with early exit */
	wd_ctx.sdata = g_vctx.sdata;
	wd_ctx.kend  = g_vctx.kend;
	wd_ctx.addr  = 0;
	iter_vmlinux_syms(vmlinux_ksym_collect_cb, &wd_ctx);

	for (i = 0; i < ARRAY_SIZE(proc_specs); i++) {
		unsigned long ops_addr;

		if (strcmp(proc_specs[i].ops_sym, "hmbird_common_proc_ops") == 0)
			ops_addr = common_ops_addr;
		else
			ops_addr = lookup_sym(proc_specs[i].ops_sym);

		if (!ops_addr) {
			pr_err("missing vmlinux proc ops %s for %s\n",
			       proc_specs[i].ops_sym, proc_specs[i].entry_name);
			return -ENOENT;
		}
		if (!addr_in_range(ops_addr, g_vctx.etext, g_vctx.kend)) {
			pr_err("vmlinux proc ops %s=%px outside [_etext, _end)\n",
			       proc_specs[i].ops_sym, (void *)ops_addr);
			return -EINVAL;
		}
		g_vctx.ops_addrs[i] = ops_addr;

		if (proc_specs[i].data_sym) {
			unsigned long data_addr;

			if (strcmp(proc_specs[i].data_sym, "watchdog_enable") == 0)
				data_addr = wd_ctx.addr;
			else
				data_addr = lookup_sym(proc_specs[i].data_sym);

			if (!data_addr) {
				pr_err("missing vmlinux proc data %s for %s\n",
				       proc_specs[i].data_sym, proc_specs[i].entry_name);
				return -ENOENT;
			}
			if (!addr_in_range(data_addr, g_vctx.sdata, g_vctx.kend)) {
				pr_err("vmlinux proc data %s=%px outside [_sdata, _end)\n",
				       proc_specs[i].data_sym, (void *)data_addr);
				return -EINVAL;
			}
			g_vctx.data_addrs[i] = data_addr;
			if (strcmp(proc_specs[i].data_sym, "scx_enable") == 0)
				g_vctx.scx_enable_addr = data_addr;
			else if (strcmp(proc_specs[i].data_sym, "highres_tick_ctrl") == 0)
				g_vctx.highres_tick_ctrl_addr = data_addr;
		}
	}

	if (!g_vctx.vm_hmbird_ver_addr || !g_vctx.shadow_tick_init_fn ||
	    !g_vctx.shadow_tick_flag_addr || !g_vctx.scx_enable_addr ||
	    !g_vctx.highres_tick_ctrl_addr ||
	    !g_vctx.runqueues_addr || !g_vctx.hmbird_module_loaded_addr) {
		pr_err("missing core vmlinux symbols\n");
		return -ENOENT;
	}

	if (!addr_in_range(g_vctx.shadow_tick_init_fn, g_vctx.text, g_vctx.etext)) {
		pr_err("shadow_tick_timer_init=%px outside [_text, _etext)\n",
		       (void *)g_vctx.shadow_tick_init_fn);
		return -EINVAL;
	}
	if (!addr_in_range(g_vctx.shadow_tick_flag_addr, g_vctx.sdata, g_vctx.kend) ||
	    !addr_in_range(g_vctx.vm_hmbird_ver_addr, g_vctx.sdata, g_vctx.kend) ||
	    !addr_in_range(g_vctx.hmbird_module_loaded_addr, g_vctx.sdata, g_vctx.kend) ||
	    !addr_in_range(g_vctx.scx_enable_addr, g_vctx.sdata, g_vctx.kend) ||
	    !addr_in_range(g_vctx.highres_tick_ctrl_addr, g_vctx.sdata, g_vctx.kend)) {
		pr_err("vmlinux writable target outside [_sdata, _end) (st_flag=%px vm_ver=%px hml=%px)\n",
		       (void *)g_vctx.shadow_tick_flag_addr,
		       (void *)g_vctx.vm_hmbird_ver_addr,
		       (void *)g_vctx.hmbird_module_loaded_addr);
		return -EINVAL;
	}
	if (!addr_in_range(g_vctx.runqueues_addr, g_vctx.etext, g_vctx.kend)) {
		pr_err("runqueues=%px outside [_etext, _end)\n",
		       (void *)g_vctx.runqueues_addr);
		return -EINVAL;
	}

	if (copy_from_kernel_nofault(&st_insn, (const void *)g_vctx.shadow_tick_init_fn,
				     sizeof(st_insn)) != 0) {
		pr_err("fault reading shadow_tick_timer_init=%px prologue\n",
		       (void *)g_vctx.shadow_tick_init_fn);
		return -EFAULT;
	}
	pr_info("shadow_tick_timer_init=%px insn=0x%08x\n",
		(void *)g_vctx.shadow_tick_init_fn, st_insn);
	if (st_insn != ARM64_INSN_PACIASP) {
		pr_err("unexpected shadow_tick_timer_init=%px insn=0x%08x (expected 0x%08x)\n",
		       (void *)g_vctx.shadow_tick_init_fn, st_insn, ARM64_INSN_PACIASP);
		return -EINVAL;
	}

	if (copy_from_kernel_nofault(&hml, (const void *)g_vctx.hmbird_module_loaded_addr, sizeof(hml)) != 0 ||
	    hml != 1) {
		pr_err("hmbird_module_loaded=%u (expected 1); kernel does not have OGKI ready\n", hml);
		return -EINVAL;
	}

	if (copy_from_kernel_nofault(&vm_ver, (const void *)g_vctx.vm_hmbird_ver_addr, sizeof(vm_ver)) != 0)
		return -EFAULT;

	if (vm_ver != HMBIRD_OGKI_VERSION &&
	    vm_ver != HMBIRD_UNKNOW_VERSION &&
	    vm_ver != HMBIRD_UNINIT) {
		pr_err("unexpected vmlinux hmbird_version_type=%u\n", vm_ver);
		return -EINVAL;
	}

	*out_vm_ver = vm_ver;
	return 0;
}

static __attribute__((noinline)) int setup_vmlinux_control_plane(u32 vm_ver)
{
	struct proc_dir_entry *dirs[3] = { NULL, NULL, NULL };
	u32 highres_ctrl = 0;
	u8 st_flag = 0;
	size_t i;

	if (vm_ver == HMBIRD_OGKI_VERSION) {
		pr_info("vmlinux already HMBIRD_OGKI_VERSION; skipping procfs/shadow_tick rebuild\n");
		return 0;
	}
	orig_vm_hmbird_ver = vm_ver;

	/*
	 * Verify highres_tick_ctrl == 0 and initialize per_cpu(stt) BEFORE
	 * exposing /proc/hmbird_sched so sched_switch_handler() can never
	 * observe highres_tick_ctrl != 0 against uninitialized hrtimers.
	 */
	if (copy_from_kernel_nofault(&highres_ctrl,
				     (const void *)g_vctx.highres_tick_ctrl_addr,
				     sizeof(highres_ctrl)) != 0)
		return -EFAULT;
	if (highres_ctrl != 0) {
		pr_err("unexpected highres_tick_ctrl=%u before shadow_tick init; aborting\n",
		       highres_ctrl);
		return -EINVAL;
	}

	if (copy_from_kernel_nofault(&st_flag,
				     (const void *)g_vctx.shadow_tick_flag_addr,
				     sizeof(st_flag)) != 0)
		return -EFAULT;

	if (st_flag == 0) {
		u32 st_insn = 0;

		if (!addr_in_range(g_vctx.shadow_tick_init_fn, g_vctx.text, g_vctx.etext) ||
		    copy_from_kernel_nofault(&st_insn, (const void *)g_vctx.shadow_tick_init_fn,
					     sizeof(st_insn)) != 0 ||
		    st_insn != ARM64_INSN_PACIASP) {
			pr_err("refusing direct call to shadow_tick_timer_init=%px insn=0x%08x\n",
			       (void *)g_vctx.shadow_tick_init_fn, st_insn);
			return -EINVAL;
		}
		call_shadow_tick_timer_init((shadow_tick_timer_init_fn)g_vctx.shadow_tick_init_fn);
		smp_wmb();
		WRITE_ONCE(*(u8 *)g_vctx.shadow_tick_flag_addr, 1);
		WRITE_ONCE(shadow_tick_inited, true);
	}

	dirs[DIR_ROOT] = proc_mkdir("hmbird_sched", NULL);
	if (!dirs[DIR_ROOT])
		return -ENOMEM;

	dirs[DIR_SLIM_WALT] = proc_mkdir("slim_walt", dirs[DIR_ROOT]);
	if (!dirs[DIR_SLIM_WALT])
		goto err_proc;

	dirs[DIR_SLIM_FREQ_GOV] = proc_mkdir("slim_freq_gov", dirs[DIR_ROOT]);
	if (!dirs[DIR_SLIM_FREQ_GOV])
		goto err_proc;

	for (i = 0; i < ARRAY_SIZE(proc_specs); i++) {
		if (!proc_create_data(proc_specs[i].entry_name,
				      HMBIRD_PROC_PERM,
				      dirs[proc_specs[i].parent],
				      (const struct proc_ops *)g_vctx.ops_addrs[i],
				      (void *)g_vctx.data_addrs[i])) {
			pr_err("proc_create_data(%s) failed\n", proc_specs[i].entry_name);
			goto err_proc;
		}
		WRITE_ONCE(proc_entries_created, READ_ONCE(proc_entries_created) + 1);
	}
	we_created_procfs = true;

	smp_wmb();
	WRITE_ONCE(*(u32 *)g_vctx.vm_hmbird_ver_addr, HMBIRD_OGKI_VERSION);
	we_patched_vm_ver = true;
	return 0;

err_proc:
	/* Keep shadow_tick_timer_init_flag intact (never zero per_cpu(stt) flag) */
	remove_proc_subtree("hmbird_sched", NULL);
	WRITE_ONCE(proc_entries_created, 0);
	we_created_procfs = false;
	return -ENOMEM;
}

static bool is_valid_cpu_ops(u64 ptr, const u64 cpu_ops[32], u32 cpu_mask)
{
	int c;

	if (!ptr)
		return false;
	for (c = 0; c < 32; c++) {
		if ((cpu_mask & (1U << c)) && cpu_ops[c] == ptr)
			return true;
	}
	return false;
}

/* Phase A (read-only): Resolve and validate Stage-1 vendor_boot module targets */
static __attribute__((noinline)) int validate_vendor_boot_modules(void)
{
	static u64 cpu_ops[32];
	int cpu;
	unsigned int i;

	for (size_t k = 0; k < sizeof(g_vplan); k++)
		((u8 *)&g_vplan)[k] = 0;
	for (cpu = 0; cpu < 32; cpu++)
		cpu_ops[cpu] = 0;

	iter_mod_syms("sched_walt", mod_ksym_collect_cb, &g_vplan.walt_ctx);
	iter_mod_syms("oplus_bsp_sched_assist", mod_ksym_collect_cb, &g_vplan.sa_ctx);

	if (g_vplan.walt_ctx.ver_overflow || g_vplan.sa_ctx.ver_overflow) {
		pr_err("hmbird_version_type symbol table overflow (walt_overflow=%d sa_overflow=%d max=%zu)\n",
		       (int)g_vplan.walt_ctx.ver_overflow,
		       (int)g_vplan.sa_ctx.ver_overflow,
		       ARRAY_SIZE(g_vplan.walt_ctx.hmbird_ver_addrs));
		return -EOVERFLOW;
	}

	if (!g_vplan.walt_ctx.hmbird_ops_addr || !g_vplan.walt_ctx.walt_rq_addr ||
	    g_vplan.walt_ctx.hmbird_ver_cnt == 0) {
		pr_err("sched_walt symbols incomplete (ops=%px wrq=%px ver_cnt=%u)\n",
		       (void *)g_vplan.walt_ctx.hmbird_ops_addr,
		       (void *)g_vplan.walt_ctx.walt_rq_addr,
		       g_vplan.walt_ctx.hmbird_ver_cnt);
		return -ENOENT;
	}
	if (!g_vplan.sa_ctx.sa_hmbird_ops_addr || g_vplan.sa_ctx.hmbird_ver_cnt == 0) {
		pr_err("oplus_bsp_sched_assist symbols incomplete (sa_ops=%px ver_cnt=%u)\n",
		       (void *)g_vplan.sa_ctx.sa_hmbird_ops_addr,
		       g_vplan.sa_ctx.hmbird_ver_cnt);
		return -ENOENT;
	}

	/* Validate ALL original values BEFORE registering probes or writing a single byte */
	for (cpu = 0; cpu < 32; cpu++) {
		unsigned long rq_addr, wrq_addr;
		u64 ops_p = 0, hrq_p = 0, cur_sum_p = 0, cur_win_p = 0;
		u32 wrq_win = 0;

		if (!cpu_present(cpu))
			continue;

		rq_addr  = g_vctx.runqueues_addr + __per_cpu_offset[cpu];
		wrq_addr = g_vplan.walt_ctx.walt_rq_addr + __per_cpu_offset[cpu];

		if (copy_from_kernel_nofault(&ops_p, (const void *)(rq_addr + RQ_OFF_HMBIRD_OPS), sizeof(ops_p)) != 0 ||
		    copy_from_kernel_nofault(&hrq_p, (const void *)(rq_addr + RQ_OFF_HMBIRD_RQ), sizeof(hrq_p)) != 0 ||
		    !ops_p || !hrq_p) {
			pr_err("cpu%d invalid rq hmbird ptrs (ops=%px hrq=%px)\n",
			       cpu, (void *)ops_p, (void *)hrq_p);
			return -EINVAL;
		}
		if (!g_vplan.canonical_ops)
			g_vplan.canonical_ops = ops_p;

		if (copy_from_kernel_nofault(&cur_sum_p, (const void *)(hrq_p + HRQ_OFF_PREV_RUNNABLE_SUM_FIXED), sizeof(cur_sum_p)) != 0 ||
		    copy_from_kernel_nofault(&cur_win_p, (const void *)(hrq_p + HRQ_OFF_PREV_WINDOW_SIZE), sizeof(cur_win_p)) != 0 ||
		    copy_from_kernel_nofault(&wrq_win, (const void *)(wrq_addr + WRQ_OFF_PREV_WINDOW_SIZE), sizeof(wrq_win)) != 0) {
			pr_err("cpu%d fault reading hrq/wrq fields\n", cpu);
			return -EFAULT;
		}

		if (wrq_win == 0 || wrq_win > 100000000U) {
			pr_err("cpu%d unexpected wrq->prev_window_size=%u; aborting\n", cpu, wrq_win);
			return -EINVAL;
		}
		if ((cur_sum_p != 0 && cur_sum_p != wrq_addr + WRQ_OFF_PREV_RUNNABLE_SUM_FIXED) ||
		    (cur_win_p != 0 && cur_win_p != wrq_addr + WRQ_OFF_PREV_WINDOW_SIZE)) {
			pr_err("cpu%d unexpected hrq ptrs (sum=%px win=%px)\n",
			       cpu, (void *)cur_sum_p, (void *)cur_win_p);
			return -EINVAL;
		}

		cpu_ops[cpu] = ops_p;
		g_vplan.cpu_hrq[cpu] = hrq_p;
		g_vplan.cpu_wrq[cpu] = wrq_addr;
		g_vplan.cpu_mask |= (1U << cpu);
	}

	if (!g_vplan.canonical_ops || g_vplan.cpu_mask == 0)
		return -EINVAL;

	if (copy_from_kernel_nofault(&g_vplan.walt_ops_cur, (const void *)g_vplan.walt_ctx.hmbird_ops_addr, sizeof(g_vplan.walt_ops_cur)) != 0 ||
	    copy_from_kernel_nofault(&g_vplan.sa_ops_cur, (const void *)g_vplan.sa_ctx.sa_hmbird_ops_addr, sizeof(g_vplan.sa_ops_cur)) != 0)
		return -EFAULT;

	if (g_vplan.walt_ops_cur != 0 && !is_valid_cpu_ops(g_vplan.walt_ops_cur, cpu_ops, g_vplan.cpu_mask)) {
		pr_err("unexpected sched_walt:hmbird_ops=%px\n", (void *)g_vplan.walt_ops_cur);
		return -EINVAL;
	}
	if (g_vplan.sa_ops_cur != 0 && !is_valid_cpu_ops(g_vplan.sa_ops_cur, cpu_ops, g_vplan.cpu_mask)) {
		pr_err("unexpected sched_assist:sa_hmbird_ops=%px\n", (void *)g_vplan.sa_ops_cur);
		return -EINVAL;
	}

	for (i = 0; i < g_vplan.walt_ctx.hmbird_ver_cnt; i++) {
		u32 v = 0;
		if (copy_from_kernel_nofault(&v, (const void *)g_vplan.walt_ctx.hmbird_ver_addrs[i], sizeof(v)) != 0)
			return -EFAULT;
		if (v != HMBIRD_UNINIT && v != HMBIRD_UNKNOW_VERSION && v != HMBIRD_OGKI_VERSION) {
			pr_err("unexpected sched_walt hmbird_version_type[%u]=%u\n", i, v);
			return -EINVAL;
		}
	}
	for (i = 0; i < g_vplan.sa_ctx.hmbird_ver_cnt; i++) {
		u32 v = 0;
		if (copy_from_kernel_nofault(&v, (const void *)g_vplan.sa_ctx.hmbird_ver_addrs[i], sizeof(v)) != 0)
			return -EFAULT;
		if (v != HMBIRD_UNINIT && v != HMBIRD_UNKNOW_VERSION && v != HMBIRD_OGKI_VERSION) {
			pr_err("unexpected sched_assist hmbird_version_type[%u]=%u\n", i, v);
			return -EINVAL;
		}
	}

	return 0;
}

/* Phase B & C: Apply pre-validated vendor_boot module patches */
static __attribute__((noinline)) int apply_vendor_boot_patches(void)
{
	int cpu;
	unsigned int i;

	if (!g_vplan.canonical_ops || g_vplan.cpu_mask == 0)
		return -EINVAL;

	/* Phase B: Populate all pointers FIRST */
	if (g_vplan.walt_ops_cur == 0 &&
	    READ_ONCE(*(u64 *)g_vplan.walt_ctx.hmbird_ops_addr) == 0) {
		WRITE_ONCE(*(u64 *)g_vplan.walt_ctx.hmbird_ops_addr, g_vplan.canonical_ops);
		WRITE_ONCE(walt_ops_patched, true);
	}
	if (g_vplan.sa_ops_cur == 0 &&
	    READ_ONCE(*(u64 *)g_vplan.sa_ctx.sa_hmbird_ops_addr) == 0) {
		WRITE_ONCE(*(u64 *)g_vplan.sa_ctx.sa_hmbird_ops_addr, g_vplan.canonical_ops);
		WRITE_ONCE(sa_ops_patched, true);
	}
	for (cpu = 0; cpu < 32; cpu++) {
		if (!(g_vplan.cpu_mask & (1U << cpu)))
			continue;
		u64 target_sum = g_vplan.cpu_wrq[cpu] + WRQ_OFF_PREV_RUNNABLE_SUM_FIXED;
		u64 target_win = g_vplan.cpu_wrq[cpu] + WRQ_OFF_PREV_WINDOW_SIZE;
		u64 *p_sum = (u64 *)(g_vplan.cpu_hrq[cpu] + HRQ_OFF_PREV_RUNNABLE_SUM_FIXED);
		u64 *p_win = (u64 *)(g_vplan.cpu_hrq[cpu] + HRQ_OFF_PREV_WINDOW_SIZE);

		if (READ_ONCE(*p_sum) == 0 || READ_ONCE(*p_win) == 0) {
			/*
			 * get_hmbird_cpu_util() checks prev_runnable_sum_fixed (+0xb0)
			 * for NULL and then unconditionally dereferences
			 * prev_window_size (+0xb8). Publish *p_win BEFORE *p_sum.
			 */
			WRITE_ONCE(*p_win, target_win);
			smp_wmb();
			WRITE_ONCE(*p_sum, target_sum);
			WRITE_ONCE(hrq_cpus_patched, READ_ONCE(hrq_cpus_patched) + 1);
		}
	}

	/*
	 * Phase C: Enforce a full RCU grace period (asymmetric memory barrier
	 * across all online CPUs) BEFORE publishing HMBIRD_OGKI_VERSION, since
	 * stock sched_walt / oplus_bsp_sched_assist readers lack smp_rmb().
	 */
	smp_wmb();
	synchronize_rcu();

	for (i = 0; i < g_vplan.walt_ctx.hmbird_ver_cnt; i++) {
		u32 *vp = (u32 *)g_vplan.walt_ctx.hmbird_ver_addrs[i];
		if (READ_ONCE(*vp) != HMBIRD_OGKI_VERSION) {
			WRITE_ONCE(*vp, HMBIRD_OGKI_VERSION);
			WRITE_ONCE(walt_ver_patched, READ_ONCE(walt_ver_patched) + 1);
		}
	}
	for (i = 0; i < g_vplan.sa_ctx.hmbird_ver_cnt; i++) {
		u32 *vp = (u32 *)g_vplan.sa_ctx.hmbird_ver_addrs[i];
		if (READ_ONCE(*vp) != HMBIRD_OGKI_VERSION) {
			WRITE_ONCE(*vp, HMBIRD_OGKI_VERSION);
			WRITE_ONCE(sa_ver_patched, READ_ONCE(sa_ver_patched) + 1);
		}
	}

	pr_info("patched vendor_boot modules: walt_ops=%d sa_ops=%d hrq_cpus=%u walt_ver=%u sa_ver=%u\n",
		(int)walt_ops_patched, (int)sa_ops_patched,
		READ_ONCE(hrq_cpus_patched),
		READ_ONCE(walt_ver_patched),
		READ_ONCE(sa_ver_patched));
	return 0;
}

int __init init_module(void)
{
	u32 vm_ver = 0;
	int ret;

	pr_info("init_module start (enabled=%d observe=%d)\n",
		(int)enabled, (int)observe);

	ret = resolve_kallsyms();
	if (ret)
		return ret;

	/*
	 * Run all read-only resolution and validation (vmlinux + vendor_boot
	 * Phase A) BEFORE registering the kretprobe or mutating any kernel state.
	 */
	ret = resolve_and_validate_vmlinux(&vm_ver);
	if (ret < 0)
		return ret;

	ret = validate_vendor_boot_modules();
	if (ret < 0)
		return ret;

	ret = register_kretprobe(&of_find_krp);
	if (ret < 0) {
		pr_err("register_kretprobe(of_find_node_opts_by_path) failed: %d\n", ret);
		return ret;
	}
	of_krp_registered = true;

	if (!READ_ONCE(enabled)) {
		pr_info("enabled=0 (dry-run): read-only validation passed and kretprobe registered; skipping vmlinux/vendor_boot mutations\n");
		return 0;
	}

	ret = setup_vmlinux_control_plane(vm_ver);
	if (ret < 0)
		goto err_rollback;

	ret = apply_vendor_boot_patches();
	if (ret < 0)
		goto err_rollback;

	pr_info("HMBIRD_OGKI runtime enablement complete (proc=%u st=%d hrq=%u walt_ver=%u sa_ver=%u)\n",
		READ_ONCE(proc_entries_created),
		(int)READ_ONCE(shadow_tick_inited),
		READ_ONCE(hrq_cpus_patched),
		READ_ONCE(walt_ver_patched),
		READ_ONCE(sa_ver_patched));
	return 0;

err_rollback:
	/* Always unregister kretprobe FIRST before restoring procfs or vmlinux state */
	if (of_krp_registered) {
		unregister_kretprobe(&of_find_krp);
		of_krp_registered = false;
	}
	if (we_created_procfs) {
		remove_proc_subtree("hmbird_sched", NULL);
		WRITE_ONCE(proc_entries_created, 0);
		we_created_procfs = false;
	}
	/*
	 * Independently restore vm_hmbird_ver_addr whenever we modified it,
	 * but NEVER zero shadow_tick_timer_init_flag: per_cpu(stt) is permanent
	 * and concurrent nohz idle hrtimer_cancel() makes re-running
	 * shadow_tick_timer_init() unsafe.
	 */
	if (we_patched_vm_ver && g_vctx.vm_hmbird_ver_addr) {
		WRITE_ONCE(*(u32 *)g_vctx.vm_hmbird_ver_addr, orig_vm_hmbird_ver);
		we_patched_vm_ver = false;
	}
	return ret;
}

void __exit cleanup_module(void)
{
	int scx_en = 1;
	bool scx_en_ok = false;

	/*
	 * Controlled-debugging unload only: delayed callers (e.g. syna_dev_isr,
	 * rt_info_show) invoke of_find_node_opts_by_path after boot, and under
	 * CONFIG_PREEMPT=y a preempted reader holding &virtual_hmbird_node is
	 * not awaited by unregister_kretprobe(). Production deployments keep
	 * this LKM resident until reboot; rmmod is for controlled debug only.
	 */
	pr_warn("cleanup_module: rmmod is for controlled debugging only; keep resident in production\n");

	if (of_krp_registered) {
		unregister_kretprobe(&of_find_krp);
		of_krp_registered = false;
	}

	if (g_vctx.scx_enable_addr &&
	    copy_from_kernel_nofault(&scx_en, (const void *)g_vctx.scx_enable_addr, sizeof(scx_en)) == 0)
		scx_en_ok = true;

	/*
	 * Note: WALT/SA pointers target permanent vmlinux/walt_rq structures (never
	 * memory inside this LKM), so leaving them valid avoids any SMP NULL-deref
	 * race on unload. Only remove procfs when SCX is verified inactive, and
	 * restore vm_hmbird_ver_addr (while keeping shadow_tick_timer_init_flag
	 * intact) so a subsequent insmod rebuilds /proc/hmbird_sched without
	 * re-running shadow_tick_timer_init().
	 */
	if (we_created_procfs && scx_en_ok && scx_en == 0) {
		remove_proc_subtree("hmbird_sched", NULL);
		we_created_procfs = false;
		if (we_patched_vm_ver && g_vctx.vm_hmbird_ver_addr) {
			WRITE_ONCE(*(u32 *)g_vctx.vm_hmbird_ver_addr, orig_vm_hmbird_ver);
			we_patched_vm_ver = false;
		}
	}

	pr_info("cleanup_module unloaded (dt_hits=%u scx_enable=%d scx_read_ok=%d)\n",
		__atomic_load_n(&dt_hits, __ATOMIC_RELAXED), scx_en, (int)scx_en_ok);
}
