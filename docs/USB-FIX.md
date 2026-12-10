# USB 修复说明 / USB Fix for HiWiFi C526A

> 适用于 HiWiFi C526A（极路由 X，Qualcomm IPQ4019）上的 ImmortalWrt 25.12.2 / Linux 6.12。
> Applies to the HiWiFi C526A (Qualcomm IPQ4019) running ImmortalWrt 25.12.2 / Linux 6.12.

[中文](#中文) · [English](#english)

---

## 中文

### 问题现象

在未修复的 v11 构建上，两个 USB 口插入任何设备都毫无反应：

- `lsusb` 报错 `error -99`（无法枚举），`/sys/bus/usb/devices/` 为空
- `dmesg` 中没有任何 `dwc3` 控制器 probe 日志
- `/proc/device-tree/soc/usb@60f8800/status` 读出 `disabled`

### 根因

设备树 `files/qcom-ipq4019-c526a.dts` 中原本这样启用 USB 控制器：

```dts
usb2@60f8800 {
    status = "okay";
};

usb3@8af8800 {
    status = "okay";
};
```

但 Linux 6.12 的 `arch/arm/boot/dts/qcom/qcom-ipq4019.dtsi` 里，这两个控制器的节点名是
`usb@60f8800` 和 `usb@8af8800`，`usb2` / `usb3` 只是它们的 **label**。

DTS 语义：节点名不同（即使 unit-address 相同）会被当作不同的节点。于是编译器新建了两个
没有 `compatible` 的**孤儿节点**，真正的 DWC3 控制器保持 `disabled`，USB 永远不会 probe。
覆盖写法看起来正确，实际完全没有生效——这是本问题的关键陷阱。

### 修复

```diff
- usb2@60f8800 {
-     status = "okay";
- };
-
- usb3@8af8800 {
-     status = "okay";
- };
+ /* Linux 6.12 defines these controllers as usb@60f8800 / usb@8af8800
+  * (usb2/usb3 are only labels).  Use the full node names so this
+  * override reaches the real DWC3 nodes instead of creating orphans.
+  */
+ usb@60f8800 {
+     status = "okay";
+ };
+
+ usb@8af8800 {
+     status = "okay";
+ };
```

等价且更稳妥的写法是直接用 label 引用：`&usb2 { status = "okay"; };`、`&usb3 { status = "okay"; };`。

同时 `.config` 增加了 5 个 USB 串口内核模块，插入设备即可生成 `/dev/ttyACM*` / `/dev/ttyUSB*`：

```
CONFIG_PACKAGE_kmod-usb-acm=y          # CDC-ACM（ESP32-S3 / Arduino / Pico 等）
CONFIG_PACKAGE_kmod-usb-serial=y
CONFIG_PACKAGE_kmod-usb-serial-ch341=y # CH340/CH341（常见 USB 转串口小板）
CONFIG_PACKAGE_kmod-usb-serial-cp210x=y
CONFIG_PACKAGE_kmod-usb-serial-ftdi=y
```

### 实机验证（2026-12-10）

```sh
# 1. 控制器状态
cat /proc/device-tree/soc/usb@60f8800/status   # okay
cat /proc/device-tree/soc/usb@8af8800/status   # okay

# 2. USB 总线注册
lsusb
# Bus 001 Device 002: ID 303a:1001 Espressif USB JTAG/serial debug unit  (ESP32-S3)

# 3. 串口设备节点
ls /dev/ttyACM*
# /dev/ttyACM0

# 4. 内核日志
dmesg | grep -E 'dwc3|cdc_acm'
# dwc3 ... xhci ...
# cdc_acm 1-1:1.0: ttyACM0: USB ACM device
```

刷入修复版之前 `lsusb` 一直是 `-99`，三条 USB 总线都不存在；刷入后即插即识。

### 自行构建

1. Fork 本仓库。
2. 若 Actions 未启用（fork 默认禁用）：在 Actions 页面点击
   “I understand my workflows, go ahead and enable them”；或用 API：
   `PUT /repos/{owner}/{repo}/actions/permissions`，body `{"enabled":true,"allowed_actions":"all"}`。
3. Actions 中选择 `ImmortalWrt 25.12.2 - HiWiFi C526A v11 Revision MT7615 Preserve (Chinese UI)`，Run workflow。
4. 完整构建约 3 小时，成功后从 run 的 Artifacts 下载。

### 刷写提示

- 已有 ImmortalWrt：用 `sysupgrade.bin`，Web 升级可勾选保留配置。
- 原厂固件首次安装：用 `factory.ubi`。
- 刷写前备份配置与 ART 校准数据，并确认设备确实是 C526A。

### 注意事项

- 如果日后同步上游后再出现 USB 失效，先检查 `qcom-ipq4019.dtsi` 中这两个节点的名字是否又变了。
- 优先使用 label 引用（`&usb2`/`&usb3`），不依赖节点名，最稳。

---

## English

### Symptom

On the unpatched v11 build, both USB ports are dead — no device is ever detected:

- `lsusb` fails with `error -99`, `/sys/bus/usb/devices/` is empty
- No `dwc3` controller probe messages in `dmesg`
- `/proc/device-tree/soc/usb@60f8800/status` reads `disabled`

### Root cause

The device tree in `files/qcom-ipq4019-c526a.dts` tried to enable the controllers with:

```dts
usb2@60f8800 { status = "okay"; };
usb3@8af8800 { status = "okay"; };
```

But in Linux 6.12's `arch/arm/boot/dts/qcom/qcom-ipq4019.dtsi`, the real node names are
`usb@60f8800` and `usb@8af8800`; `usb2` / `usb3` are only **labels**.

DTS semantics: nodes with different names (even with the same unit-address) are different nodes.
The compiler creates two **orphan nodes** without `compatible`, while the real DWC3 controllers
stay `disabled` — so USB never probes. The override looks correct but silently does nothing.
That is the key trap of this bug.

### Fix

```diff
- usb2@60f8800 {
-     status = "okay";
- };
-
- usb3@8af8800 {
-     status = "okay";
- };
+ usb@60f8800 {
+     status = "okay";
+ };
+
+ usb@8af8800 {
+     status = "okay";
+ };
```

Referencing by label (`&usb2 { status = "okay"; };`, `&usb3 { status = "okay"; };`) is
equivalent and even more robust.

The `.config` also bundles five USB-serial kernel modules, so devices show up as
`/dev/ttyACM*` / `/dev/ttyUSB*` out of the box: `kmod-usb-acm`, `kmod-usb-serial`,
`kmod-usb-serial-ch341`, `kmod-usb-serial-cp210x`, `kmod-usb-serial-ftdi`.

### Verified on hardware (2026-12-10)

```sh
cat /proc/device-tree/soc/usb@60f8800/status   # okay
cat /proc/device-tree/soc/usb@8af8800/status   # okay

lsusb
# Bus 001 Device 002: ID 303a:1001 Espressif USB JTAG/serial debug unit  (ESP32-S3)

ls /dev/ttyACM*
# /dev/ttyACM0

dmesg | grep -E 'dwc3|cdc_acm'
# dwc3 ... xhci ...
# cdc_acm 1-1:1.0: ttyACM0: USB ACM device
```

Before the fix `lsusb` returned `-99` and none of the three USB buses existed; after the fix
devices enumerate as soon as they are plugged in.

### Build it yourself

1. Fork this repository.
2. If Actions is disabled (the default for forks): open the Actions tab and click
   "I understand my workflows, go ahead and enable them"; or call
   `PUT /repos/{owner}/{repo}/actions/permissions` with `{"enabled":true,"allowed_actions":"all"}`.
3. Run the `ImmortalWrt 25.12.2 - HiWiFi C526A v11 Revision MT7615 Preserve (Chinese UI)` workflow.
4. A full build takes about 3 hours; download the artifact from the run.

### Flashing

- Coming from ImmortalWrt: use `sysupgrade.bin` (the Web UI can keep your configuration).
- Coming from the stock firmware: use `factory.ubi`.
- Back up your configuration and ART calibration data first, and make sure the device is a C526A.

### Notes

- If USB breaks again after syncing with upstream, check whether the node names in
  `qcom-ipq4019.dtsi` changed again.
- Prefer label references (`&usb2` / `&usb3`) — they do not depend on node names and survive
  such renames.
