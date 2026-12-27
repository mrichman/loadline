// Generated from the {.api.} and {.jsEvent.} procs in src/loadline.nim:
// `just api-types` rewrites it, and CI fails when it is stale. Do not edit.

interface AppMeta {
  name: string;
  version: string;
  nim: string;
  platform: string;
  tray: boolean;
  admin: boolean;
  canElevate: boolean;
}

interface SystemInfo {
  hostname: string;
  os: string;
  kernel: string;
  arch: string;
  cpuModel: string;
  logicalCores: number;
  physicalCores: number;
  totalMemory: number;
  coreKinds: string;
}

type ThemeMode = "system" | "light" | "dark";

type TempUnit = "C" | "F";

interface TrayItems {
  cpu: boolean;
  ram: boolean;
  ssd: boolean;
  net: boolean;
}

interface Settings {
  theme: ThemeMode;
  interval: number;
  tempUnit: TempUnit | null;
  tray: boolean;
  trayItems: TrayItems;
  showCommands: boolean;
  showPorts: boolean;
}

interface UiState {
  theme: ThemeMode;
  interval: number;
  paused: boolean;
  tray: boolean;
  trayItems: TrayItems;
  tempUnit: TempUnit;
}

interface ActionResult {
  ok: boolean;
  message: string;
}

interface OpenPort {
  pid: number;
  protocol: string;
  port: number;
  address: string;
}

type SocketState = "" | "Closed" | "Listening" | "Connecting" | "Accepting" | "Connected" | "Closing";

interface ProcSocket {
  pid: number;
  protocol: string;
  address: string;
  remote: string;
  port: number;
  remotePort: number;
  state: SocketState;
}

interface ProcessDetails {
  found: boolean;
  path: string;
  command: string;
  user: string;
  folder: string;
  started: number;
  threads: number;
  descriptors: number;
  files: string[];
  connections: ProcSocket[];
  ports: OpenPort[];
}

interface CoreGroup {
  kind: string;
  name: string;
  cores: number[];
  load: number;
  freq: number | null;
}

interface CpuSnapshot {
  total: number;
  user: number;
  system: number;
  idle: number;
  cores: number[];
  groups: CoreGroup[];
  freq: (number | null)[];
  freqAvg: number | null;
  temp: number | null;
}

interface MemSplit {
  app: number;
  wired: number;
  compressed: number;
  pressure: number;
  level: string;
}

interface MemSnapshot {
  total: number;
  used: number;
  available: number;
  swapTotal: number;
  swapUsed: number;
  split: MemSplit | null;
}

interface DiskSnapshot {
  mount: string;
  fs: string;
  total: number;
  used: number;
  free: number;
}

interface DriveSnapshot {
  readRate: number;
  writeRate: number;
  readTotal: number;
  writeTotal: number;
  temp: number | null;
  health: number | null;
}

interface NetSnapshot {
  rxRate: number;
  txRate: number;
  rxTotal: number;
  txTotal: number;
}

interface GpuSnapshot {
  name: string;
  vendor: string;
  unified: boolean;
  cores: number;
  util: number | null;
  memUsed: number | null;
  memTotal: number | null;
  temp: number | null;
}

interface ProcSnapshot {
  pid: number;
  ppid: number;
  name: string;
  cpu: number;
  mem: number;
  footprint: number;
  diskRead: number | null;
  diskWrite: number | null;
}

interface Snapshot {
  time: number;
  uptime: number;
  load: number[];
  cpu: CpuSnapshot;
  mem: MemSnapshot;
  disks: DiskSnapshot[];
  drive: DriveSnapshot | null;
  net: NetSnapshot;
  gpus: GpuSnapshot[];
  procs: ProcSnapshot[];
  procCount: number;
  procVisible: number;
}

type Elevation = "elStarted" | "elCancelled" | "elFailed";

interface Window {
  __ll_appInfo(): Promise<AppMeta>;
  __ll_systemInfo(): Promise<SystemInfo>;
  __ll_loadSettings(): Promise<Settings>;
  __ll_saveSettings(settings: Settings): Promise<null>;
  __ll_setNativeTheme(mode: ThemeMode, dark: boolean): Promise<null>;
  __ll_setUiState(state: UiState): Promise<null>;
  __ll_quitProcess(pid: number, name: string, force: boolean): Promise<ActionResult>;
  __ll_revealProcess(pid: number, name: string): Promise<ActionResult>;
  __ll_processCommands(pids: number[]): Promise<string[]>;
  __ll_processPorts(pids: number[]): Promise<OpenPort[]>;
  __ll_processDetails(pid: number, name: string): Promise<ProcessDetails>;
  __ll_relaunchAsAdmin(): Promise<null>;
  llOnSample?(snapshot: Snapshot): void;
  llCommand?(command: string): void;
  llElevation?(outcome: Elevation, message: string): void;
}
