# BQ268 Memory Stability Investigation

Hardware: UdoTech BQ268 (MSM8909 + PM8909), 512MB DDR
Kernel: mainline 6.19 (msm8916-mainline fork)
Date: 2026-03-14
Status: **LOAD-DEPENDENT — crashes under combined system + memtest load**

## Problem

Silent hard PMIC resets (not kernel panics) during sustained page
allocation on mainline 6.19. No oops in pstore, no dmesg output before
crash. Same hardware is fully stable on CAF 3.18.

## Reproducer

```sh
# Crashes on mainline 6.19 when run from rootfs with services running:
./memtest-user 2048

# PASSES on mainline when run as sole init (no rootfs, no services):
just boot-test   # uses scripts/test-init.c with embedded memtest
```

The crash requires **combined system load**: memtest alone in a minimal
initramfs passes 2048 pages with full 512MB RAM. The same test crashes
at ~256-608 pages when run alongside rootfs services (USB gadget,
getty, etc.).

## Root Cause Analysis

The crash is **not** a single missing register write. It is caused by
mainline's lack of dynamic bus bandwidth and voltage scaling under
combined load. On CAF 3.18, the msm_bus framework + devfreq + RPM
voltage corners scale DDR bandwidth and VDDMX/VDDCX voltage
dynamically with system load. On mainline, the ICC framework has no
active consumers, so the bus stays at bootloader defaults that are
sufficient for idle but insufficient when multiple subsystems (USB,
SDHCI, CPU memtest) compete for DDR bandwidth simultaneously.

### What CAF 3.18 does that mainline doesn't

1. **Dynamic DDR bandwidth voting** via cpubw devfreq:
   - Maps CPU frequency to DDR bandwidth (400 MHz → 762 MB/s, 998 MHz → 3051 MB/s)
   - bimc-bwmon hardware monitors actual CPU memory traffic
   - Active bus voters: cpubw (always), gpubw, sdhc1 (800 MB/s), usb2 (80 MB/s always-on)

2. **VDDMX (DDR voltage) actively voted** by modem + WiFi subsystems:
   - `vdd_mx-supply = <&pm8909_l3_corner_ao>` on modem (corner 3)
   - `qcom,pronto-vddmx-supply = <&pm8909_l3_corner_ao>` on WiFi (corners 1-7)
   - On mainline, neither subsystem probes → VDDMX has zero voters

3. **CAF clock state** (dumped from device):
   ```
   bimc_a_clk:   400 MHz, enable_count=2 (active voters: msmbus, USB)
   bimc_clk:     15.4 MHz (sleep vote)
   snoc_a_clk:   200 MHz, enable_count=2
   pcnoc_a_clk:  100 MHz, enable_count=3
   a7ssmux:      800 MHz (CPU, from gpll0_ao)
   ```

4. **Mainline clock state**:
   ```
   bimc_ddr_clk_src:    800 MHz, enable_count=0 (no voters!)
   pcnoc_bfdcd_clk_src: 100 MHz
   bimc_gpu_clk_src:    267 MHz, enable_count=0
   ```

## Current Workaround

`mem=256M` on kernel command line reduces allocation pressure below the
crash threshold for light workloads. Not a fix — crashes still occur
with sustained allocation of >~512 pages.

## Key Facts

- **NOT faulty hardware**: CAF 3.18 passes memtest on the same device
  with 0 errors (E17).
- **NOT address-dependent**: crashes with `mem=256M` (only first 256MB
  of physical RAM), ruling out bootloader scratch or TZ regions.
- **NOT write-speed dependent**: crashes with `/dev/urandom` (2 MB/s)
  and `/dev/zero` (160 MB/s) at same page counts.
- **NOT USB power**: crashes with USB cable disconnected (E16).
- **NOT clock gating**: crashes with `clk_ignore_unused` cmdline.
- **NOT SMP/cache coherency**: crashes with `maxcpus=1` (E19) and
  `nosmp` (E26) at same threshold.
- **NOT CMA**: crashes with `cma=0` (E21).
- **NOT IOMMU**: `iommu.passthrough=1` prevents boot entirely (E20).
- **LOAD-DEPENDENT**: memtest alone (minimal initramfs) passes 2048
  pages with full RAM (E27). Only crashes with rootfs + services.
- **Silent reset**: no kernel log, no oops, no watchdog bark. Pure
  power cut from PMIC.

## Physical Memory Map

From bootloader (SMEM ptable via `fastboot oem smem-ptable` + EDL):

```
0x80000000              DDR start (512 MB total)
0x80000000-0x879fffff   Usable (122 MB)
0x87a00000-0x87ffffff   TZ/SMEM/RMTFS (6 MB, no-map in DTS)
0x88000000-0x8d2fffff   Modem (83 MB, no-map, BQ268 override)
0x8d300000-0x8d9fffff   WCNSS (7 MB, no-map, BQ268 override)
0x8da00000-0x8dbfffff   Usable (2 MB)
0x8dc00000-0x8dcfffff   MBA (1 MB, no-map)
0x8dd00000-0x8f5fffff   Usable (25 MB)
0x8f600000-0x8f7fffff   Aboot/LK (2 MB, MEMBASE)
0x90100000-0x9fafffff   Aboot scratch (250 MB, boot.img staging)
0x9ff00000-0x9fffffff   Ramoops (1 MB, no-map in DTS)
0xa0000000              DDR end
```

## CAF 3.18 Bus Bandwidth Voters

| Client    | Master   | ab (MB/s) | ib (MB/s)  | Pattern        |
|-----------|----------|-----------|------------|----------------|
| cpubw     | APPS→EBI | 62-251    | 799-1599   | Always active  |
| gpubw     | GPU→EBI  | 799       | 3199       | Periodic       |
| sdhc1     | SDCC→EBI | 261       | 800        | On SD access   |
| usb2      | USB→EBI  | 80        | 0          | Always on      |
| SPI       | SPI→EBI  | 0         | 128        | Periodic       |

## Interconnect State on Mainline

The MSM8909 interconnect driver probes 3 fabrics:
- `qcom,msm8909-bimc` — memory controller (DDR)
- `qcom,msm8909-pcnoc` — peripheral bus
- `qcom,msm8909-snoc` — system bus

All three have `keep_alive = true` and `sync_state` is disabled (would
drop bus clocks to ~100 MHz DDR without active consumers).

`interconnect_summary` shows ALL nodes at avg=0, peak=0 — no ICC
consumer is voting for bandwidth. The OPP→ICC integration path
(opp-peak-kBps on CPU OPPs + interconnects on CPU nodes) was tested
but `of_icc_get_by_index()` silently fails during OPP table init,
likely due to probe ordering.

Non-critical ICC nodes fail during probe with error -6 (ENXIO) — RPM
firmware doesn't recognize SPDM/DEHR/QDSS_CFG/IMEM_CFG/BIMC_CFG RPM
IDs. These are config-space nodes that don't affect memory bandwidth.

## Experiment Log

All tests use memtest-user unless noted. "crash" = hard PMIC reset.

### E01-E07: mem= binary search
- mem=256M count=1024: PASS
- mem=384M: CRASH
- mem=320M count=1024: PASS, count=2048: CRASH
- mem=352M/336M/328M/324M: all CRASH at count=1024

### E08-E10: DTS no-map experiments
- Various reserved regions: no effect, crashes at count=2048

### E11-E13: Threshold testing
- mem=256M was never truly stable above ~4 MB allocation
- Not rate-dependent, page-count dependent

### E14-E15: Watchdog
- mem=256M + WDT: Bus error (SIGBUS, system stayed up briefly)
- Full RAM + WDT: silent crash, bootlooped

### E16: USB power
- USB cable disconnected: still CRASH

### E17: CAF 3.18 baseline
- 2048 pages, all 4 phases: **ALL PASS, 0 errors**

### E18: Mainline baseline
- mem=256M + WDT: crashes at ~256-512 pages

### E19: maxcpus=1 (single core, full RAM)
- Crashes at 544 pages — **SMP ruled out**

### E20: iommu.passthrough=1 (full RAM)
- Won't boot at all — SMMU required

### E21: cma=0 (full RAM)
- Crashes at 416 pages — **CMA ruled out**

### E22: Static BIMC 400 MHz RPM vote (full RAM)
- Crashes at 352 pages — **DDR clock rate not the cause**

### E23: VDDMX_AO power-domain on BIMC (full RAM)
- 2048 pages: **PASS once** (not reproducible)
- Later tests at same config: crashes at 544-1056 pages
- VDDMX enabling helps but is not sufficient alone

### E24: VDDMX perf state 3 (SVS_SOC)
- Crashes at ~288 pages — **worse** than no perf state

### E25: VDDMX perf state 6 (super_turbo)
- Crashes at ~288 pages — higher voltage makes it worse
- Perf state 7: won't boot

### E26: nosmp (skips smp_prepare_cpus entirely)
- Full RAM: crashes at 544 pages
- mem=256M: crashes at 864 pages
- **SMCCC/SMP init code ruled out**

### E27: Minimal initramfs (no rootfs, no services)
- Full RAM, 2048 pages: **PASS** (but 4096 pages crashes at ~1888)
- Rootfs overhead lowers threshold but crash is fundamental

### E28: BKE bypass for CPU master (full RAM)
- Crashes at ~480 pages — **BKE not the cause**
- Bootloader already has BKE disabled (bypass) for CPU
- Confirmed via `fastboot oem dump-ddr` register dump

### E29: BKE bypass for ALL BIMC masters (CPU, GPU, TCU0, TCU1)
- Crashes at ~512 pages — same threshold
- Bootloader QoS fully preserved, still crashes

### E30: Max bandwidth RPM votes (APPS master + EBI slave)
- INT_MAX: crashes during init
- 1599 MB/s (CAF peak): crashes during init
- 799 MB/s (CAF typical): crashes during init
- **Bandwidth votes make things WORSE** — RPM retunes DDR PLL

### E31: BIMC DDR clock enable via __clk_lookup
- Crashes during init — wrong API (__clk_lookup returns clk_core)
- Concept untested: need proper clock enable approach

## Committed Changes

- `drivers/interconnect/qcom/msm8909.c`:
  - All BIMC ap_owned masters set to NOC_QOS_MODE_BYPASS (preserves
    bootloader QoS config — confirmed correct via register dump)
  - Static BIMC 400 MHz RPM vote REMOVED (was making things worse —
    RPM retunes DDR PLL on any bus rate vote, see E22)
- `arch/arm/boot/dts/qcom/qcom-msm8909.dtsi`:
  - VDDMX_AO power-domain on BIMC node (DDR voltage rail voter)
  - VDDMX_AO power-domain on all 4 CPU nodes (ported from
    msm8916-mainline CPR branch pattern — ensures DDR voltage scales
    with CPU power state transitions)
- `drivers/pmdomain/qcom/rpmpd.c` — Added mx_l3a_vfc (VDDMX floor
  corner) to msm8916 rpmpd descriptor
- `drivers/interconnect/qcom/smd-rpm.c` + `icc-rpm.h` — Added
  qcom_icc_rpm_smd_send_raw() helper
- `include/dt-bindings/power/qcom-rpmpd.h` — Added MSM8916/MSM8909
  VDDMX_VFL defines
- `scripts/test-init.c` — Boot-test init with embedded memtest
- `scripts/dump-kernel-state.sh` — Diagnostic dump script
- `docs/bimc-register-analysis.md` — Full register dump decode

## Key Discoveries (2026-03-15)

1. **BKE bypass is correct but not the fix.** The bootloader leaves
   CPU in bypass (confirmed via register dump at 0x408300). Mainline
   was enabling BKE with zero priorities. Fixed, but crash persists.

2. **Bandwidth votes make things WORSE.** Sending RPM bus bandwidth
   votes (even at CAF-matching levels) causes RPM to retune the BIMC
   PLL (SRC_SEL=2, dedicated RPM-managed PLL). This destabilizes DDR.
   The bootloader's DDR configuration should not be touched.

3. **BIMC DDR clock has enable_count=0.** On CAF, bimc_a_clk has
   enable_count=2 from active bus voters. On mainline, bimc_ddr_clk_src
   is registered in GCC but not exported via dt-bindings — no driver
   can claim it. The clock framework considers it unused.

4. **Register stride confirmed 0x4000.** Both CAF and mainline use
   the same stride. Data at 0x408800 is within port 0's block, not
   a separate port.

5. **STRICT_DEVMEM is off but /dev/mem MMIO reads fail** with "Bad
   address" for BIMC registers. Cannot verify register state from
   userspace on the running kernel.

## Next Steps (Priority Order)

### 1. Read BIMC registers from kernel space (HIGH)
`/dev/mem` can't access BIMC MMIO. Use the regmap that `qnoc_probe`
already creates for BIMC — add regmap reads and print during probe.
Compare with the aboot dump to verify bootloader state is preserved
after kernel boot. This confirms our BKE bypass change works and
reveals if anything else is being modified.

### 2. Investigate RPM DDR power states (HIGH)
The DDR uses a dedicated RPM-managed PLL (BIMC cfg SRC_SEL=2). RPM
may be putting DDR into self-refresh or power-down modes between
accesses. On CAF, the active bus bandwidth voters prevent this. On
mainline, no voters → RPM is free to power-manage DDR aggressively.

Note: we cannot send bus rate/bandwidth RPM votes (E22/E30 showed
this destabilizes DDR). Need an alternative way to prevent aggressive
DDR power management — possibly via RPM sleep set votes or by keeping
a consumer active on the BIMC interconnect path.

### 3. BIMC DDR clock enable_count (HIGH — needs careful approach)
`bimc_ddr_clk_src` has enable_count=0 on mainline vs 2 on CAF. The
clock IS in the GCC array (ID 9, BIMC_DDR_CLK_SRC) but no driver
claims it. Previous attempts to enable it crashed (E31 — wrong API,
CLK_IS_CRITICAL crashed too). The clock framework's enable triggers
the RCG to reconfigure, which touches RPM-managed DDR.

**Caution:** Any clk_prepare_enable on this clock causes RPM to
reconfigure DDR. May need a read-only clock wrapper that reports
the rate without enabling/disabling, just to prevent the "unused
clock" pass from affecting it.

### 4. bwmon hardware compatibility check (MEDIUM)
CAF uses bimc-bwmon2 at 0x408000. Mainline's icc-bwmon.c supports
sdm845-bwmon (v4). Check register compatibility by reading bwmon
registers from aboot (0x408200-0x4082FF). If compatible, adding a
DTS bwmon node gives hardware-driven bandwidth voting that naturally
prevents RPM from power-managing DDR aggressively.

### 5. Fix OPP→ICC integration (MEDIUM)
All ICC consumers show 0/0 bandwidth. `of_icc_get_by_index()` fails
silently during OPP table init. Not the sole root cause but needed
for proper dynamic bandwidth scaling. Would allow cpufreq and
sdhci-msm to vote for DDR bandwidth through the ICC framework.

### 6. Profile rootfs load impact (LOW)
The crash threshold differs between initramfs (~1888 pages) and
rootfs (~480 pages). Identify which kernel subsystems (jbd2, SDHCI
DMA, USB gadget) create enough background DDR traffic to lower the
threshold. May inform which ICC consumers are most important to wire
up first.
