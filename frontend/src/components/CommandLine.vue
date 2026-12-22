<script setup lang="ts">
import { ref } from 'vue'
import { copyText } from '../utils/copyText'
import AppButton from './ui/AppButton.vue'

const props = defineProps<{ command: string }>()
const label = ref('Copy')

async function copy() {
  label.value = (await copyText(props.command)) ? 'Copied' : 'Select and copy it'
  window.setTimeout(() => {
    label.value = 'Copy'
  }, 2500)
}
</script>

<template>
  <div class="command-line">
    <code>{{ command }}</code>
    <AppButton size="sm" type="button" @click="copy">{{ label }}</AppButton>
  </div>
</template>

<style scoped>
.command-line {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 8px 10px;
  margin: 0 0 12px;
  border: 1px solid var(--line);
  border-radius: var(--radius);
  background: var(--bg-input);
}
.command-line code {
  flex: 1;
  min-width: 0;
  overflow-wrap: anywhere;
  font-family: ui-monospace, 'SF Mono', Menlo, monospace;
  font-size: 12px;
  color: var(--text);
}
</style>
