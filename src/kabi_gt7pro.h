/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Minimal, binary-verified ARM64 kernel ABI header for Realme GT7 Pro (RMX5010)
 * Kernel: 6.6.118-android15-8 (legacy gb1422e39c313 / new ge10635625ae9)
 *
 * Every offset below has been cross-verified against the live device's
 * vmlinux Image and loaded vendor KOs (see abi/build-manifest.json and
 * abi/build-manifest-new.json).
 */
#ifndef _KABI_GT7PRO_H_
#define _KABI_GT7PRO_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef uint8_t  u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t   s8;
typedef int16_t  s16;
typedef int32_t  s32;
typedef int64_t  s64;
typedef u16      umode_t;

#define __init   __attribute__((section(".init.text"), cold))
#define __exit   __attribute__((section(".exit.text"), cold))
#define __nocfi  __attribute__((no_sanitize("kcfi")))
#define __used   __attribute__((used))
#define __aligned(x) __attribute__((aligned(x)))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))

#define READ_ONCE(x) (*(const volatile typeof(x) *)&(x))
#define WRITE_ONCE(x, val) do { *(volatile typeof(x) *)&(x) = (val); } while (0)

static inline void smp_wmb(void)
{
	__asm__ __volatile__("dmb ishst" ::: "memory");
}

static inline void smp_rmb(void)
{
	__asm__ __volatile__("dmb ishld" ::: "memory");
}

static inline void smp_mb(void)
{
	__asm__ __volatile__("dmb ish" ::: "memory");
}

/* RCU grace-period synchronization (EXPORT_SYMBOL_GPL in vmlinux) */
extern void synchronize_rcu(void);

/* printk log levels */
#define KERN_SOH "\001"
#define KERN_ERR KERN_SOH "3"
#define KERN_WARNING KERN_SOH "4"
#define KERN_INFO KERN_SOH "6"

extern int _printk(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
#define pr_info(fmt, ...) _printk(KERN_INFO "gt7pro_scx: " fmt, ##__VA_ARGS__)
#define pr_warn(fmt, ...) _printk(KERN_WARNING "gt7pro_scx: " fmt, ##__VA_ARGS__)
#define pr_err(fmt, ...)  _printk(KERN_ERR "gt7pro_scx: " fmt, ##__VA_ARGS__)

/* Error codes */
#define ENOENT    2
#define ENOMEM    12
#define EFAULT    14
#define EINVAL    22
#define EOVERFLOW 75

/* ARM64 pt_regs */
struct pt_regs {
	u64 regs[31];
	u64 sp;
	u64 pc;
	u64 pstate;
	u64 orig_x0;
	s32 syscallno;
	u32 unused2;
	u64 sdei_ttbr1;
	u64 pmr_save;
	u64 stackframe[2];
	u64 lockdep_hardirqs;
	u64 exit_rcu;
};
_Static_assert(__builtin_offsetof(struct pt_regs, pc) == 0x100, "pt_regs.pc offset");

/* kprobes / kretprobes (binary-verified from vmlinux register_kretprobe) */
struct kprobe;
struct kretprobe;
struct kretprobe_instance;

typedef int (*kprobe_pre_handler_t)(struct kprobe *, struct pt_regs *);
typedef void (*kprobe_post_handler_t)(struct kprobe *, struct pt_regs *, unsigned long);
typedef int (*kretprobe_handler_t)(struct kretprobe_instance *, struct pt_regs *);

struct kprobe {
	u8 pad0[0x28];
	void *addr;
	const char *symbol_name;
	unsigned int offset;
	u32 pad_off;
	kprobe_pre_handler_t pre_handler;
	kprobe_post_handler_t post_handler;
	u8 pad1[0x80 - 0x50];
};
_Static_assert(sizeof(struct kprobe) == 0x80, "struct kprobe size");
_Static_assert(__builtin_offsetof(struct kprobe, addr) == 0x28, "kprobe.addr offset");
_Static_assert(__builtin_offsetof(struct kprobe, symbol_name) == 0x30, "kprobe.symbol_name offset");
_Static_assert(__builtin_offsetof(struct kprobe, pre_handler) == 0x40, "kprobe.pre_handler offset");

struct kretprobe {
	struct kprobe kp;
	kretprobe_handler_t handler;
	kretprobe_handler_t entry_handler;
	int maxactive;
	int nmissed;
	size_t data_size;
	void *freelist;
	void *rph;
	u8 pad_tail[0x10];
};
_Static_assert(__builtin_offsetof(struct kretprobe, handler) == 0x80, "kretprobe.handler offset");
_Static_assert(__builtin_offsetof(struct kretprobe, entry_handler) == 0x88, "kretprobe.entry_handler offset");
_Static_assert(__builtin_offsetof(struct kretprobe, maxactive) == 0x90, "kretprobe.maxactive offset");
_Static_assert(__builtin_offsetof(struct kretprobe, data_size) == 0x98, "kretprobe.data_size offset");

struct kretprobe_instance {
	u8 raw[0x30];
	char data[];
};
_Static_assert(__builtin_offsetof(struct kretprobe_instance, data) == 0x30, "kretprobe_instance.data offset");

extern int register_kprobe(struct kprobe *p);
extern void unregister_kprobe(struct kprobe *p);
extern int register_kretprobe(struct kretprobe *rp);
extern void unregister_kretprobe(struct kretprobe *rp);

/* Device Tree (binary-verified from vmlinux of_find_property / of_property_read_string;
 * padded to 0x60 bytes to cover trailing CONFIG_OF_KOBJ=y bin_attribute fields) */
struct property {
	char *name;
	int length;
	int pad0;
	void *value;
	struct property *next;
	u8 pad1[0x60 - 0x20];
};
_Static_assert(sizeof(struct property) == 0x60, "struct property size");
_Static_assert(__builtin_offsetof(struct property, name) == 0x00, "property.name offset");
_Static_assert(__builtin_offsetof(struct property, length) == 0x08, "property.length offset");
_Static_assert(__builtin_offsetof(struct property, value) == 0x10, "property.value offset");
_Static_assert(__builtin_offsetof(struct property, next) == 0x18, "property.next offset");

struct device_node {
	const char *name;
	u32 phandle;
	u32 pad0;
	const char *full_name;
	u8 pad1[0x60 - 0x18];
	struct property *properties;
	u8 pad2[0x100 - 0x68];
};
_Static_assert(__builtin_offsetof(struct device_node, properties) == 0x60, "device_node.properties offset");

/* Device Tree lookups */
extern struct device_node *of_find_node_opts_by_path(const char *path, const char **opts);
extern int of_property_read_string(const struct device_node *np,
				   const char *propname, const char **out_string);

/* procfs */
struct proc_dir_entry;
struct proc_ops;
extern struct proc_dir_entry *proc_mkdir(const char *name, struct proc_dir_entry *parent);
extern struct proc_dir_entry *proc_create_data(const char *name, umode_t mode,
					       struct proc_dir_entry *parent,
					       const struct proc_ops *proc_ops,
					       void *data);
extern int remove_proc_subtree(const char *name, struct proc_dir_entry *parent);

/* Kernel string & memory helpers */
extern int strcmp(const char *cs, const char *ct);
extern int strncmp(const char *cs, const char *ct, size_t count);
extern size_t strlen(const char *s);
extern long copy_from_kernel_nofault(void *dst, const void *src, size_t size);

/* Per-CPU & cpumask */
struct cpumask {
	unsigned long bits[1];
};
extern unsigned int nr_cpu_ids;
extern struct cpumask __cpu_possible_mask;
extern struct cpumask __cpu_present_mask;
extern unsigned long __per_cpu_offset[32];

static inline bool cpu_possible(int cpu)
{
	if (cpu < 0 || cpu >= 32 || (unsigned int)cpu >= nr_cpu_ids)
		return false;
	return (__cpu_possible_mask.bits[0] & (1UL << cpu)) != 0;
}

static inline bool cpu_present(int cpu)
{
	if (cpu < 0 || cpu >= 32 || (unsigned int)cpu >= nr_cpu_ids)
		return false;
	return (__cpu_present_mask.bits[0] & (1UL << cpu)) != 0;
}

/* Module parameters (binary-verified from msm_drm.ko __param section, 0x28 bytes) */
struct module;
struct kernel_param_ops;
extern struct module __this_module;
extern const struct kernel_param_ops param_ops_bool;
extern const struct kernel_param_ops param_ops_uint;
extern const struct kernel_param_ops param_ops_int;

struct kernel_param {
	const char *name;
	struct module *mod;
	const struct kernel_param_ops *ops;
	const u16 perm;
	s8 level;
	u8 flags;
	u32 pad0;
	void *arg;
};
_Static_assert(sizeof(struct kernel_param) == 0x28, "struct kernel_param size");
_Static_assert(__builtin_offsetof(struct kernel_param, ops) == 0x10, "kernel_param.ops offset");
_Static_assert(__builtin_offsetof(struct kernel_param, perm) == 0x18, "kernel_param.perm offset");
_Static_assert(__builtin_offsetof(struct kernel_param, arg) == 0x20, "kernel_param.arg offset");

#define DEFINE_MODULE_PARAM(var, ops_sym, perm_val) \
	static const char __param_str_##var[] = #var; \
	static const struct kernel_param __param_##var \
	__used __aligned(8) __attribute__((section("__param"))) = { \
		.name  = __param_str_##var, \
		.mod   = &__this_module, \
		.ops   = &(ops_sym), \
		.perm  = (perm_val), \
		.level = -1, \
		.flags = 0, \
		.arg   = &(var), \
	}

/* Binary-verified RMX5010 6.6.118 HMBIRD / WALT / RQ offsets */
#define HMBIRD_UNINIT          0U
#define HMBIRD_GKI_VERSION     1U
#define HMBIRD_OGKI_VERSION    2U
#define HMBIRD_UNKNOW_VERSION  3U

#define RQ_OFF_HMBIRD_OPS                  0xed0UL
#define RQ_OFF_HMBIRD_RQ                   0xed8UL
#define HRQ_OFF_PREV_RUNNABLE_SUM_FIXED    0xb0UL
#define HRQ_OFF_PREV_WINDOW_SIZE           0xb8UL
#define WRQ_OFF_PREV_WINDOW_SIZE           0x40UL
#define WRQ_OFF_PREV_RUNNABLE_SUM_FIXED    0xa0UL

/* Dynamic kernel function typedefs */
typedef unsigned long (*kallsyms_lookup_name_fn)(const char *name);
typedef int (*ksym_iter_cb_t)(void *data, const char *name, unsigned long addr);
typedef int (*kallsyms_on_each_symbol_fn)(ksym_iter_cb_t fn, void *data);
typedef int (*module_kallsyms_on_each_symbol_fn)(const char *modname,
						 ksym_iter_cb_t fn, void *data);
typedef void (*shadow_tick_timer_init_fn)(void);

#endif /* _KABI_GT7PRO_H_ */
