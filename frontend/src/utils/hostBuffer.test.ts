import { describe, expect, test } from 'bun:test'
import {
  availableSizePresets,
  memoryLabel,
  templateSizePreset,
  vmCpuCap,
  vmMemoryCapMB,
} from './hostBuffer'

describe('VM sizes', () => {
  test('an unknown Device sets no limit', () => {
    expect(vmCpuCap(null)).toBeNull()
    const medium = availableSizePresets(vmCpuCap(null), vmMemoryCapMB(null))[1]
    expect(medium).toMatchObject({ id: 'medium', cpu: 4, memGB: 8, diskGB: 64 })
  })

  test('sizes are cut to what the Device can give', () => {
    const presets = availableSizePresets(vmCpuCap(4), vmMemoryCapMB(8192))
    expect(presets.map((p) => [p.cpu, p.memGB])).toEqual([[2, 4], [2, 4], [2, 4]])
  })

  test('less than 1 GB of room is offered in MB, never rounded up', () => {
    const [small] = availableSizePresets(1, 904)
    expect(small.memGB * 1024).toBe(896)
    expect(memoryLabel(small.memGB)).toBe('896 MB')
  })

  test('a Template brings its own size', () => {
    const recommended = templateSizePreset({ cpuCount: 1, memoryMB: 512, diskSizeGB: 8 })
    const presets = availableSizePresets(8, 16384, recommended)
    expect(presets.map((p) => p.id)).toEqual(['recommended', 'small', 'medium', 'large'])
    expect(presets[0]).toMatchObject({ cpu: 1, memGB: 0.5, diskGB: 8 })
    expect(memoryLabel(presets[0].memGB)).toBe('512 MB')
  })
})
