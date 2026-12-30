import * as cp from 'child_process';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';

export interface ChiibTarget {
  id: string;
  kind: string;
  name: string;
  model?: string;
  state: string;
  abi?: string;
}

export interface ChiibSession {
  id: string;
  kind: string;
  pid: number;
  host: string;
  port: number;
  platform: string;
  app: string;
}

export interface ChiibManifest {
  chiib_version?: string;
  name?: string;
  lang?: string;
  entry?: string;
  luau_entry?: string;
  hot?: boolean;
  android?: unknown;
}

export interface ExecResult {
  code: number;
  stdout: string;
  stderr: string;
}

export interface ExecOptions {
  cwd?: string;
  quiet?: boolean;
}

export const cliState = {
  output: undefined as vscode.OutputChannel | undefined,
  globalVersionsRoot: '',
  extensionVersion: '',
  extensionRoot: '',
  manifestRoots: [] as string[],
};

export function logLine(line: string): void {
  cliState.output?.appendLine(line);
}

export function workspaceFolderRoot(): string {
  const activeUri = vscode.window.activeTextEditor?.document.uri;
  if (activeUri) {
    const folder = vscode.workspace.getWorkspaceFolder(activeUri);
    if (folder) return folder.uri.fsPath;
  }
  return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? process.cwd();
}

export function findManifestAncestor(startDir: string, stopAt?: string): string | undefined {
  let dir = startDir;
  const stop = stopAt ? path.resolve(stopAt) : undefined;
  for (let i = 0; i < 16; i++) {
    if (fs.existsSync(path.join(dir, 'chiib.json'))) return dir;
    if (stop && path.resolve(dir) === stop) break;
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  return undefined;
}

export function projectRoot(): string {
  const activeUri = vscode.window.activeTextEditor?.document.uri;
  if (activeUri) {
    const folder = vscode.workspace.getWorkspaceFolder(activeUri);
    const found = findManifestAncestor(path.dirname(activeUri.fsPath), folder?.uri.fsPath);
    if (found) return found;
  }
  if (cliState.manifestRoots.length > 0) {
    const activeFolder = activeUri ? vscode.workspace.getWorkspaceFolder(activeUri)?.uri.fsPath : undefined;
    const inFolder = activeFolder
      ? cliState.manifestRoots.find((r) => r === activeFolder || r.startsWith(activeFolder + path.sep))
      : undefined;
    return inFolder ?? cliState.manifestRoots[0];
  }
  return workspaceFolderRoot();
}

export function readProjectManifest(): ChiibManifest | undefined {
  const manifestPath = path.join(projectRoot(), 'chiib.json');
  if (!fs.existsSync(manifestPath)) return undefined;
  try {
    return JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as ChiibManifest;
  } catch {
    return undefined;
  }
}

export function projectLang(): 'odin' | 'luau' | undefined {
  const m = readProjectManifest();
  if (!m) return undefined;
  const explicit = (m.lang ?? '').trim().toLowerCase();
  if (explicit === 'luau') return 'luau';
  if (explicit === 'odin') return 'odin';
  if (typeof m.luau_entry === 'string' && m.luau_entry.trim().length > 0) return 'luau';
  return 'odin';
}

export function readProjectVersion(): string | undefined {
  const m = readProjectManifest();
  const v = m?.chiib_version?.trim();
  return v && v.length > 0 ? v : undefined;
}

export function projectHasAndroid(): boolean {
  const m = readProjectManifest();
  return typeof m?.android === 'object' && m.android !== null;
}

export function versionBinDir(ver: string): string {
  return cliState.globalVersionsRoot && ver ? path.join(cliState.globalVersionsRoot, ver, 'bin') : '';
}

function configuredCliPath(): string {
  const configured = vscode.workspace.getConfiguration('chiib').get<string>('cliPath', 'chiib').trim();
  if (!configured || configured === 'chiib') return '';
  return path.isAbsolute(configured) ? configured : path.join(projectRoot(), configured);
}

export function toolsEnv(): { [key: string]: string } {
  const env: NodeJS.ProcessEnv = { ...process.env };
  const cfg = vscode.workspace.getConfiguration('chiib');
  const extra: string[] = [];
  const cli = configuredCliPath();
  if (cli) extra.push(path.dirname(cli));
  const toolsDir = cfg.get<string>('toolsDir', '').trim();
  if (toolsDir.length > 0) extra.push(toolsDir);
  const pinned = readProjectVersion();
  if (pinned) {
    const pdir = versionBinDir(pinned);
    if (pdir) extra.push(pdir);
  }
  const extDir = versionBinDir(cliState.extensionVersion);
  if (extDir) extra.push(extDir);
  extra.push(path.join(os.homedir(), '.local', 'bin'));
  env.PATH = [...extra, env.PATH ?? ''].filter(Boolean).join(path.delimiter);

  const androidSdk = cfg.get<string>('androidSdkPath', '').trim();
  if (androidSdk.length > 0) {
    env.ANDROID_HOME = androidSdk;
    env.ANDROID_SDK_ROOT = androidSdk;
  }
  const androidNdk = cfg.get<string>('androidNdkPath', '').trim();
  if (androidNdk.length > 0) env.ANDROID_NDK_HOME = androidNdk;
  return env as { [key: string]: string };
}

export function resolveCli(): string {
  const cfg = vscode.workspace.getConfiguration('chiib');
  const cli = configuredCliPath();
  if (cli) return cli;
  const toolsDir = cfg.get<string>('toolsDir', '').trim();
  if (toolsDir.length > 0) {
    const c = path.join(toolsDir, 'chiib');
    if (fs.existsSync(c)) return c;
  }
  const pinned = readProjectVersion();
  if (pinned) {
    const c = path.join(versionBinDir(pinned), 'chiib');
    if (fs.existsSync(c)) return c;
  }
  const managed = path.join(versionBinDir(cliState.extensionVersion), 'chiib');
  if (managed && fs.existsSync(managed)) return managed;
  const localBin = path.join(os.homedir(), '.local', 'bin', 'chiib');
  if (fs.existsSync(localBin)) return localBin;
  return 'chiib';
}

export function resolveBin(name: string): string {
  if (name === 'chiib') return resolveCli();
  const cli = configuredCliPath();
  if (cli) {
    const sibling = path.join(path.dirname(cli), name);
    if (fs.existsSync(sibling)) return sibling;
  }
  const cfg = vscode.workspace.getConfiguration('chiib');
  const toolsDir = cfg.get<string>('toolsDir', '').trim();
  if (toolsDir.length > 0) {
    const c = path.join(toolsDir, name);
    if (fs.existsSync(c)) return c;
  }
  const pinned = readProjectVersion();
  if (pinned) {
    const c = path.join(versionBinDir(pinned), name);
    if (fs.existsSync(c)) return c;
  }
  const managed = path.join(versionBinDir(cliState.extensionVersion), name);
  if (managed && fs.existsSync(managed)) return managed;
  const localBin = path.join(os.homedir(), '.local', 'bin', name);
  if (fs.existsSync(localBin)) return localBin;
  return name;
}

export function quoteArg(a: string): string {
  return /\s/.test(a) ? `"${a.replace(/"/g, '\\"')}"` : a;
}

export function execBin(name: string, args: string[], opts: ExecOptions = {}): Promise<ExecResult> {
  const bin = resolveBin(name);
  const cwd = opts.cwd ?? projectRoot();
  if (!opts.quiet) logLine(`[chiib] ${quoteArg(bin)} ${args.map(quoteArg).join(' ')} (cwd: ${cwd})`);
  return new Promise((resolve) => {
    cp.execFile(bin, args, { cwd, env: toolsEnv(), maxBuffer: 12 * 1024 * 1024 }, (err, stdout, stderr) => {
      const code = err && typeof (err as cp.ExecFileException).code === 'number'
        ? ((err as cp.ExecFileException).code as number)
        : err ? 1 : 0;
      const out = (stdout ?? '').trim();
      const errText = (stderr ?? '').trim();
      if (!opts.quiet && code !== 0) {
        if (out) logLine(out);
        if (errText) logLine(errText);
      }
      resolve({ code, stdout: out, stderr: errText });
    });
  });
}

export function execChiib(args: string[], opts: ExecOptions = {}): Promise<ExecResult> {
  return execBin('chiib', args, opts);
}

export function execRpc(args: string[]): Promise<ExecResult> {
  return execBin('chiib-rpc', args);
}

export function resolveAppDir(): string | undefined {
  const configured = vscode.workspace.getConfiguration('chiib').get<string>('appDir', '').trim();
  if (configured.length > 0) {
    return path.isAbsolute(configured) ? configured : path.join(projectRoot(), configured);
  }
  const root = projectRoot();
  const m = readProjectManifest();
  if (m) {
    const entry = m.entry && m.entry.length > 0 ? m.entry : 'src';
    return path.join(root, entry);
  }
  const active = vscode.window.activeTextEditor?.document.uri.fsPath;
  if (active) {
    let dir = path.dirname(active);
    for (let i = 0; i < 6; i++) {
      if (fs.existsSync(path.join(dir, 'main.odin'))) return dir;
      const parent = path.dirname(dir);
      if (parent === dir || !dir.startsWith(root)) break;
      dir = parent;
    }
  }
  return undefined;
}
