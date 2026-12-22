<script setup lang="ts">
import { ref } from 'vue'
import { apiErrorMessage } from '../api/errors'
import { useAuthStore } from '../stores/auth'
import { DEVICE_LABEL } from '../utils/terminology'
import { formatSignInCode, isCompleteSignInCode, SIGN_IN_CODE_COMMAND } from '../utils/signInCode'
import AppButton from './ui/AppButton.vue'
import FormError from './ui/FormError.vue'

const emit = defineEmits<{ 'signed-in': [] }>()

const auth = useAuthStore()
const code = ref('')
const error = ref('')
const loading = ref(false)

function onInput(event: Event) {
  code.value = formatSignInCode((event.target as HTMLInputElement).value)
}

async function submit() {
  if (!isCompleteSignInCode(code.value) || loading.value) return
  error.value = ''
  loading.value = true
  try {
    await auth.loginWithCode(code.value)
    emit('signed-in')
  } catch (e: any) {
    error.value =
      e?.response?.status === 401
        ? 'That code did not work. It may be used or too old. Run the command again for a new one.'
        : apiErrorMessage(e, 'Could not check the code')
  } finally {
    loading.value = false
  }
}
</script>

<template>
  <form class="code-form" @submit.prevent="submit">
    <label for="sign-in-code">One-time code</label>
    <input
      id="sign-in-code"
      :value="code"
      type="text"
      autocomplete="one-time-code"
      autocapitalize="characters"
      spellcheck="false"
      placeholder="XXXX-XXXX"
      @input="onInput"
    />
    <p class="hint">
      To get a code, run <code>{{ SIGN_IN_CODE_COMMAND }}</code> on the {{ DEVICE_LABEL }}.
      Leave out <code>sudo</code> on Windows.
    </p>
    <FormError v-if="error" :message="error" />
    <AppButton
      type="submit"
      variant="primary"
      :disabled="!isCompleteSignInCode(code)"
      :loading="loading"
    >{{ loading ? 'Checking...' : 'Use code' }}</AppButton>
  </form>
</template>

<style scoped>
.code-form label {
  display: block;
  font-size: 12px;
  color: var(--text-dim);
  margin-bottom: 6px;
}
.code-form input {
  width: 100%;
  font-family: ui-monospace, 'SF Mono', Menlo, monospace;
  font-size: 18px;
  letter-spacing: 0.12em;
}
.hint {
  margin: 8px 0 14px;
  font-size: 12.5px;
  line-height: 1.5;
  color: var(--text-dim);
}
.hint code {
  color: var(--text);
}
</style>
