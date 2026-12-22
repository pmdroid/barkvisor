export const HOST_CPU_RESERVE = 2
export const HOST_MEMORY_RESERVE_MB = 4096

export function hostCPUReserve(hostCpuCount: number): number {
  const host = typeof hostCpuCount === 'number' && hostCpuCount >= 1 ? hostCpuCount : 1
  if (host <= 1) return 0
  if (host < 4) return 1
  return HOST_CPU_RESERVE
}

/** Null means the Device has not answered yet, so there is no limit to apply. */
export function vmCpuCap(hostCpuCount: number | null | undefined): number | null {
  if (typeof hostCpuCount !== 'number' || hostCpuCount < 1) return null
  return Math.max(1, hostCpuCount - hostCPUReserve(hostCpuCount))
}

export function vmMemoryCapMB(hostMemoryMB: number | null | undefined): number | null {
  if (hostMemoryMB == null || hostMemoryMB < 128) return null
  return Math.max(128, hostMemoryMB - HOST_MEMORY_RESERVE_MB)
}

export type SizePreset = {
  id: string
  label: string
  cpu: number
  memGB: number
  diskGB: number
}

export const SIZE_PRESETS: SizePreset[] = [
  { id: 'small', label: 'Small', cpu: 2, memGB: 4, diskGB: 32 },
  { id: 'medium', label: 'Medium', cpu: 4, memGB: 8, diskGB: 64 },
  { id: 'large', label: 'Large', cpu: 8, memGB: 16, diskGB: 128 },
]

/** Whole GB when there is room for one, otherwise steps of 128 MB. */
function clampMemGB(memGB: number, memCapMB: number | null): number {
  if (memCapMB == null || memGB * 1024 <= memCapMB) return memGB
  if (memCapMB >= 1024) return Math.floor(memCapMB / 1024)
  return Math.max(128, Math.floor(memCapMB / 128) * 128) / 1024
}

export function clampPreset(
  preset: SizePreset,
  cpuCap: number | null,
  memCapMB: number | null,
): SizePreset {
  return {
    ...preset,
    cpu: cpuCap != null ? Math.min(preset.cpu, cpuCap) : preset.cpu,
    memGB: clampMemGB(preset.memGB, memCapMB),
    diskGB: preset.diskGB,
  }
}

export const RECOMMENDED_PRESET_ID = 'recommended'

/** The size a Template asks for, offered beside the three fixed sizes. */
export function templateSizePreset(template: {
  cpuCount: number
  memoryMB: number
  diskSizeGB: number
}): SizePreset {
  return {
    id: RECOMMENDED_PRESET_ID,
    label: 'Recommended',
    cpu: template.cpuCount,
    memGB: template.memoryMB / 1024,
    diskGB: template.diskSizeGB,
  }
}

export function availableSizePresets(
  cpuCap: number | null,
  memCapMB: number | null,
  recommended: SizePreset | null = null,
): SizePreset[] {
  const presets = recommended ? [recommended, ...SIZE_PRESETS] : SIZE_PRESETS
  return presets.map((preset) => clampPreset(preset, cpuCap, memCapMB))
}

export function memoryLabel(memGB: number): string {
  return memGB < 1 ? `${Math.round(memGB * 1024)} MB` : `${memGB} GB`
}

export function presetMatches(cpu: number, memGB: number, preset: SizePreset): boolean {
  return preset.cpu === cpu && preset.memGB === memGB
}
