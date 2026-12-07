# gt7pro_scx — 真我 GT7 Pro（RMX5010）原厂 DTBO 免刷分区风驰调度（HMBIRD_OGKI / SCX）模块

基于 **方案 A** 开发：利用原版 KernelSU（`ksud 3.3.1+`）内置的 `initrc` 注入机制，在 `on early-init`（早于 `vendor.modprobe` 加载 `vendor_dlkm` 模块）加载定制内核模块 `gt7pro_scx.ko`，**全程不刷写 `dtbo` / `boot` / `vendor_boot` / `vendor_dlkm` 任何分区**，禁用或卸载重启后 100% 恢复原厂状态。

## 适用基线（严格门禁）

- **机型**：Realme GT7 Pro（`RMX5010`）
- **内核 Release**：`6.6.118-android15-8-gb1422e39c313-abogki552867473-4k`
- **构建指纹**：`realme/RMX5010/RE6018L1:17/CP2A.260605.016/V.24a9dae_24041f_2235b3:user/release-keys`
- **ABI 基线**：`vermagic=6.6.118-android15-8-o-4k SMP preempt mod_unload modversions aarch64`，KCFI 开启（未启用整数规范化），PAC-RET → SCS（`.init.eh_frame`）
- **Root 环境**：原版 KernelSU（`ksud 3.3.1+`，支持 `initrc`）+ 原厂 DTBO（无 `/soc/oplus,hmbird/version_type` 节点）

> [!CAUTION]
> 跨内核版本 OTA 后，`customize.sh` 与 `early_load.sh` 双层内核门禁会自动拦截并自禁用模块，不会加载不匹配的 `.ko`。升级系统后需按新内核重新提取基线并编译。

## 核心机制

1. **Stage 3 原生接管（`early-init` kretprobe）**：在 `vendor.modprobe` 之前对 `of_find_node_opts_by_path` 挂载 `kretprobe`，当路径精确匹配 `/soc/oplus,hmbird/version_type` 且原厂返回 `NULL` 时，返回模块内静态虚拟 `device_node`（`type = "HMBIRD_OGKI"`）。随后第二阶段加载的 `oplus_bsp_game_opt.ko`、`oplus_bsp_sched_ext.ko`、`msm_drm.ko`、`oplus_bsp_synaptics_tcm2.ko` 自动走原生 OGKI 初始化路径（自动创建 `/proc/game_opt/es4g/*` 并注册 `scx` cpufreq 调频器）。
2. **Stage 0 `vmlinux` 控制面重建**：通过 `kallsyms_on_each_symbol` + `[_etext, _end)` 边界过滤精确解析符号，原样重建 `6.6.118` 全部 **38 个** `/proc/hmbird_sched/*` 节点（含 `light_preiod_thres`、`uclamp_ctrl`、`slim_walt/*`、`slim_freq_gov/*`），并调用 `shadow_tick_timer_init()` 置位 `shadow_tick_timer_init_flag = 1`。
3. **Stage 1 `vendor_boot` 模块状态补齐**：先校验原值后写入 `sched_walt:hmbird_ops`、`oplus_bsp_sched_assist:sa_hmbird_ops` 及 8 核 `hrq->prev_runnable_sum_fixed` / `prev_window_size` 指针，经 `smp_wmb()` 内存屏障后翻转 10 处 `hmbird_version_type`（`sched_walt` 6 处 + `oplus_bsp_sched_assist` 4 处）为 `HMBIRD_OGKI_VERSION (2)`。
4. **防卡开机事务熔断**：`early_load.sh` 在 `insmod` 前向 `/metadata/watchdog/ksu/gt7pro_scx/load_in_progress` 写入 `boot_id` 并 `sync`；仅当开机完成且 `service.sh` 四维实测全部通过后才清除。若加载中途发生异常重启，下次开机自动跳过加载并自禁用。

## 交付产物与校验

- **KernelSU 模块包**：`out/gt7pro_scx-KernelSU.zip`
  - SHA-256：`eb4f7288f99f116bfd79276df884875fe502f1a0ee05b255f6200dc92a4a34d8`
- **内核模块本体**：`out/gt7pro_scx.ko`
  - SHA-256：`7ee09450d3caa8308a8dfaf53d49b2cacfdb44c7b8d7e08ca175bd5dfb77d6a1`

## 安装、验证与配置

### 安装
在 KernelSU 管理器中刷入 `out/gt7pro_scx-KernelSU.zip`（或通过 `ksud module install`），然后**重启手机**。

### 重启后验证
```bash
# 1. 查看服务验收日志（应出现 RESULT=ACTIVE）
su -c 'cat /data/adb/modules/gt7pro_scx/boot.log; cat /data/adb/modules/gt7pro_scx/service.log'

# 2. 查看内核模块参数状态
su -c 'for f in /sys/module/gt7pro_scx/parameters/*; do echo "$(basename $f)=$(cat $f)"; done'

# 3. 验证三大核心接口就绪
su -c 'ls /proc/hmbird_sched/ | wc -l'
su -c 'ls /proc/game_opt/es4g/'
su -c 'cat /sys/devices/system/cpu/cpufreq/policy0/scaling_available_governors'
```
预期结果：`scx` 出现在 `scaling_available_governors` 中，`/proc/game_opt/es4g/` 与 `/proc/hmbird_sched/*`（38 项）全部存在，且 `dt_hits > 0`。

### 模块参数（`/sys/module/gt7pro_scx/parameters/`）
| 参数 | 权限 | 说明 |
|---|---|---|
| `enabled` | `0600` | 虚拟 DT 钩子总开关（默认 `Y`） |
| `observe` | `0600` | 详细内核日志开关（默认 `N`，限频上限 32 条） |
| `dt_hits` | `0444` | 虚拟 DT 节点命中次数 |
| `proc_entries_created` | `0444` | 已重建 `/proc/hmbird_sched` 节点数（预期 `38`） |
| `shadow_tick_inited` | `0444` | `shadow_tick_timer_init` 是否已完成 |
| `walt_ops_patched` / `sa_ops_patched` | `0444` | `hmbird_ops` / `sa_hmbird_ops` 补齐状态 |
| `hrq_cpus_patched` | `0444` | 已补齐 `hrq` 指针的 CPU 数（预期 `8`） |
| `walt_ver_patched` / `sa_ver_patched` | `0444` | 已翻转 `hmbird_version_type` 数量（预期 `6` / `4`） |

### 可选配置（`/data/adb/modules/gt7pro_scx/profile.conf`）
- `SPOOF_PRJNAME=0`：默认关闭（不干扰已有 COSA/游戏模块）；若系统云控需机型白名单可改为 `1`（在开机完成后执行 `resetprop ro.boot.prjname 24851`）。
- `OBSERVE=0`：改为 `1` 可在下次重启的 `dmesg` 中输出 `dt_hook` 详细命中日志。

## 禁用与卸载（100% 恢复原厂）

- **临时禁用**：在 KernelSU 管理器关闭模块开关并重启；`ksud` 会自动从 `/metadata/watchdog/ksu/modules.rc` 移除注入项，重启后不加载任何 `.ko`。
- **彻底卸载**：在 KernelSU 管理器卸载模块并重启；`uninstall.sh` 会删除 `/metadata/watchdog/ksu/gt7pro_scx/` 并执行 `ksud initrc refresh`，重启后系统 100% 恢复原厂状态。
