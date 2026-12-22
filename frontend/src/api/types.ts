/** Home RBAC (PAS-286). Tokens inherit this role. */
export type UserRole = 'admin' | 'inference'

export interface AuthMe {
  id: string
  username: string
  role: UserRole | string
}

export interface LoginSession {
  token: string
  refreshToken: string
  role?: UserRole | string
}

/** Guest / image CPU architecture (API: arm64 | x86_64). */
export type ImageArch = 'arm64' | 'x86_64'

export interface Image {
  id: string
  name: string
  imageType: 'iso' | 'cloud-image'
  arch: ImageArch | string
  status: 'uploading' | 'downloading' | 'decompressing' | 'ready' | 'error'
  sizeBytes: number | null
  sourceUrl: string | null
  error: string | null
  sha256?: string | null
  createdAt: string
  updatedAt: string
  path?: string | null
  /** Live 0-100 while transferring. Null when total size is unknown. */
  downloadPercent?: number | null
}

export type VMState =
  | 'stopped'
  | 'starting'
  | 'running'
  | 'stopping'
  | 'error'
  | 'provisioning'
  | 'deleting'

export type WorkloadHealth =
  | 'unknown'
  | 'stopped'
  | 'starting'
  | 'running'
  | 'guest_ready'
  | 'degraded'
  | 'failed'

export type WorkloadHealthCheckStatus = 'pass' | 'fail' | 'skip'

export interface WorkloadHealthCheck {
  name: string
  status: WorkloadHealthCheckStatus
  message?: string | null
}

export type WorkloadReadiness = 'unknown' | 'ready' | 'not_ready'
export type WorkloadCondition = 'unknown' | 'healthy' | 'unhealthy'
export type WorkloadObservationFreshness = 'unknown' | 'fresh' | 'stale'

export interface WorkloadHealthStatus {
  health: WorkloadHealth
  checks: WorkloadHealthCheck[]
  updatedAt: string
  lastError?: string | null
  running?: boolean | null
  readiness?: WorkloadReadiness | string | null
  condition?: WorkloadCondition | string | null
  observation?: WorkloadObservationFreshness | string | null
  appliedGeneration?: number | null
}

export interface WorkloadHealthSummaryItem {
  id: string
  name: string
  kind: string
  health: WorkloadHealth
  lastError?: string | null
  running?: boolean | null
  readiness?: WorkloadReadiness | string | null
  condition?: WorkloadCondition | string | null
  observation?: WorkloadObservationFreshness | string | null
}

export interface WorkloadHealthSummary {
  counts: Record<string, number>
  items: WorkloadHealthSummaryItem[]
  updatedAt: string
}

export interface WorkloadResources {
  cpu: number
  memoryMb: number
}

export interface WorkloadFirmware {
  uefi: boolean
  tpm: boolean
}

export interface WorkloadDisk {
  role: 'boot' | 'data' | 'cdrom' | string
  diskId?: string | null
  imageId?: string | null
  bus?: string | null
}

export interface WorkloadPortForward {
  hostPort: number
  guestPort: number
  proto: string
  /**
   * Bind address for this publish. Absent or empty means every IPv4
   * interface, which is what a Workload created before binds existed uses.
   */
  host?: string | null
}

export interface WorkloadNetwork {
  mode?: string | null
  networkId?: string | null
  mac?: string | null
  portForwards?: WorkloadPortForward[]
}

export interface WorkloadCloudInit {
  userDataRef?: string | null
  inline?: string | null
}

export interface WorkloadUSBDevice {
  vendorId: string
  productId: string
  label?: string | null
  serialNumber?: string | null
  deviceId?: string | null
}

export interface WorkloadDisplay {
  resolution?: string | null
}

export interface WorkloadMetadata {
  id?: string | null
  name: string
  description?: string | null
  labels?: Record<string, string> | null
}

export interface WorkloadHealthHTTPCheck {
  path: string
  port: number
  expectedStatus?: number | null
}

export interface WorkloadHealthTCPCheck {
  port: number
}

export interface WorkloadHealthSpec {
  intervalSec?: number | null
  timeoutSec?: number | null
  healthyThreshold?: number | null
  unhealthyThreshold?: number | null
  http?: WorkloadHealthHTTPCheck | null
  tcp?: WorkloadHealthTCPCheck | null
}

export interface WorkloadSpecBody {
  resources: WorkloadResources
  arch?: string | null
  guestType?: string | null
  osFamily?: string | null
  machine?: string | null
  firmware?: WorkloadFirmware | null
  bootOrder?: string | null
  disks?: WorkloadDisk[]
  networks?: WorkloadNetwork[]
  cloudInit?: WorkloadCloudInit | null
  usb?: WorkloadUSBDevice[]
  gpu?: GPUPassthroughDevice[]
  gpuShare?: WorkloadGPUShare[]
  display?: WorkloadDisplay | null
  sharedPaths?: string[] | null
  health?: WorkloadHealthSpec | null
  runtime?: 'device' | 'workload' | string | null
  compose?: string | null
  env?: Record<string, string> | null
  runtimeWorkloadId?: string | null
  ingress?: WorkloadIngress | null
}

export interface WorkloadIngress {
  enabled?: boolean | null
  mode?: 'prefix' | 'direct' | string | null
  extraEnv?: Record<string, string> | null
  hostPort?: number | null
  extraBinds?: string[] | null
}

export interface WorkloadResourcesOverlay {
  cpu?: number | null
  memoryMb?: number | null
}

export interface WorkloadFirmwareOverlay {
  uefi?: boolean | null
  tpm?: boolean | null
}

/** Platform-specific spec overlay (PAS-41). Deep-merged for the host OS. */
export interface WorkloadSpecOverlay {
  resources?: WorkloadResourcesOverlay | null
  arch?: string | null
  guestType?: string | null
  osFamily?: string | null
  machine?: string | null
  firmware?: WorkloadFirmwareOverlay | null
  bootOrder?: string | null
  display?: WorkloadDisplay | null
  accelerator?: string | null
  hugepages?: boolean | null
}

export interface WorkloadOverrides {
  linux?: WorkloadSpecOverlay | null
  macos?: WorkloadSpecOverlay | null
}

export interface WorkloadSpec {
  apiVersion: string
  kind: string
  metadata: WorkloadMetadata
  spec: WorkloadSpecBody
  overrides?: WorkloadOverrides | null
}

export interface VMRuntimeBackend {
  accelerator: string
  guestArch: string
  qemuBinary: string
  emulated: boolean
  warning?: string | null
}

export interface VMRuntimeStatus {
  state: VMState
  pendingChanges: boolean
  generation: number
  createdAt: string
  updatedAt: string
  health: WorkloadHealth
  healthError?: string | null
  backend?: VMRuntimeBackend | null
  /** PAS-258: start after Device boot. Host-only. */
  startOnBoot?: boolean | null
  running?: boolean | null
  readiness?: WorkloadReadiness | string | null
  condition?: WorkloadCondition | string | null
  observation?: WorkloadObservationFreshness | string | null
  appliedGeneration?: number | null
  acceptedResources?: WorkloadResources | null
  enforcedResources?: WorkloadResources | null
}

export interface VM {
  spec?: WorkloadSpec
  status?: VMRuntimeStatus
  id: string
  name: string
  vmType: 'linux-arm64' | 'windows-arm64' | 'linux-amd64' | 'linux-x86_64' | 'windows-amd64' | string
  state: VMState | string
  health?: WorkloadHealth
  cpuCount: number
  memoryMB: number
  bootDiskId: string | null
  kind?: string | null
  runtime?: string | null
  openUrl?: string | null
  ingress?: WorkloadIngress | null
  publishedPorts?: PublishedPort[] | null
  image?: string | null
  digest?: string | null
  catalogDigest?: string | null
  updateAvailable?: boolean | null
  volumeRoots?: string[] | null
  updateTaskID?: string | null
  updateProgress?: number | null
  isoId: string | null
  isoIds: string[] | null
  networkId: string | null
  cloudInitPath: string | null
  description: string | null
  bootOrder: string | null
  displayResolution: string | null
  additionalDiskIds: string[] | null
  uefi: boolean
  tpmEnabled: boolean
  macAddress: string | null
  sharedPaths: string[] | null
  portForwards: PortForwardRule[] | null
  usbDevices: USBPassthroughDevice[] | null
  gpuDevices?: GPUPassthroughDevice[] | null
  pendingChanges: boolean
  /** PAS-258. Omitted / false: do not start after Device boot. */
  startOnBoot?: boolean | null
  createdAt: string
  updatedAt: string
  pendingImageId?: string | null
  downloadPercent?: number | null
}

export interface DiskAttachment {
  vmId: string
  vmName: string
}

export interface Disk {
  id: string
  name: string
  path: string
  sizeBytes: number
  format: string
  vmId: string | null
  status: 'ready' | 'creating' | 'error'
  createdAt: string
  attachedTo?: DiskAttachment[]
}

export interface DiskSettings {
  diskDirectory: string
  isDefault: boolean
}

export interface HostBlockDevice {
  path: string
  name: string
  sizeBytes: number
  model?: string | null
  attachable: boolean
  excludedReason?: string | null
}

export interface DiskUsage {
  virtualSizeBytes: number
  actualSizeBytes: number
}

export interface StorageSummary {
  totalVirtualBytes: number
  totalActualBytes: number
  diskCount: number
  volumeTotalBytes: number
  volumeAvailableBytes: number
}

export type NetworkModeName = 'nat' | 'bridged' | 'isolated'

export interface Network {
  id: string
  name: string
  mode: NetworkModeName
  bridge?: string
  dnsServer?: string | null
  isDefault: boolean
}

export interface PublishedPort {
  hostAddress?: string
  hostPort: number
  containerPort: number
  proto: string
  url?: string | null
}

export interface PortForwardRule {
  protocol: 'tcp' | 'udp'
  hostPort: number
  guestPort: number
  httpPath?: string | null
  /**
   * Bind address for this publish. Absent or empty means every IPv4
   * interface. A save omits the key rather than sending `null`, so the API
   * inherits the stored bind instead of widening it.
   */
  host?: string | null
}

export interface GPUPassthroughDevice {
  pciAddress: string
  iommuGroup: string
  vendorId: string
  deviceId: string
  pciClass?: string | null
  label?: string | null
  groupAddresses?: string[]
}

export interface WorkloadGPUShare {
  id: string
}

export interface HostGPUShareDevice {
  id: string
  kind: 'drm' | 'nvidia' | string
  name: string
  label: string
  driver?: string | null
  pciAddress?: string | null
  renderNodes?: string[]
  cardNodes?: string[]
  nvidiaUUID?: string | null
  vfioBound?: boolean
  attachable: boolean
  excludedReason?: string | null
  claimedByVMId?: string | null
  claimedByVMName?: string | null
}

export interface HostGPUDevice {
  id: string
  pciAddress: string
  iommuGroup: string
  vendorId: string
  deviceId: string
  pciClass?: string | null
  name: string
  driver?: string | null
  vfioBound?: boolean
  inUseByHost?: boolean
  attachable?: boolean
  excludedReason?: string | null
  groupAddresses?: string[]
  guestOllamaPath?: string
  busy?: boolean
  attachedToVmId?: string | null
  claimedByVMId?: string | null
  claimedByVMName?: string | null
}

export interface USBPassthroughDevice {
  vendorId: string
  productId: string
  label?: string | null
  serialNumber?: string | null
  deviceId?: string | null
}

export interface HostUSBDevice {
  id: string
  vendorId: string
  productId: string
  name: string
  productName?: string
  manufacturer: string | null
  serial?: string | null
  serialNumber: string | null
  bus?: number | null
  address?: number | null
  idUnstable?: boolean
  attachable?: boolean
  excludedReason?: string | null
  busy?: boolean
  attachedToVmId?: string | null
  claimedByVMId: string | null
  claimedByVMName: string | null
}

export interface CreateVMRequest {
  name?: string
  vmType?: 'linux-arm64' | 'windows-arm64' | 'linux-amd64' | 'linux-x86_64' | 'windows-amd64' | string
  /** Used when vmType is omitted so the server can pick a host-native guest (PAS-93). */
  osFamily?: 'linux' | 'windows' | string
  cpuCount?: number
  memoryMB?: number
  diskSizeGB?: number
  existingDiskId?: string
  isoId?: string
  cloudImageId?: string
  networkId?: string
  cloudInit?: {
    sshAuthorizedKeys?: string[]
    userData?: string
  }
  usbDevices?: USBPassthroughDevice[]
  sharedPaths?: string[]
  portForwards?: PortForwardRule[]
  description?: string
  bootOrder?: string
  displayResolution?: string
  uefi?: boolean
  tpmEnabled?: boolean
  spec?: WorkloadSpec
}

export interface DownloadImageRequest {
  name: string
  url: string
  imageType: 'iso' | 'cloud-image'
  arch: ImageArch
}

export interface ImageRepository {
  id: string
  name: string
  url: string
  isBuiltIn: boolean
  repoType: 'images' | 'templates' | 'apps'
  lastSyncedAt: string | null
  lastError: string | null
  syncStatus: 'idle' | 'syncing' | 'error'
  createdAt: string
  updatedAt: string
}

export type TaskKind = 'vmProvision' | 'vmDelete' | 'diagnosticBundle' | 'repoSync' | 'systemUpdate' | 'ollamaPull' | 'appUpdate'

export interface TaskEvent {
  taskID: string
  kind: TaskKind
  status: 'queued' | 'running' | 'completed' | 'failed' | 'cancelled'
  progress: number | null
  error: string | null
  resultPayload: string | null
}

export type UpdateVMRequest = Partial<Pick<VM,
  'name' | 'cpuCount' | 'memoryMB' | 'networkId' | 'description' |
  'bootOrder' | 'displayResolution' | 'uefi' | 'tpmEnabled' |
  'sharedPaths' | 'additionalDiskIds' | 'portForwards' | 'usbDevices' |
  'startOnBoot'
>> & { spec?: WorkloadSpec }

export interface TaskAcceptedResponse {
  taskID: string
}

export interface UpdateInfo {
  version: string
  packageURL: string
  checksumURL: string
  packageKind: string
  changelog: string
  publishedAt: string
  isPrerelease: boolean
}

export interface UpdateCheckResponse {
  currentVersion: string
  update: UpdateInfo | null
}

export interface UpdateSettings {
  channel: 'stable' | 'beta'
  autoCheck: boolean
  isDevBuild: boolean
  updateURL: string | null
}

export interface VMTaskAcceptedResponse {
  taskID: string
  vm: VM
}

export type AppCatalogEnvKind = 'secret' | 'bool' | 'select' | 'text' | 'number'

export type AppTemplateFieldKind = 'text' | 'number' | 'bool' | 'select' | 'port' | 'path' | 'secret'

export interface AppTemplateField {
  id: string
  label: string
  description?: string | null
  kind: AppTemplateFieldKind | string
  required: boolean
  default?: string | null
  target: string
  placeholder?: string | null
  options?: string[] | null
}

export interface AppCatalogEnvVar {
  name: string
  default?: string | null
  required: boolean
  description?: string | null
  kind: AppCatalogEnvKind | string
  options?: string[] | null
}

export interface AppCatalogVolume {
  container: string
  description?: string | null
  name?: string | null
  kind: 'volume' | 'folder' | string
}

export interface AppCatalogPort {
  container?: number | null
  host?: number | null
  protocol: string
  ui?: boolean
  description?: string | null
}

export interface AppCatalogUI {
  scheme: string
  path: string
  tips?: Record<string, string>
  proxy: 'prefix' | 'direct' | string
  basePathEnv: string[]
}

export interface AppCatalogEntry {
  id: string
  name: string
  tagline?: string | null
  description?: string | null
  iconUrl?: string | null
  category: string
  arches: string[]
  source: string
  compose: string
  envSchema: AppCatalogEnvVar[]
  volumes: AppCatalogVolume[]
  ports: AppCatalogPort[]
  image?: string | null
  digest?: string | null
  unsupportedReasons: string[]
  ui: AppCatalogUI
  fields?: AppTemplateField[] | null
}

export interface RepositoryImage {
  id: string
  repositoryId: string
  slug: string
  name: string
  description: string | null
  imageType: string
  arch: string
  version: string | null
  downloadUrl: string
  sizeBytes: number | null
  sha256?: string | null
}

export interface HostInterfaceAddress {
  cidr: string
  source: 'dhcp' | 'static' | 'alias'
  primary: boolean
}

export interface HostInterface {
  name: string
  displayName: string
  ipAddress: string
  bridgeStatus?: 'active' | 'installed' | 'not_configured' | null
  /** Live addresses from host OS discovery (#434). */
  addresses?: HostInterfaceAddress[]
  dhcpEnabled?: boolean
  gateway?: string | null
  dns?: string[]
  managedByBarkvisor?: boolean
  operState?: string | null
  carrier?: boolean | null
  bridgeMaster?: string | null
}

export interface BridgeInfo {
  interface: string
  socketPath: string | null
  plistExists: boolean
  daemonRunning: boolean
  status: 'active' | 'installed' | 'not_configured'
  updatedAt: string
}

export interface BridgeActionResponse {
  success: boolean
  message: string | null
  applied?: boolean
  needsConfirm?: boolean
  pendingCommit?: boolean
  commitDeadline?: string
  rollbackSeconds?: number
  target?: string
  backend?: string
  changes?: string[]
  warnings?: string[]
  commands?: string[]
}

export interface HostBridgeAddressApplyEntry {
  kind: 'dhcp' | 'static' | 'alias'
  cidr?: string
  gateway?: string
  dns?: string[]
}

export interface NextBridgeResponse {
  bridge: string
}

export interface HostBridgeApplyRequest {
  interface?: string
  bridge?: string
  action?: 'apply' | 'check' | 'dry-run' | 'revert' | 'commit' | 'delete' | 'setup' | 'start' | 'stop'
  addressing?: 'dhcp' | 'static'
  address?: string
  gateway?: string
  dns?: string[]
  /** Multi-address apply (#430). Takes precedence over `addressing` / `address`. */
  addresses?: HostBridgeAddressApplyEntry[]
  confirm?: boolean
  dryRun?: boolean
}

export interface GuestUser {
  name: string
  loginTime: number | null
}

export interface GuestFilesystem {
  mountpoint: string
  type: string
  device: string
  totalBytes: number | null
  usedBytes: number | null
}

export interface GuestListeningPort {
  proto: string
  address: string
  port: number
  scope: 'internal' | 'network' | string
  label: string | null
  scheme?: 'http' | 'https' | string | null
}

export interface GuestInfo {
  available: boolean
  ipAddresses: string[]
  macAddress: string | null
  ipSource: string  // "guest-agent", "nat-default", "waiting"
  hostname: string | null
  osName: string | null
  osVersion: string | null
  osId: string | null
  kernelVersion: string | null
  kernelRelease: string | null
  machine: string | null
  timezone: string | null
  timezoneOffset: number | null
  users: GuestUser[] | null
  filesystems: GuestFilesystem[] | null
  /** null = unavailable, [] = none. */
  listeningPorts?: GuestListeningPort[] | null
  portsCollectedAt?: string | null
}

export interface MetricSample {
  timestamp: string
  cpuPercent: number
  memoryUsedMB: number
  diskReadBytes: number
  diskWriteBytes: number
  networkRxBytes?: number | null
  networkTxBytes?: number | null
  memoryLimitMB?: number | null
}

export interface HostStorageMetric {
  path: string
  totalBytes: number | null
  freeBytes: number | null
  kind?: string
}

/** Unified host metrics (PAS-85). temperatureC is null when no sensor is readable. */
export interface HostMetrics {
  hostId: string
  collectedAt: string
  cpuLoadPercent: number
  memoryTotalMB: number
  memoryUsedMB: number
  storage: HostStorageMetric[]
  temperatureC: number | null
  cpuTemperatureC?: number | null
  gpuTemperatureC?: number | null
  diskTemperatureC?: number | null
  uptimeSeconds: number
  agentHealthy: boolean
}

export interface SystemStats {
  hostCpuPercent: number
  hostMemoryTotalMB: number
  hostMemoryUsedMB: number
  runningVMs: number
  totalVMs: number
  vmCpuPercent: number
  vmMemoryMB: number
  appCpuPercent?: number | null
  appMemoryMB?: number | null
  appNetworkRxBytes?: number | null
  appNetworkTxBytes?: number | null
  runningApps?: number | null
  totalApps?: number | null
  metrics?: HostMetrics
  historyRetentionMinutes?: number
  historySampleIntervalSeconds?: number
}

export interface SystemStatsSample {
  timestamp: string
  hostCpuPercent: number
  hostMemoryUsedMB: number
  hostMemoryTotalMB: number
  hostGpuPercent?: number | null
}

/** GET /api/system/about (self) or Home-proxied member /v1/system/about. */
export interface SystemAbout {
  version: string
  platform: string
  hostArch: string
  accelerator: string
  processUptimeSeconds: number
  displayName?: string
}

export interface TemplateInput {
  id: string
  label: string
  type: 'text' | 'password' | 'textarea'
  default?: string
  required: boolean
  placeholder?: string
  minLength?: number
  maxLength?: number
}

export interface VMTemplate {
  id: string
  slug: string
  name: string
  description: string | null
  category: string
  icon: string
  imageSlug: string
  cpuCount: number
  memoryMB: number
  diskSizeGB: number
  portForwards: PortForwardRule[] | null
  networkMode: NetworkModeName
  inputs: TemplateInput[]
  userDataTemplate: string
  isBuiltIn: boolean
  repositoryId: string | null
  architectures?: string[]
  imageByArch?: Record<string, string>
  minMemoryMB?: number | null
  requiredFeatures?: string[]
  resolvedImageSlug?: string | null
  compatible?: boolean
  catalogImages?: TemplateCatalogImage[]
}

export interface TemplateCatalogImage {
  slug: string
  name: string
  imageType: string
  arch: string
  downloadUrl: string
  sha256?: string | null
  sha512?: string | null
}

export interface TemplateCompatibilityReason {
  code: string
  message: string
}

export interface TemplateCompatibilityReport {
  compatible: boolean
  hostId: string
  hostArch: string
  resolvedImageSlug: string | null
  resolvedArch: string | null
  reasons: TemplateCompatibilityReason[]
  missingFeatures: string[]
  minMemoryMB: number | null
}

export interface DeployTemplateRecipeImage {
  downloadUrl: string
  arch: string
  imageType: string
  sha256?: string
  sha512?: string
  name?: string
  slug?: string
}

export interface DeployTemplateRecipe {
  name?: string
  slug?: string
  inputs: TemplateInput[]
  userDataTemplate: string
  cpuCount: number
  memoryMB: number
  diskSizeGB: number
  networkMode?: string
  portForwards?: PortForwardRule[] | null
  architectures?: string[]
  minMemoryMB?: number
  requiredFeatures?: string[]
  image: DeployTemplateRecipeImage
}

export interface DeployTemplateRequest {
  templateId: string
  vmName: string
  inputs: Record<string, string>
  cpuCount?: number
  memoryMB?: number
  diskSizeGB?: number
  networkId?: string
  recipe?: DeployTemplateRecipe
}

export interface DeployTemplateResponse {
  status: 'downloading' | 'provisioning' | 'created'
  imageId: string | null
  /** Present when status is provisioning (HTTP 202) — poll GET /tasks/:taskID */
  taskID?: string | null
  vm: VM | null
}

export interface APIKeyResponse {
  id: string
  name: string
  keyPrefix: string
  expiresAt: string | null
  lastUsedAt: string | null
  createdAt: string
  kind?: 'full' | 'inference' | string
}

export interface APIKeyCreateResponse {
  id: string
  name: string
  key: string
  keyPrefix: string
  expiresAt: string | null
  createdAt: string
  kind?: 'full' | 'inference' | string
}

export interface OllamaModelLocation {
  hostId: string
  displayName?: string | null
  running: boolean
  reachable: boolean
  probedAt: string
  size?: number | null
  sizeVRAM?: number | null
}

export interface OllamaCatalogModel {
  name: string
  digest?: string | null
  size?: number | null
  sizeVRAM?: number | null
  running: boolean
  locations: OllamaModelLocation[]
}

export interface OllamaDeviceStatus {
  hostId: string
  displayName?: string | null
  installed: boolean
  reachable: boolean
  stale: boolean
  binaryPath?: string | null
  installHint: string
  probedAt?: string | null
}

export interface OllamaHomeCatalog {
  anyReachable: boolean
  anyInstalled: boolean
  refreshedAt?: string | null
  models: OllamaCatalogModel[]
  devices: OllamaDeviceStatus[]
}

export interface OllamaHostSettings {
  hostId: string
  endpoint: string
  hasApiKey: boolean
  apiKeyMasked?: string | null
}

export interface OllamaSettingsSnapshot {
  hosts: OllamaHostSettings[]
}

export interface OllamaSettingsUpdate {
  hostId: string
  endpoint?: string
  apiKey?: string
}

export interface OllamaTaskAccepted {
  taskID: string
  hostId: string
}

export interface OllamaLibrarySearchResult {
  name: string
  description?: string | null
  size?: number | null
}

export interface OllamaLibrarySearchResponse {
  query: string
  upstream: string
  results: OllamaLibrarySearchResult[]
}

export interface SSHKey {
  id: string
  name: string
  publicKey: string
  fingerprint: string
  keyType: string
  isDefault: boolean
  createdAt: string
}

export interface PasskeyCredential {
  id: string
  name: string
  createdAt: string
  lastUsedAt: string | null
  credentialId: string
}

export interface AuditEntry {
  id: number
  timestamp: string
  userId: string | null
  username: string | null
  action: string
  resourceType: string | null
  resourceId: string | null
  resourceName: string | null
  detail: string | null
  authMethod: string | null
  apiKeyId: string | null
}

export interface AuditLogResponse {
  entries: AuditEntry[]
  total: number
}

/** GET /api/system/remote-access (PAS-89) */
export interface TailnetInfo {
  available: boolean
  ip?: string | null
  dnsName?: string | null
}

export interface RemoteAccessStatus {
  tailscale: TailnetInfo
  wireguard: { configured: boolean }
  deviceUrl: string | null
  advertisedHosts: string[]
}

/** GET/PUT /api/system/library/settings */
export interface LibrarySettings {
  imageDirectory: string
  isDefault: boolean
  /** Volume that contains imageDirectory. Null when unreadable — never 0 as a stand-in. */
  totalBytes?: number | null
  freeBytes?: number | null
  /** totalBytes minus freeBytes when both are present. */
  usedBytes?: number | null
  lastSyncedAt?: string | null
}

/** Supported guest type from GET /api/system/capabilities (stable persisted IDs). */
export interface GuestTypeInfo {
  id: string
  arch: string
  machine: string
  osFamily: string
  qemuBinary: string
}

/** Per-feature support + reason from GET /api/system/capabilities (PAS-37 / PAS-94). */
export interface CapabilityDetail {
  code: string
  supported: boolean
  reasonCode?: string | null
  remediation?: string | null
}

/** Per-mode support from GET /api/system/capabilities and GET /api/networks/modes. */
export interface NetworkModeCapability {
  mode: NetworkModeName | string
  supported: boolean
  reasonCode?: string | null
  remediation?: string | null
  label?: string | null
  description?: string | null
}

/**
 * Feature flags and host facts from GET /api/system/capabilities.
 *
 * Describes the **current host** (the process serving the SPA) — a projection
 * of server-side HostInventory. The SPA calls that machine a Device (PAS-97).
 * Create-VM / Deploy may target a picked Device via /home/devices/:id/v1/*.
 * Home-wide health is GET /api/home/devices/health.
 */
export interface SystemCapabilities {
  platform: 'macOS' | 'Linux' | string
  /** VMs may use bridged networking (Linux host bridge or macOS socket_vmnet). */
  supportsBridgedNetworking: boolean
  /** Install/start/stop privileged bridge daemons (macOS only). */
  supportsManagedBridgeDaemon: boolean
  /** Linux Bridge setup can apply/revert host br0 from the root daemon. */
  supportsHostBridgeManagement?: boolean
  /** Root Device daemon may mutate host networking. */
  supportsHostMutation?: boolean
  supportsUSBPassthrough: boolean
  supportsInAppUpdate: boolean
  /** Linux IOMMU + vfio-pci + KVM + a GPU. Not QEMU attach (PAS-274). */
  supportsGPUPassthrough?: boolean
  /** IOMMU groups and vfio-pci (or /dev/vfio/vfio). */
  supportsVFIO?: boolean
  accelerator: 'hvf' | 'kvm' | 'whpx' | string
  hostArch: 'arm64' | 'x86_64' | string
  /** Online logical CPUs on the host (max vCPUs per VM). */
  hostCpuCount?: number
  /** Physical memory on the host in MB (max memoryMB per VM). */
  maxMemoryMB?: number
  /**
   * Guest profiles this host can run natively (PAS-48).
   * Filtered to host arch — not the full static GuestProfiles table.
   */
  guestTypes?: GuestTypeInfo[]
  /** Per-feature reason/remediation catalog (PAS-37 / PAS-94). */
  details?: CapabilityDetail[]
  inventorySchemaVersion?: number
  /**
   * Architectures this host can run natively (PAS-37).
   * Wave 0: host arch only. Do not infer from `guestTypes`.
   */
  runnableArches?: string[]
  /** Per-mode support (PAS-57 / PAS-67): nat, bridged, isolated. */
  networkModes?: NetworkModeCapability[]
  puid?: string
  pgid?: string
  timezone?: string
  lanIPv4?: string | null
}

export type HostBridgeSnapshot = {
  name: string
  enslaved: string[]
  createdBridge?: boolean
}

export type HostBridgeRemediation = {
  id: string
  label: string
  commands: string
}

export type HostBridgePendingCommit = {
  target: string
  commitDeadline: string
  rollbackSeconds: number
  createdBridge?: boolean
}

export type HostNetworkUndoFailure = {
  target: string
  error: string
  cleanup: string[]
}

export type HostBridgeReadiness = {
  helperPath: string | null
  helperSetuid: boolean
  suggestedBridge: string
  aclAllowsSuggested: boolean | null
  bridges: HostBridgeSnapshot[]
  defaultRouteInterface: string | null
  onlyUplink: boolean
  ready: boolean
  remediations?: HostBridgeRemediation[]
  pendingCommit?: HostBridgePendingCommit | null
  undoFailures?: HostNetworkUndoFailure[] | null
}

/** Alias: capabilities for the host running this BarkVisor process. */
export type CurrentHostCapabilities = SystemCapabilities

export type HomeDeviceRole = 'self' | 'member'
export type HomeDeviceReachability =
  | 'ok'
  | 'unreachable'
  | 'connectTimeout'
  | 'cancelled'
  | 'tlsFailure'
  | 'memberHTTP'

export interface HomeDevicePlatformSummary {
  os: string
  arch: string
}

export interface HomeDeviceResourceSummary {
  cpuCount?: number | null
  memoryTotalMB?: number | null
  memoryUsedMB?: number | null
  cpuLoadPercent?: number | null
  gpuPercent?: number | null
  temperatureC?: number | null
  cpuTemperatureC?: number | null
  gpuTemperatureC?: number | null
  diskTemperatureC?: number | null
}

export interface HomeDeviceFeatureSummary {
  kvmDevice: boolean
  bridgedNetworking: boolean
  usbPassthrough: boolean
  gpuPassthrough?: boolean
  vfio?: boolean
  dockerEngine?: boolean
}

export interface HomeDeviceDoctorFailure {
  id: string
  detail: string
}

export interface HomeDeviceDoctorSummary {
  ok: boolean
  failures: HomeDeviceDoctorFailure[]
}

export type DoctorCheckStatus = 'ok' | 'warn' | 'fail' | 'skip'

export interface DoctorCheck {
  id: string
  status: DoctorCheckStatus | string
  detail: string
}

export interface DoctorReport {
  ok: boolean
  privileged?: boolean
  checks: DoctorCheck[]
}

export interface HomeDeviceHealthSnapshot {
  hostId: string
  role: HomeDeviceRole | string
  displayName?: string | null
  fingerprint?: string | null
  agentHost?: string | null
  agentPort: number
  pairedAt?: string | null
  reachability: HomeDeviceReachability | string
  reachabilityError?: string | null
  collectedAt?: string | null
  platform?: HomeDevicePlatformSummary | null
  resources?: HomeDeviceResourceSummary | null
  features?: HomeDeviceFeatureSummary | null
  workloadCount?: number | null
  healthCounts?: Record<string, number> | null
  doctor?: HomeDeviceDoctorSummary | null
}

export interface HomePlacementScoreRequest {
  declaredArchitectures?: string[]
  requiredFeatures?: string[]
  minMemoryMB?: number | null
  requestedMemoryMB?: number | null
}

export interface HomePlacementReason {
  code: string
  kind: 'hard' | 'soft' | string
  message: string
}

export interface HomePlacementCandidate {
  hostId: string
  displayName?: string | null
  role: string
  eligible: boolean
  recommended: boolean
  rank: number
  score: number
  reasons: HomePlacementReason[]
}

export interface HomePlacementScoreResponse {
  recommendedHostId: string | null
  candidates: HomePlacementCandidate[]
}

export interface HomeDeviceHealthTotals {
  devices: number
  reachable: number
  unreachable: number
  workloadCount: number | null
  healthCounts: Record<string, number>
}

export interface HomeDeviceHealthReport {
  devices: HomeDeviceHealthSnapshot[]
  totals: HomeDeviceHealthTotals
}
