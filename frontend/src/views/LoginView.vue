<script setup lang="ts">
import { apiErrorMessage } from '../api/errors'
import { computed, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { getSetupStatus } from '../api/setup'
import { useAuthStore } from '../stores/auth'
import AppButton from '../components/ui/AppButton.vue'
import FormError from '../components/ui/FormError.vue'
import { isLoopbackHostname, takeMoveCode, tunnelCommand } from '../utils/secureAddress'
import { isPasskeyAvailable, passkeyBlock, servePort } from '../utils/webauthn'
import CommandLine from '../components/CommandLine.vue'
import PasskeyBlocked from '../components/PasskeyBlocked.vue'
import SignInCodeForm from '../components/SignInCodeForm.vue'
import { DEVICE_LABEL } from '../utils/terminology'

const auth = useAuthStore()
const router = useRouter()
const error = ref('')
const passkeyLoading = ref(false)
const showPasskey = isPasskeyAvailable()
const blocked = passkeyBlock()
const addressBlocked = blocked?.kind === 'address'
const useCode = ref(addressBlocked)
const secureUrl = ref('')
const port = Number(servePort(window))
const localUrl = `http://localhost:${port}`
const onDevice = isLoopbackHostname(window.location.hostname)
const tunnel = computed(() => tunnelCommand(window.location.hostname, port))

onMounted(async () => {
  const code = takeMoveCode(window.location, window.history)
  if (code) {
    try {
      await auth.loginWithCode(code)
      router.replace('/settings?tab=passkeys')
      return
    } catch {
      error.value = 'The code that brought you here is too old. Enter a new one.'
      useCode.value = true
    }
  }
  if (!addressBlocked) return
  try {
    secureUrl.value = (await getSetupStatus()).secureUrl || ''
  } catch {
    // The code form below works without it.
  }
})

async function signInWithPasskey() {
  error.value = ''
  passkeyLoading.value = true
  try {
    await auth.loginWithPasskey()
    router.push('/vms')
  } catch (e: any) {
    error.value = apiErrorMessage(e, 'Passkey sign-in failed')
  } finally {
    passkeyLoading.value = false
  }
}
</script>

<template>
  <div class="login-page">
    <div class="login-shell">
      <div class="login-topbar">
        <svg width="22" height="22" viewBox="0 0 22 22" aria-hidden="true">
          <rect width="22" height="22" rx="4" fill="#0090f8" />
          <path
            d="M6.5 9v4M10 6.5v9M13.5 9.5v3M17 7.5v7"
            stroke="#fff"
            stroke-width="1.7"
            stroke-linecap="round"
            fill="none"
          />
        </svg>
        <span class="login-tag">Web console</span>
      </div>
      <div class="login-card">
        <div class="login-eyebrow">Operator sign-in</div>
        <h1>BarkVisor</h1>
        <p class="login-subtitle">
          Virtual machines, devices, and local models — one console for your Home.
        </p>
        <FormError v-if="error" class="login-error" :message="error" />
        <AppButton
          v-if="showPasskey"
          type="button"
          variant="primary"
          icon="key"
          class="login-btn"
          :loading="passkeyLoading"
          loading-text="Waiting for passkey..."
          @click="signInWithPasskey"
        >Sign in with passkey</AppButton>
        <PasskeyBlocked v-else-if="blocked && !addressBlocked" :block="blocked" />
        <p v-else-if="onDevice" class="login-note">
          Your passkey works at <a :href="localUrl">{{ localUrl }}</a>, not at this address.
        </p>
        <p v-else-if="secureUrl" class="login-note">
          Your passkey works at <a :href="secureUrl">{{ secureUrl }}</a>, not at this address.
        </p>
        <div class="login-code">
          <SignInCodeForm v-if="useCode" @signed-in="router.push('/vms')" />
          <button v-else type="button" class="login-code-link" @click="useCode = true">
            Use a one-time code instead
          </button>
          <div v-if="addressBlocked && !onDevice && !secureUrl" class="login-tunnel">
            <p class="login-note">
              If you added your passkey on the {{ DEVICE_LABEL }} itself, run this on your computer and open
              <a :href="localUrl">{{ localUrl }}</a>:
            </p>
            <CommandLine :command="tunnel" />
          </div>
        </div>
      </div>
      <div class="login-foot">Made with ❤️ in SF</div>
    </div>
  </div>
</template>

<style scoped>
.login-page {
  --l-mono: ui-monospace, 'SF Mono', Menlo, monospace;
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 100vh;
  padding: 32px 20px;
  background:
    radial-gradient(1000px 480px at 78% -12%, var(--main-gradient-1), transparent 65%),
    radial-gradient(820px 420px at 6% 108%, var(--main-gradient-2), transparent 60%),
    var(--bg);
}
.login-shell {
  width: min(400px, 100%);
}
.login-topbar {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-bottom: 14px;
  padding: 0 2px;
}
.login-topbar svg {
  display: block;
}
.login-tag {
  font-family: var(--l-mono);
  font-size: 10.5px;
  color: var(--text-dim);
  border: 1px solid var(--line);
  border-radius: var(--radius);
  padding: 2px 7px;
  letter-spacing: 0.06em;
  text-transform: uppercase;
}
.login-card {
  background: var(--bg-card);
  backdrop-filter: var(--glass-blur-lg);
  border: 1px solid var(--border-glass);
  border-radius: var(--radius);
  box-shadow: var(--shadow-lg);
  padding: 30px 32px 28px;
}
.login-eyebrow {
  font-family: var(--l-mono);
  font-size: 10.5px;
  letter-spacing: 0.14em;
  text-transform: uppercase;
  color: var(--accent);
  margin-bottom: 8px;
}
.login-card h1 {
  font-size: 26px;
  font-weight: 700;
  letter-spacing: -0.02em;
  margin-bottom: 6px;
}
.login-subtitle {
  color: var(--text-dim);
  font-size: 13px;
  margin-bottom: 24px;
}
.login-card input:focus {
  border-color: var(--accent);
  box-shadow: 0 0 0 3px var(--accent-glow);
}
.login-btn {
  width: 100%;
  height: 40px;
  font-size: 13.5px;
  margin-top: 4px;
}


.login-note {
  margin: 0 0 12px;
  font-size: 13px;
  line-height: 1.5;
  color: var(--text-secondary);
}
.login-note a {
  color: var(--accent);
  overflow-wrap: anywhere;
}
.login-tunnel {
  margin-top: 20px;
  padding-top: 16px;
  border-top: 1px solid var(--line);
}
.login-code {
  margin-top: 16px;
}
.login-code-link {
  padding: 0;
  border: 0;
  background: none;
  color: var(--accent);
  font-size: 13px;
  cursor: pointer;
}
.login-foot {
  margin-top: 14px;
  text-align: center;
  font-family: var(--l-mono);
  font-size: 10.5px;
  letter-spacing: 0.05em;
  color: var(--text-dim);
}
@media (max-width: 480px) {
  .login-page {
    padding: 24px 16px;
  }
  .login-card {
    padding: 24px 20px;
  }
}
</style>
