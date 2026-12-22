<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { apiErrorMessage } from '../api/errors'
import {
  getSecureAddress,
  issueMoveCode,
  turnOnTailscaleAddress,
  type SecureAddressSource,
  type SecureAddressStatus,
} from '../api/secureAddress'
import { getSetupStatus } from '../api/setup'
import {
  checkSecureAddress,
  isLoopbackHostname,
  moveUrl,
  parseSecureAddress,
  tunnelCommand,
  type MovePath,
} from '../utils/secureAddress'
import { DEVICE_LABEL } from '../utils/terminology'
import { servePort } from '../utils/webauthn'
import CommandLine from './CommandLine.vue'
import AppButton from './ui/AppButton.vue'
import FormError from './ui/FormError.vue'

const props = defineProps<{ source: SecureAddressSource }>()
defineEmits<{ later: [] }>()

type Choice = 'tailscale' | 'domain' | 'tunnel' | 'later'

const choice = ref<Choice | null>(null)
const status = ref<SecureAddressStatus | null>(null)
const instance = ref('')
const loading = ref(true)
const busy = ref(false)
const error = ref('')
const approveUrl = ref('')
const command = ref('')
const typedAddress = ref('')
/** An address this computer could not open. */
const unreachable = ref('')
/** Goes up with each new choice, so an answer about an earlier one is dropped. */
let attempt = 0

const movePath: MovePath = props.source === 'setup' ? '/setup' : '/login'
const pageHostname = window.location.hostname
const onDevice = isLoopbackHostname(pageHostname)
const port = computed(() => status.value?.port ?? Number(servePort(window)))
const localUrl = computed(() => `http://localhost:${port.value}`)
const tunnel = computed(() => tunnelCommand(pageHostname, port.value))
const tailscale = computed(() => status.value?.tailscale)
const tailscaleUrl = computed(() => tailscale.value?.url || '')

onMounted(async () => {
  await refresh()
  if (tailscaleUrl.value) choice.value = 'tailscale'
})

async function refresh() {
  loading.value = true
  error.value = ''
  try {
    const [address, server] = await Promise.all([getSecureAddress(props.source), getSetupStatus()])
    status.value = address
    instance.value = server.instance ?? ''
    if (address.tailscale.url) {
      approveUrl.value = ''
      command.value = ''
    }
    if (address.secureUrl && !typedAddress.value && address.secureUrl !== address.tailscale.url) {
      typedAddress.value = address.secureUrl
    }
  } catch (e: unknown) {
    error.value = apiErrorMessage(e, `Could not ask the ${DEVICE_LABEL}`)
  } finally {
    loading.value = false
  }
}

function pick(next: Choice) {
  attempt += 1
  busy.value = false
  choice.value = next
  error.value = ''
  unreachable.value = ''
}

async function turnOnTailscale() {
  const mine = ++attempt
  busy.value = true
  error.value = ''
  approveUrl.value = ''
  command.value = ''
  try {
    const result = await turnOnTailscaleAddress(props.source)
    if (mine !== attempt) return
    approveUrl.value = result.approveUrl || ''
    command.value = result.command || ''
    if (result.url) await refresh()
  } catch (e: unknown) {
    if (mine === attempt) error.value = apiErrorMessage(e, 'Could not turn on the Tailscale address')
  } finally {
    if (mine === attempt) busy.value = false
  }
}

/**
 * Goes there with a code only when this computer sees this same BarkVisor answer.
 * `trusted` skips that for the address the Device itself turned on: a browser may refuse
 * the check, for example from a page on a public address.
 */
async function moveTo(origin: string, trusted = false) {
  const mine = ++attempt
  busy.value = true
  error.value = ''
  unreachable.value = ''
  try {
    const seen = trusted ? 'same' : await checkSecureAddress(origin, instance.value)
    if (mine !== attempt) return
    if (seen === 'unreachable') {
      unreachable.value = origin
      return
    }
    if (seen === 'other') {
      error.value = `Something else answers at ${origin}, not this ${DEVICE_LABEL}. Check where the address points.`
      return
    }
    const code = await issueMoveCode(props.source)
    if (mine === attempt) window.location.assign(moveUrl(origin, movePath, code))
  } catch (e: unknown) {
    if (mine === attempt) error.value = apiErrorMessage(e, 'Could not move to the new address')
  } finally {
    if (mine === attempt) busy.value = false
  }
}

async function useTypedAddress() {
  const parsed = parseSecureAddress(typedAddress.value)
  if ('problem' in parsed) {
    error.value = parsed.problem
    unreachable.value = ''
    return
  }
  await moveTo(parsed.origin)
}
</script>

<template>
  <div class="chooser">
    <template v-if="onDevice">
      <p class="lead">Passkeys work at localhost, not at {{ pageHostname }}. It is the same page.</p>
      <a class="open-link" :href="localUrl">Open {{ localUrl }}</a>
    </template>
    <template v-else>
      <p class="lead">
        A passkey works only at a secure address, and this page does not have one yet. Choose how
        you will open BarkVisor from now on.
      </p>

      <div class="option" :class="{ open: choice === 'tailscale' }">
        <button type="button" class="head" :aria-expanded="choice === 'tailscale'" @click="pick('tailscale')">
          <span class="t">With Tailscale</span>
          <span class="d">Works from anywhere, on computers that run Tailscale.</span>
        </button>
        <div v-if="choice === 'tailscale'" class="body">
          <p v-if="loading" class="note">Looking for Tailscale on the {{ DEVICE_LABEL }}...</p>
          <template v-else-if="!tailscale?.installed">
            <p class="note">
              Tailscale is not on this {{ DEVICE_LABEL }} yet. Install it from
              <a href="https://tailscale.com/download" target="_blank" rel="noopener">tailscale.com/download</a>
              on the {{ DEVICE_LABEL }} and on this computer, and sign in on both.
            </p>
            <AppButton type="button" @click="refresh">Check again</AppButton>
          </template>
          <template v-else-if="!tailscale.connected">
            <p class="note">Tailscale is not connected on this {{ DEVICE_LABEL }}. Run this there and sign in:</p>
            <CommandLine command="sudo tailscale up" />
            <AppButton type="button" @click="refresh">Check again</AppButton>
          </template>
          <template v-else-if="tailscaleUrl">
            <p class="note">
              <strong>{{ tailscaleUrl }}</strong> is on. It opens on computers that are signed in to
              your Tailscale network.
            </p>
            <AppButton type="button" variant="primary" :loading="busy" @click="moveTo(tailscaleUrl)">
              {{ busy ? 'Checking...' : 'Continue there' }}
            </AppButton>
          </template>
          <template v-else-if="command">
            <p class="note">BarkVisor may not change Tailscale here. Run this on the {{ DEVICE_LABEL }}:</p>
            <CommandLine :command="command" />
            <AppButton type="button" @click="refresh">Check again</AppButton>
          </template>
          <template v-else-if="approveUrl">
            <p class="note">
              Tailscale asks you to allow HTTPS for your network once. Open its page, allow it, then
              come back.
            </p>
            <div class="row">
              <a class="open-link" :href="approveUrl" target="_blank" rel="noopener">Open Tailscale</a>
              <AppButton type="button" :loading="busy" @click="turnOnTailscale">
                {{ busy ? 'Checking...' : 'I allowed it' }}
              </AppButton>
            </div>
          </template>
          <template v-else>
            <p class="note">
              This gives the {{ DEVICE_LABEL }} the address <strong>https://{{ tailscale.name }}</strong>.
              Only your Tailscale network can open it, but the name itself goes on a public list of
              certificates that anyone can read.
            </p>
            <AppButton type="button" variant="primary" :loading="busy" @click="turnOnTailscale">
              {{ busy ? 'Turning on...' : 'Turn on this address' }}
            </AppButton>
          </template>
        </div>
      </div>

      <div class="option" :class="{ open: choice === 'domain' }">
        <button type="button" class="head" :aria-expanded="choice === 'domain'" @click="pick('domain')">
          <span class="t">With my own domain</span>
          <span class="d">For a domain with HTTPS that you already point at this {{ DEVICE_LABEL }}.</span>
        </button>
        <form v-if="choice === 'domain'" class="body" @submit.prevent="useTypedAddress">
          <p class="note">
            Your web server, such as Caddy or nginx, takes care of HTTPS and passes requests on to
            port {{ port }} on this {{ DEVICE_LABEL }}.
          </p>
          <label for="secure-address">Address</label>
          <input
            id="secure-address"
            v-model="typedAddress"
            type="text"
            inputmode="url"
            autocomplete="off"
            autocapitalize="none"
            spellcheck="false"
            placeholder="bark.example.com"
          />
          <AppButton type="submit" variant="primary" :loading="busy">
            {{ busy ? 'Checking...' : 'Continue there' }}
          </AppButton>
        </form>
      </div>

      <div class="option" :class="{ open: choice === 'tunnel' }">
        <button type="button" class="head" :aria-expanded="choice === 'tunnel'" @click="pick('tunnel')">
          <span class="t">With a tunnel from this computer</span>
          <span class="d">Nothing to set up if you can use SSH. You start it each time.</span>
        </button>
        <div v-if="choice === 'tunnel'" class="body">
          <p class="note">
            Run this on the computer you are using now, with your user name on the
            {{ DEVICE_LABEL }}, and leave it open:
          </p>
          <CommandLine :command="tunnel" />
          <a class="open-link" :href="localUrl">Then open {{ localUrl }}</a>
          <p class="note after">A passkey you add there works only through the tunnel.</p>
        </div>
      </div>

      <div v-if="source === 'setup'" class="option" :class="{ open: choice === 'later' }">
        <button type="button" class="head" :aria-expanded="choice === 'later'" @click="pick('later')">
          <span class="t">Decide later</span>
          <span class="d">Finish setup without a passkey.</span>
        </button>
        <div v-if="choice === 'later'" class="body">
          <p class="note">
            Until you add a passkey, every sign-in takes a new one-time code from the
            {{ DEVICE_LABEL }}. You can add one any time under Settings, Passkeys.
          </p>
          <AppButton type="button" variant="primary" @click="$emit('later')">Continue without a passkey</AppButton>
        </div>
      </div>

      <div v-if="unreachable" class="unreachable">
        <p>
          This browser could not reach {{ unreachable }}.
          <template v-if="choice === 'tailscale'">
            Is Tailscale running on this computer? A new address can also take a minute to start.
          </template>
          <template v-else>
            Check the address and its certificate. If you open it anyway, it asks for a new
            one-time code.
          </template>
        </p>
        <button
          v-if="choice === 'tailscale'"
          type="button"
          class="open-link"
          @click="moveTo(unreachable, true)"
        >Open it anyway</button>
        <a v-else class="open-link" :href="unreachable + movePath">Open it anyway</a>
      </div>
      <FormError v-if="error" :message="error" />
    </template>
  </div>
</template>

<style scoped>
.chooser {
  margin-bottom: 12px;
}
.lead {
  margin: 0 0 14px;
  font-size: 13px;
  line-height: 1.5;
  color: var(--text-dim);
}
.option {
  border: 1px solid var(--line);
  border-radius: var(--radius);
  margin-bottom: 8px;
}
.option.open {
  border-color: var(--accent);
}
.head {
  display: block;
  width: 100%;
  padding: 11px 14px;
  border: 0;
  background: none;
  color: var(--text);
  font: inherit;
  text-align: left;
  cursor: pointer;
}
.head:focus-visible {
  outline: 2px solid var(--accent);
  outline-offset: 2px;
}
.head .t {
  display: block;
  font-size: 13.5px;
  font-weight: 600;
}
.head .d {
  display: block;
  font-size: 12px;
  color: var(--text-dim);
}
.body {
  padding: 2px 14px 14px;
}
.body label {
  display: block;
  margin-bottom: 6px;
  font-size: 12px;
  color: var(--text-dim);
}
.body input {
  width: 100%;
  margin-bottom: 12px;
}
.note {
  margin: 0 0 12px;
  font-size: 13px;
  line-height: 1.5;
  color: var(--text-secondary);
}
.note strong {
  color: var(--text);
  overflow-wrap: anywhere;
}
.note.after {
  margin: 12px 0 0;
}
.row {
  display: flex;
  align-items: center;
  gap: 14px;
}
.note a,
.open-link {
  padding: 0;
  border: 0;
  background: none;
  color: var(--accent);
  font-size: 13px;
  cursor: pointer;
}
.unreachable {
  margin: 12px 0;
  padding: 10px 14px;
  border: 1px solid var(--amber);
  border-radius: var(--radius);
}
.unreachable p {
  margin: 0 0 6px;
  font-size: 13px;
  line-height: 1.5;
}
</style>
