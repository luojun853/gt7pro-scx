# gt7pro_scx — 真我 GT7 Pro（RMX5010）原厂 DTBO 免刷分区风驰调度（HMBIRD_OGKI / SCX）模块

利用原版 KernelSU（`ksud 3.3.1+`）内置的 `initrc` 注入机制，在 `on early-init`（早于 `vendor.modprobe` 加载 `vendor_dlkm` 模块）加载定制内核模块 `gt7pro_scx.ko`，**全程不刷写 `dtbo` / `boot` / `vendor_boot` / `vendor_dlkm` 任何分区**，禁用或卸载重启后 100% 恢复原厂状态。

## 适用基线（双基线支持，严格门禁）

- **模块版本**：`v1.2.0`（`versionCode 120`）
- **机型**：Realme GT7 Pro（`RMX5010`）
- **支持的内核基线（二选一；内核 Release、构建指纹、原厂 KO Build ID 必须整组匹配）**：

| 基线 | 内核 Release | 构建指纹 | `sched_walt` Build ID | `oplus_bsp_sched_assist` Build ID |
|---|---|---|---|---|
| 旧 OTA（v1.1.0 基线） | `6.6.118-android15-8-gb1422e39c313-abogki552867473-4k` | `realme/RMX5010/RE6018L1:17/CP2A.260605.016/V.24a9dae_24041f_2235b3:user/release-keys` | `863d09ca8f4e1e9d130c1835fc2f1bd1ec6b8300` | `187be373b480b4e1c76bea60b3e5d1d9629b498b` |
| 新 OTA（v1.2.0 新增） | `6.6.118-android15-8-ge10635625ae9-abogki577807702-4k` | `realme/RMX5010/RE6018L1:17/CP2A.260605.016/V.4a5315c-22e06f4-22e06f7:user/release-keys` | `10795ad08d75549dfc5f4b2643920d7488f42b2b` | `24d5b8c5ad4380096ddc4cf670de997c24055660` |

- **ABI 基线（新旧两代共用同一份）**：`vermagic=6.6.118-android15-8-o-4k SMP preempt mod_unload modversions aarch64`，KCFI 开启（未启用整数规范化），PAC-RET → SCS（`.init.eh_frame`）
- **Root 环境**：原版 KernelSU（`ksud 3.3.1+`，支持 `initrc`）+ 原厂 DTBO（无 `/soc/oplus,hmbird/version_type` 节点；若已存在该 DTBO 节点，LKM 与验收脚本会自动切入幂等 no-op 安全模式）

> [!NOTE]
> 新旧两代 `6.6.118-android15-8` 内核 ABI 完全一致（9116 个 vmlinux 导出符号 CRC、KCFI type ID、全部结构体偏移逐项比对 0 差异），**同一份 `gt7pro_scx.ko` 同时兼容旧版与新内核**；`customize.sh` / `early_load.sh` 按内核 Release → 构建指纹 → 原厂 KO Build ID 的完整元组做双基线白名单门禁。

> [!CAUTION]
> 除上述两条基线的元组外，其余任何内核版本/小 OTA 仍会被 `customize.sh` 与 `early_load.sh` 的**内核 Release + 原厂 KO Build ID 双重门禁**自动拦截并自禁用，不会加载偏移不匹配的 `.ko`。

## 核心机制

1. **Stage 3 原生接管（`early-init` kretprobe）**：在 `vendor.modprobe` 之前对 `of_find_node_opts_by_path` 挂载零额外实例开销（`.data_size = 0`）的 `kretprobe`；当路径精确匹配 `/soc/oplus,hmbird/version_type` 且原厂返回 `NULL` 时，返回模块内静态虚拟 `device_node`（`type = "HMBIRD_OGKI"`），`dt_hits` 采用无锁原子计数。随后第二阶段加载的 `oplus_bsp_game_opt.ko`、`oplus_bsp_sched_ext.ko`、`msm_drm.ko`、`oplus_bsp_synaptics_tcm2.ko` 自动走原生 OGKI 初始化路径（创建 `/proc/game_opt/es4g/*` 并注册 `scx` cpufreq 调频器）。
2. **Stage 0 `vmlinux` 控制面重建**：唯一目标符号通过 `kallsyms_lookup_name` 直接解析（`hmbird_common_proc_ops` 仅查一次复用），仅对存在 `.text`/`.bss` 同名冲突的 `watchdog_enable` 使用 `kallsyms_on_each_symbol` 早停扫描；严格校验直调函数位于 `[_text, _etext)`、所有可写目标位于 `[_sdata, _end)`，并在独立 `noinline __nocfi` 蹦床直调 `shadow_tick_timer_init()` 前核验首条指令为 `0xd503233f`（`paciasp`）及 `highres_tick_ctrl == 0`，先初始化 `shadow_tick_timer_init()` 并置位 `shadow_tick_timer_init_flag = 1`，再重建 `6.6.118` 全部 **38 个** `/proc/hmbird_sched/*` 节点（含 `light_preiod_thres`、`uclamp_ctrl`、`slim_walt/*`、`slim_freq_gov/*`）。
3. **Stage 1 `vendor_boot` 模块状态补齐**：先执行只读预检（支持全 present CPU `hmbird_ops` 幂等校验与符号收集溢出拦截），全部通过后才注册 `kretprobe` 与写入内核状态；按 `prev_window_size` → `smp_wmb()` → `prev_runnable_sum_fixed` 顺序补齐 8 核 `hrq` 指针，同时写入 `sched_walt:hmbird_ops` 与 `oplus_bsp_sched_assist:sa_hmbird_ops`，经 `synchronize_rcu()` 与 `smp_wmb()` 后翻转 10 处 `hmbird_version_type`（`sched_walt` 6 处 + `oplus_bsp_sched_assist` 4 处）为 `HMBIRD_OGKI_VERSION (2)`；初始化失败时先卸载 `kretprobe` 再按需回滚且不误清零 `shadow_tick_timer_init_flag`。
4. **防卡开机事务熔断、可恢复自禁用与崩溃取证**：
   - `early_load.sh` 在 `insmod` 前校验前置依赖与 Build ID，并向 `/metadata/watchdog/ksu/gt7pro_scx/load_in_progress` 写入 `boot_id` 且 `sync`；`service.sh` 等待 `sys.boot_completed=1`（上限 `180s`），强制校验 `load_in_progress` 属于本次启动，并对模块驻留、`/proc/hmbird_sched/scx_enable`、`/proc/game_opt/es4g`、全部 cpufreq `policy*` 的 `scx` 调频器及分级补丁计数验收全部通过后才清除守卫。
   - 若发生异常中断、门禁拦截、加载或验收失败，脚本会自禁用并通过 `disabled` / `disabled_synced` 状态分离同步到 KernelSU 管理器（避免用户在管理器重新启用时死锁）；同时自动采集过滤后的厂商/模块 `dmesg`、`ro.boot.bootreason`、`sys.boot.reason` 及 `/sys/fs/pstore/console-ramoops*`（尾部 200 行）写入轮转的 `crash-evidence.log`，连同 `boot.log`、`post-fs-data.log`、`service.log`、`disabled`、`last_interrupted_guard` 一并镜像到模块目录便于排障。

## 交付产物与校验

- **发布版本**：`v1.2.0`（`versionCode 120`）
- **KernelSU 模块包**：`out/gt7pro_scx-KernelSU.zip`
  - SHA-256：`e55dc1e1d875a05ca4eda6e8bc560a557a2ddc97100e036cd08cb7423896a8c4`
- **旧版 v1.1.0 包留档**：`out/gt7pro_scx-KernelSU-v1.1.0.zip`（SHA-256：`478d4b45c2269ffff06a32d68c7d684d54e3aacf19cf80770e7fad29dfd64b0e`）
- **内核模块本体**：`out/gt7pro_scx.ko`
  - SHA-256：`070c0d35323c66e84fdc683784254dc52efb08833d94ca332965be84c8caa3df`

## 安装、验证与配置

### 安装
在 KernelSU 管理器中刷入 `out/gt7pro_scx-KernelSU.zip`（或通过 `ksud module install`），然后**重启手机**。

### 重启后验证
```bash
# 1. 查看各阶段日志（service.log 应出现 RESULT=ACTIVE；故障时另见 crash-evidence.log）
su -c 'cat /data/adb/modules/gt7pro_scx/boot.log; cat /data/adb/modules/gt7pro_scx/post-fs-data.log; cat /data/adb/modules/gt7pro_scx/service.log'

# 2. 查看内核模块参数状态
su -c 'for f in /sys/module/gt7pro_scx/parameters/*; do echo "$(basename $f)=$(cat $f)"; done'

# 3. 验证三大核心接口与全部 cpufreq policy 就绪
su -c 'ls /proc/hmbird_sched/ | wc -l'
su -c 'ls /proc/game_opt/es4g/'
su -c 'grep . /sys/devices/system/cpu/cpufreq/policy*/scaling_available_governors'
```
预期结果：全部 cpufreq `policy*` 的 `scaling_available_governors` 均包含 `scx`，`/proc/game_opt/es4g/` 与 `/proc/hmbird_sched/*`（38 项）全部存在，原厂 DTBO 下 `dt_hits > 0`、`proc_entries_created=38`、`shadow_tick_inited=Y`、`walt_ops_patched=Y`、`sa_ops_patched=Y`、`hrq_cpus_patched=8`、`walt_ver_patched=6`、`sa_ver_patched=4`。

### 模块参数（`/sys/module/gt7pro_scx/parameters/`）
| 参数 | 权限 | 说明 |
|---|---|---|
| `enabled` | `0600` | 总开关（默认 `Y`；`insmod` 时传 `enabled=0` 进入只读预检 + 挂钩干跑模式，不修改 `vmlinux` 控制面或原厂模块状态） |
| `observe` | `0600` | 详细内核日志开关（默认 `N`，限频上限 32 条） |
| `dt_hits` | `0444` | 虚拟 DT 节点命中次数（无锁原子计数） |
| `proc_entries_created` | `0444` | 已重建 `/proc/hmbird_sched` 节点数（预期 `38`） |
| `shadow_tick_inited` | `0444` | `shadow_tick_timer_init` 是否已完成 |
| `walt_ops_patched` / `sa_ops_patched` | `0444` | `hmbird_ops` / `sa_hmbird_ops` 补齐状态 |
| `hrq_cpus_patched` | `0444` | 已补齐 `hrq` 指针的 CPU 数（预期 `8`） |
| `walt_ver_patched` / `sa_ver_patched` | `0444` | 已翻转 `hmbird_version_type` 数量（预期 `6` / `4`） |

### 可选配置（`/data/adb/modules/gt7pro_scx/profile.conf`）

> [!NOTE]
> **本机型不在风驰云控名单**，系统默认不会在游戏中自动下发开启风驰调度。需要配合 **云控修改模块**、**风驰增强模块**，或修改本模块的可选配置（将 `profile.conf` 的 `SPOOF_PRJNAME` 设为 `1`，把 `ro.boot.prjname` 伪装为 `TARGET_PRJNAME`，默认 `24851`）以在游戏中自动开启风驰调度。

配置文件采用 CRLF 容错的安全正则解析与白名单校验（不直接 `source` 执行）：
- `SPOOF_PRJNAME=0`：默认关闭（不干扰已有 COSA/游戏模块）；若系统云控需机型白名单可改为 `1`，将在 **`post-fs-data.sh`（Zygote 启动前，仅在正常启用轮次）** 执行 `ksud resetprop ro.boot.prjname "$TARGET_PRJNAME"`（默认 `TARGET_PRJNAME=24851`）。
- `OBSERVE=0`：改为 `1` 可在下次重启的 `dmesg` 中输出 `dt_hook` 详细命中日志。

## 禁用、重新启用与卸载（100% 恢复原厂）

- **临时禁用**：在 KernelSU 管理器关闭模块开关并重启；`ksud` 会自动从 `/metadata/watchdog/ksu/modules.rc` 移除注入项，重启后不加载任何 `.ko`。
- **自禁用后重新启用**：若因偶发故障触发自禁用，排查后在 KernelSU 管理器重新打开模块开关并重启一次（`post-fs-data.sh` 自动清除 `/metadata` 禁用标记并刷新 `initrc`，`service.log` 记录 `RESULT=REENABLED_PENDING_REBOOT`），再次重启即可恢复正常加载激活；亦可直接重刷模块 ZIP 立即重置所有标记。
- **彻底卸载**：在 KernelSU 管理器卸载模块并重启；`uninstall.sh` 会删除 `/metadata/watchdog/ksu/gt7pro_scx/` 并执行 `ksud initrc refresh`，重启后系统 100% 恢复原厂状态。
