# Plan: BQ268 Memory Stability on Mainline

## Goal
Eliminate silent PMIC hard-resets during sustained page allocation on
mainline 6.x. Same hardware is fully stable on CAF 3.18.

## Status: ROOT CAUSE NOT YET IDENTIFIED

### What we tried and ruled out

**DDR bandwidth voting (disproven as sole cause):**
- Added static 400 MHz BIMC RPM vote at ICC probe
  (`drivers/interconnect/qcom/msm8909.c` — msm8909_noc_probe)
- Result: crash still occurs at ~352 pages with full RAM
- The vote itself succeeds (no RPM error), but doesn't prevent the crash
- Conclusion: **DDR bandwidth is not the root cause**, or there is an
  additional factor beyond bus clock rate

**OPP→ICC dynamic bandwidth voting (not working):**
- Added `opp-peak-kBps` to CPU OPPs + `interconnects` on CPU nodes
- Added SDHCI OPP table + `operating-points-v2` on sdhc_1
- Added `interconnects` on USB node
- Result: `interconnect_summary` shows ALL nodes at avg=0, peak=0
- The OPP framework creates OPP tables but doesn't set up ICC paths
- Likely cause: `of_icc_get_by_index()` failing silently during OPP
  table allocation, or probe ordering issue
- **Reverted** — these changes produce no votes and may cause subtle
  probe issues

**Other ruled-out factors (from memory-stability.md):**
- Not faulty hardware (CAF 3.18 passes memtest, E17)
- Not address-dependent (crashes with mem=256M too)
- Not write-speed dependent (/dev/urandom vs /dev/zero)
- Not USB power (crashes with cable disconnected, E16)
- Not clock gating (clk_ignore_unused didn't help)

### Current state of the code
- `drivers/interconnect/qcom/msm8909.c`: custom msm8909_noc_probe()
  sends 400 MHz BIMC vote. Harmless, keeps it for now.
- `arch/arm/boot/dts/qcom/qcom-msm8909.dtsi`: reverted to upstream
- `justfile`: mem=256M workaround back in place
- `scripts/dump-kernel-state.sh`: diagnostic dump script

### CAF 3.18 clock state (dumped from device)
```
bimc_a_clk:   400 MHz, enable_count=2 (active voters: msmbus, USB)
bimc_clk:     15.4 MHz (sleep vote)
snoc_a_clk:   200 MHz, enable_count=2
pcnoc_a_clk:  100 MHz, enable_count=3
a7ssmux:      800 MHz (CPU, from gpll0_ao)
```

### CAF 3.18 bus bandwidth voters
| Client    | Master   | ab (MB/s) | ib (MB/s)  | Pattern        |
|-----------|----------|-----------|------------|----------------|
| cpubw     | APPS→EBI | 62-251    | 799-1599   | Always active  |
| gpubw     | GPU→EBI  | 799       | 3199       | Periodic       |
| sdhc1     | SDCC→EBI | 261       | 800        | On SD access   |
| usb2      | USB→EBI  | 80        | 0          | Always on      |
| SPI       | SPI→EBI  | 0         | 128        | Periodic       |

### Mainline clock state (from device)
```
bimc_ddr_clk_src:    800 MHz, enable_count=0
pcnoc_bfdcd_clk_src: 100 MHz
bimc_gpu_clk_src:    267 MHz, enable_count=0
```
Note: bimc_ddr_clk_src shows 800 MHz but enable_count=0 — the clock
framework doesn't "own" it. Our RPM vote may be keeping it alive
outside the framework.

---

## Investigation leads (prioritized)

### 1. IOMMU/SMMU (HIGH)
Mainline enables SMMU with `iommu: Default domain type: Translated`.
CAF 3.18 may not enable SMMU for all devices. SMMU page table walks
during page fault handling could trigger the crash.

**Test:** `iommu.passthrough=1` on cmdline
**Status:** Built but couldn't boot reliably to test. Need stable
baseline first.

### 2. SMP / cache coherency (HIGH)
Multi-core cache coherency issues could cause memory corruption during
page allocation across cores.

**Test:** `maxcpus=1` on cmdline

### 3. Power domain differences (MEDIUM)
`PM: genpd: Disabling unused power domains` appears in mainline dmesg.
CAF may keep power domains active that mainline disables.

**Test:** Dump power domain state on both kernels, compare.

### 4. CMA interaction (MEDIUM)
CMA reserves 16 MB. Under memory pressure, CMA migration could interact
badly with other subsystems.

**Test:** CONFIG_CMA=n or `cma=0` on cmdline

### 5. Memory init differences (LOW)
`mem auto-init: stack:all(zero), heap alloc:off, heap free:off`
Try `init_on_alloc=1` to pre-zero pages.

### 6. GCC sync_state clock gating (LOW)
```
gcc-msm8909: sync_state() pending due to 7708000.audio-controller
gcc-msm8909: sync_state() pending due to 771c000.audio-codec
```
GCC holds clocks until sync_state completes. Audio devices never
probe (no driver), so sync_state stays pending. This might prevent
certain clocks from being gated. Not likely the cause, but worth
noting.

### 7. OPP→ICC integration (DEFERRED)
The OPP framework isn't creating ICC paths for any device. This is a
real bug but not the crash root cause. Fix after stability is achieved.

Debug approach: Add printk to `dev_pm_opp_of_find_icc_paths()` to
trace why `of_icc_get_by_index()` isn't returning paths.

---

## Next steps

1. Flash current build (mem=256M + static BIMC vote) to confirm
   stable baseline
2. Test `maxcpus=1` — if crash goes away, it's cache coherency
3. Test `iommu.passthrough=1` — if crash goes away, it's SMMU
4. Test `cma=0` — rule out CMA
5. Compare `/proc/iomem` between CAF and mainline
6. If none of the above help, do a more detailed comparison of what
   CAF 3.18 initializes vs mainline (regulators, clocks, power
   domains, QoS registers)
