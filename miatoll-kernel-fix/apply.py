#!/usr/bin/env python3
"""Recovery-specific kernel fixes applied by the Erabous kernel workflow."""

from pathlib import Path


def patch_audio_notifier():
    """Fall back to the SSR notifier when PDR service is UNINITIALISED.

    Recovery boots ADSP before the modem/service-locator exists, so the PDR
    service never becomes ready. audio_notifier_register() then left every
    ADSP client (apr.c) unregistered on any service; apr_adsp_up() never ran,
    q6core never populated its children and the ASoC sound card never
    registered. Fall through to the SSR service instead.
    """
    p = Path("techpack/audio/4.0/dsp/audio_notifier.c")
    s = p.read_text()
    old = ("\t\tif (service_data[service][domain].state == UNINIT_SERVICE)\n"
           "\t\t\tgoto done;\n")
    new = ("\t\t/* recovery may boot ADSP before service-locator: fall back to SSR */\n"
           "\t\tif (service_data[service][domain].state == UNINIT_SERVICE)\n"
           "\t\t\tcontinue;\n")
    if old in s:
        p.write_text(s.replace(old, new, 1))
        print("patched", p)
    elif "fall back to SSR" not in s:
        raise SystemExit("audio_notifier UNINIT_SERVICE pattern not found")


def patch_kgsl_iommu():
    """Reuse freed global page-table slots and reset them on each probe.

    kgsl_iommu_remove_global() only NULLs the slot entry without lowering
    global_pt_count, so every failed/deferred kgsl probe (kgsl defers at boot
    until a615_zap firmware loads, then aera-gpu.sh rebinds it) leaks slots.
    After 32 leaked slots the global GPU buffers fail to map with WARN_ON in
    kgsl_iommu_add_global and EGL init dies with EGL_BAD_ALLOC.
    """
    p = Path("drivers/gpu/msm/kgsl_iommu.c")
    s = p.read_text()
    if "kgsl_iommu_global_slot_reuse" in s:
        return
    old = "\tu32 bit, start = 0;\n\tu64 size = kgsl_memdesc_footprint(memdesc);\n"
    new = "\tu32 bit, start = 0;\n\tint i;\n\tu64 size = kgsl_memdesc_footprint(memdesc);\n"
    if old not in s:
        raise SystemExit("kgsl add_global header not found")
    s = s.replace(old, new, 1)
    old = ("\tif (WARN_ON(global_pt_count >= GLOBAL_PT_ENTRIES))\n"
           "\t\treturn;\n\n"
           "\tif (WARN_ON(size > KGSL_IOMMU_GLOBAL_MEM_SIZE))\n"
           "\t\treturn;\n")
    new = ("\t/* kgsl_iommu_global_slot_reuse */\n"
           "\tif (WARN_ON(size > KGSL_IOMMU_GLOBAL_MEM_SIZE))\n"
           "\t\treturn;\n")
    if old not in s:
        raise SystemExit("kgsl add_global warn block not found")
    s = s.replace(old, new, 1)
    old = ("\tglobal_pt_entries[global_pt_count].memdesc = memdesc;\n"
           "\tstrlcpy(global_pt_entries[global_pt_count].name, name,\n"
           "\t\t\tsizeof(global_pt_entries[global_pt_count].name));\n"
           "\tglobal_pt_count++;\n")
    new = ("\tfor (i = 0; i < global_pt_count; i++)\n"
           "\t\tif (global_pt_entries[i].memdesc == NULL)\n"
           "\t\t\tbreak;\n"
           "\tif (i == global_pt_count) {\n"
           "\t\tif (WARN_ON(global_pt_count >= GLOBAL_PT_ENTRIES)) {\n"
           "\t\t\tbitmap_clear(global_map, bit, size >> PAGE_SHIFT);\n"
           "\t\t\tmemdesc->gpuaddr = 0;\n"
           "\t\t\tmemdesc->priv &= ~KGSL_MEMDESC_GLOBAL;\n"
           "\t\t\treturn;\n"
           "\t\t}\n"
           "\t\tglobal_pt_count++;\n"
           "\t}\n"
           "\tglobal_pt_entries[i].memdesc = memdesc;\n"
           "\tstrlcpy(global_pt_entries[i].name, name,\n"
           "\t\tsizeof(global_pt_entries[i].name));\n")
    if old not in s:
        raise SystemExit("kgsl add_global tail not found")
    s = s.replace(old, new, 1)
    old = ("static int kgsl_iommu_init(struct kgsl_mmu *mmu)\n"
           "{\n"
           "\tstruct kgsl_device *device = KGSL_MMU_DEVICE(mmu);\n"
           "\tstruct kgsl_iommu *iommu = _IOMMU_PRIV(mmu);\n"
           "\tstruct kgsl_iommu_context *ctx = &iommu->ctx[KGSL_IOMMU_CONTEXT_USER];\n"
           "\tint status;\n\n"
           "\tmmu->features |= KGSL_MMU_PAGED;\n")
    new = ("static int kgsl_iommu_init(struct kgsl_mmu *mmu)\n"
           "{\n"
           "\tstruct kgsl_device *device = KGSL_MMU_DEVICE(mmu);\n"
           "\tstruct kgsl_iommu *iommu = _IOMMU_PRIV(mmu);\n"
           "\tstruct kgsl_iommu_context *ctx = &iommu->ctx[KGSL_IOMMU_CONTEXT_USER];\n"
           "\tint status, gi;\n\n"
           "\t/* kgsl_iommu_global_slot_reuse: start each probe with a clean table */\n"
           "\tfor (gi = 0; gi < GLOBAL_PT_ENTRIES; gi++)\n"
           "\t\tglobal_pt_entries[gi].memdesc = NULL;\n"
           "\tbitmap_zero(global_map, GLOBAL_MAP_PAGES);\n"
           "\tglobal_pt_count = 0;\n\n"
           "\tmmu->features |= KGSL_MMU_PAGED;\n")
    if old not in s:
        raise SystemExit("kgsl_iommu_init prologue not found")
    s = s.replace(old, new, 1)
    p.write_text(s)
    print("patched", p)


if __name__ == "__main__":
    patch_audio_notifier()
    patch_kgsl_iommu()
