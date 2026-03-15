# BIMC Register Analysis: Bootloader vs Mainline

Date: 2026-03-15
Source: `fastboot oem dump-ddr` from custom aboot build

## Summary

Critical issue found:

**CPU BKE mode:** The bootloader leaves the CPU's BIMC master port
in bypass mode (BKE disabled, unrestricted DDR access). The mainline
ICC driver enables BKE in fixed mode with zero-priority health
registers, degrading the CPU to lowest DDR priority. Under combined
load this causes PMIC brownout resets.

**Stride clarification:** Both CAF 3.18 and mainline use 0x4000 stride.
The data at 0x408800 (labeled "GPU" in early dumps) is actually within
CPU port 0's register block (0x408000-0x40BFFF), not a separate port.
The 0x4000-stride check confirms port identification registers at
0x40C000 (port 1), 0x410000 (port 2), 0x414000 (port 3) matching the
driver's stride.

## QoS Register Stride: Confirmed 0x4000

Both CAF 3.18 and mainline use 0x4000 stride for BIMC master port
registers. This matches the macros in both kernels:

```c
// CAF msm_bus_bimc.c:
#define M_BKE_EN_ADDR(b, n)  (M_REG_BASE(b) + (0x4000 * (n)) + 0x00000300)

// Mainline icc-rpm.c:
#define M_BKE_REG_BASE(n)    (0x300 + (0x4000 * n))
```

The `qcom,qport` values also match between CAF and mainline:
- CPU: qport=0, GPU: qport=2, SNOC0: qport=3, SNOC1: qport=4,
  TCU0: qport=5, TCU1: qport=6

### Two register spaces within BIMC

The bootloader dump shows data at both strides. These are **two
different register banks** within the BIMC block, not conflicting
strides:

**0x4000 stride** — Port identification / NOC-level config:
```
0x408000 (port 0): 0x00000102  — bits [23:16] = 0x00
0x40C000 (port 1): 0x00010102  — bits [23:16] = 0x01
0x410000 (port 2): 0x00020102  — bits [23:16] = 0x02
0x414000 (port 3): 0x00030102  — bits [23:16] = 0x03
```

**0x800 sub-stride** — Additional registers within each port's
0x4000 block. The data at 0x408800 (0x02000001, priority 0x13,
BW 0x1be) is within port 0's address space (0x408000-0x40BFFF),
NOT a separate port. The initial "M1(GPU)" label was incorrect.

### BKE register addresses (confirmed)

| Master      | qos_port | BKE_EN addr | Health addr     | Status        |
|------------|----------|-------------|-----------------|---------------|
| CPU        | 0        | 0x408300    | 0x408340-0x834C | **Confirmed** |
| GPU        | 2        | 0x410300    | 0x410340-0x034C | Need dump     |
| SNOC0      | 3        | 0x414300    | 0x414340-0x434C | Need dump     |
| SNOC1      | 4        | 0x418300    | —               | Need dump     |
| TCU-0      | 5        | 0x41C300    | —               | Need dump     |
| TCU-1      | 6        | 0x420300    | —               | Need dump     |

### Registers still needed from aboot

To verify the BKE state for all ports:
```
0x410300-0x41034C  — GPU BKE_EN + health
0x414300-0x41434C  — SNOC0 BKE_EN + health
0x418300           — SNOC1 BKE_EN
0x41C300           — TCU0 BKE_EN
0x420300           — TCU1 BKE_EN
```

## Register Dump Detail

### BIMC Global (0x400000)

```
0x400000: 20010004  — BIMC component info
0x400004: 00000001
0x400008: 01000102  — global config
0x400028: 00000019  — arbiter config (25 decimal)
```

### M0 — CPU (qos_port=0, addr 0x408000)

```
0x408000: 00000102  — component info
0x408100: all zeros  — BKE health (unused in bypass)
0x408200: 00000003  — BKE bandwidth
0x408300: 01000000  — BKE_EN bit 0 = 0 → DISABLED (bypass)
0x408310-33F: zeros  — BKE throttle (unused)
```

**Bootloader:** BKE disabled, CPU has unrestricted DDR.
**Mainline was:** BKE enabled, fixed mode, prio=0 (lowest).
**Fix:** Changed to NOC_QOS_MODE_BYPASS in msm8909.c.

### M1 — GPU (addr 0x408800)

```
0x408800: 02000001  — component info
0x408804: 00000013  — QoS priority (non-zero!)
0x408808: 000001be  — QoS bandwidth/config
0x408828: 0000fe43  — bandwidth threshold
0x40882c: 0000fe43  — bandwidth threshold
```

**Bootloader:** GPU has tuned QoS (priority 0x13, BW thresholds 0xfe43).
**Mainline:** Writes zeros to wrong address (0x410000 with 0x4000 stride).
**Action:** Set to BYPASS or fix stride + port mapping.

### M2 — SNOC-BIMC-0 (addr 0x409000)

```
0x409000: 00000202  — component info
0x409020: 10040002  — QoS config (non-zero)
0x409030: 00020202  — QoS config (non-zero)
```

**Bootloader:** SNOC bridge has configured QoS.
**Mainline:** BYPASS mode — doesn't write, preserves bootloader. Correct.

### M3 — SNOC-BIMC-1 (addr 0x409800)

```
0x409800-0x40983F: all zeros — not configured
```

**Mainline:** BYPASS mode. Correct.

### TCU ports — Not in dump

Request aboot to dump 0x40A000 and 0x40A800 (if stride is 0x800)
to verify TCU QoS configuration.

## GCC Clock State

```
BIMC: cmd=00000000 cfg=a0222000 cbcr=00010400
DDR:  cmd=00000000 cfg=00000100 cbcr=00000000
GPLL0: mode=c0104000 status=43102000  (enabled, locked — 800 MHz)
GPLL1: mode=00104000 status=00000000  (off)
GPLL2: mode=00000000 status=00000000  (off)
```

**BIMC clock source** (from aboot agent decode of cfg=0xa0222000):
- SRC_SEL=2 → dedicated BIMC PLL (RPM-managed, NOT GPLL0)
- SRC_DIV=0 → divider 1
- MODE=2 → dual-edge MND (fractional divider active)
- DDR frequency is set entirely by RPM firmware

**Implication:** Our `qcom_icc_rpm_set_bus_rate()` calls send RPM
messages that may cause RPM to retune this PLL. This could explain
why bandwidth votes made things WORSE — changing the DDR PLL from
bootloader-tuned settings destabilizes DDR timings.

## PMIC State at Boot

```
S1 (VDDCX): type=ULT_HF_CTL1 (ult_lo_smps)
             range: 375-1562 mV, 12.5 mV step
             vset=0x3c (60) → 375 + 60*12.5 = 1125 mV
             status=0x83 (enabled), mode=0x80

S2 (VDD_IO): type=ULT_HF_CTL4 (ult_ho_smps)
              range: 1550-2000 mV, 25 mV step
              vset=0x10 (16) → 1550 + 16*25 = 1950 mV
              status=0x83 (enabled), mode=0x80
```

- VDDCX = 1.125V — normal NOM corner
- S2 = 1.95V — I/O rail, NOT VDDMX
- VDDMX is L3 (RPM-managed LDO, not readable from apps SPMI)

## Issues to Address

### Critical

1. **CPU BKE mode (DONE — build ready)**
   Changed `mas_apps_proc` to `NOC_QOS_MODE_BYPASS`.

2. **QoS register stride (NEW)**
   Mainline uses 0x4000 stride, hardware uses 0x800. All non-CPU
   QoS writes hit wrong addresses. Options:
   a. Set all ap_owned BIMC masters to BYPASS (quick fix)
   b. Fix the stride in icc-rpm.c (proper fix, needs verification)

### High Priority

3. **GPU QoS clobbering**
   Mainline writes zeros to 0x410000 (wrong address with 0x4000
   stride). With 0x800 stride, GPU is at 0x409000 and has non-zero
   bootloader config. Either way, the write is wrong.

4. **TCU QoS verification**
   Mainline sets TCU to FIXED with prio=2, but writes to wrong
   addresses. Need dump at 0x40A000/0x40A800 to see bootloader TCU
   config.

5. **Static BIMC RPM vote**
   Our 400 MHz bus clock vote may be causing RPM to retune the BIMC
   PLL. Since DDR is RPM-managed via a dedicated PLL (not GPLL0),
   any clock vote could destabilize timings. Consider removing
   the bus clock vote entirely and relying on bootloader defaults.

### Medium Priority

6. **VDDMX readback**
   L3 (VDDMX) is RPM-managed, not readable via apps SPMI. Need
   alternative approach (RPM debug dump or indirect measurement).

7. **SNOC-BIMC bridge QoS**
   M2 has non-zero bootloader config. Mainline is in BYPASS (safe).

### Low Priority

8. **SMEM hw_info=0x0**
   DDR type/frequency not encoded in SMEM partition table.
