import { createRouter, createWebHistory } from 'vue-router'
import { useAuthStore } from '../stores/auth'
import { isFrontDoorBypassed, parseAuthMode } from '../utils/authMode'
import {
  isLegacyDisksSettingsTab,
  REPOSITORIES_SETTINGS_HREF,
  settingsQueryTab,
} from '../utils/settingsTabs'

const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/setup', name: 'setup', component: () => import('../views/SetupView.vue') },
    { path: '/login', name: 'login', component: () => import('../views/LoginView.vue') },
    { path: '/', redirect: '/dashboard' },
    { path: '/dashboard', name: 'dashboard', component: () => import('../views/DashboardView.vue') },
    { path: '/devices', name: 'devices', component: () => import('../views/DevicesView.vue') },
    { path: '/devices/:hostId', name: 'device-detail', component: () => import('../views/DeviceDetailView.vue') },
    {
      path: '/devices/:hostId/vms/:id',
      name: 'device-vm-detail',
      component: () => import('../views/VMDetailView.vue'),
    },
    { path: '/vms', name: 'vms', component: () => import('../views/VMListView.vue') },
    { path: '/apps', name: 'apps', component: () => import('../views/VMListView.vue'), props: { applications: true } },
    { path: '/apps/:id', name: 'app-detail', component: () => import('../views/AppDetailView.vue') },
    { path: '/devices/:hostId/apps/:id', name: 'device-app-detail', component: () => import('../views/AppDetailView.vue') },
    { path: '/vms/:id', name: 'vm-detail', component: () => import('../views/VMDetailView.vue') },
    {
      path: '/vms/:id/vnc',
      name: 'vm-vnc',
      component: () => import('../views/VNCWindowView.vue'),
      meta: { bare: true },
    },
    {
      path: '/devices/:hostId/vms/:id/vnc',
      name: 'device-vm-vnc',
      component: () => import('../views/VNCWindowView.vue'),
      meta: { bare: true },
    },
    { path: '/images', name: 'images', component: () => import('../views/ImageLibraryView.vue') },
    { path: '/models', name: 'models', component: () => import('../views/ModelsView.vue') },
    { path: '/chat', redirect: '/dashboard' },
    { path: '/disks', name: 'disks', component: () => import('../views/DiskView.vue') },
    { path: '/networks', name: 'networks', component: () => import('../views/NetworkView.vue') },
    { path: '/registry', redirect: REPOSITORIES_SETTINGS_HREF },
    { path: '/logs', name: 'logs', component: () => import('../views/LogView.vue') },
    { path: '/settings', name: 'settings', component: () => import('../views/SettingsView.vue') },
    { path: '/:pathMatch(.*)*', name: 'not-found', redirect: '/dashboard' },
  ],
})

function isTokenExpired(token: string): boolean {
  try {
    const payload = JSON.parse(atob(token.split('.')[1]))
    return payload.exp * 1000 < Date.now()
  } catch {
    return true
  }
}

// Track setup state (checked once, then cached for the session)
let setupChecked = false
let setupRequired = false
let authDisabled = false
let cachedAuthMode = 'secure'
let cachedProxied = false

export async function checkSetupRequired(): Promise<boolean> {
  if (setupChecked) return setupRequired
  try {
    const res = await fetch('/api/setup/status')
    if (res.ok) {
      const data = await res.json()
      setupRequired = !data.complete
      authDisabled = isFrontDoorBypassed(data)
      cachedAuthMode = parseAuthMode(data.authMode)
      cachedProxied = data.proxied === true
      setupChecked = true
    } else if (res.status === 403 || res.status === 503) {
      setupRequired = true
      authDisabled = false
      cachedProxied = false
      setupChecked = true
    }
  } catch {
    return setupRequired
  }
  return setupRequired
}

export function clearSetupCache() {
  setupChecked = false
  setupRequired = false
  authDisabled = false
  cachedAuthMode = 'secure'
  cachedProxied = false
}

export async function refreshFrontDoorStatus(): Promise<void> {
  clearSetupCache()
  await checkSetupRequired()
  const auth = useAuthStore()
  if (authDisabled) auth.applyBypass(parseAuthMode(cachedAuthMode), cachedProxied)
  else auth.clearBypass()
}

router.beforeEach(async (to) => {
  const needsSetup = await checkSetupRequired()

  if (needsSetup) {
    if (to.name !== 'setup') return { name: 'setup' }
    return
  }

  if (authDisabled) {
    useAuthStore().applyBypass(parseAuthMode(cachedAuthMode), cachedProxied)
    if (to.name === 'login' || to.name === 'setup') return { name: 'dashboard' }
  } else if (to.name === 'setup') {
    // A code that moves someone to this address stays in the hash.
    return { name: 'login', hash: to.hash }
  }

  if (to.name === 'login') return
  if (authDisabled) {
    const auth = useAuthStore()
    if (auth.role === 'inference' && to.name !== 'models') {
      return { name: 'models' }
    }
    if (to.name === 'settings' && isLegacyDisksSettingsTab(settingsQueryTab({ tab: to.query.tab }))) {
      return { name: 'devices' }
    }
    return
  }
  const token = localStorage.getItem('token')
  if (!token || isTokenExpired(token)) {
    void useAuthStore().logout()
    return { name: 'login' }
  }

  const auth = useAuthStore()
  if (auth.isAuthenticated && auth.role !== 'admin' && auth.role !== 'inference') {
    await auth.fetchMe()
  }
  if (auth.role === 'inference' && to.name !== 'models') {
    return { name: 'models' }
  }

  if (to.name === 'settings' && isLegacyDisksSettingsTab(settingsQueryTab({ tab: to.query.tab }))) {
    return { name: 'devices' }
  }
})

export default router
