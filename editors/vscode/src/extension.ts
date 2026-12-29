import * as cp from 'child_process';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';
import { renderQrSvg } from './qr';

interface ChiibTarget {
  id: string;
  kind: string;
  name: string;
  model?: string;
  state: string;
  abi?: string;
}

interface ExecResult {
  code: number;
  stdout: string;
  stderr: string;
}

interface ExecOptions {
  cwd?: string;
  quiet?: boolean;
}

let selectedTarget: ChiibTarget = {
  id: 'desktop',
  kind: 'Desktop',
  name: 'Desktop',
  state: 'ready',
};
let cachedTargets: ChiibTarget[] = [];
let targetStatus: vscode.StatusBarItem;
let runStatus: vscode.StatusBarItem;
let reloadStatus: vscode.StatusBarItem;
let inspStatus: vscode.StatusBarItem;
let output: vscode.OutputChannel | undefined;
let globalVersionsRoot = '';
let extensionVersion = '0.10.0';
let extensionRoot = '';
let activeRunExecution: vscode.TaskExecution | undefined;
let refreshTimer: NodeJS.Timeout | undefined;
let pushTimer: NodeJS.Timeout | undefined;
const pendingPushFiles = new Set<string>();
let manifestRoots: string[] = [];
let projectUiReady = false;
let projectUiVisible = false;
let toolsChecked = false;
let projectScanSeq = 0;

function logLine(line: string): void {
  output?.appendLine(line);
}

function workspaceFolderRoot(): string {
  const activeUri = vscode.window.activeTextEditor?.document.uri;
  if (activeUri) {
    const folder = vscode.workspace.getWorkspaceFolder(activeUri);
    if (folder) return folder.uri.fsPath;
  }
  return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? process.cwd();
}

function findManifestAncestor(startDir: string, stopAt?: string): string | undefined {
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

function projectRoot(): string {
  const activeUri = vscode.window.activeTextEditor?.document.uri;
  if (activeUri) {
    const folder = vscode.workspace.getWorkspaceFolder(activeUri);
    const found = findManifestAncestor(path.dirname(activeUri.fsPath), folder?.uri.fsPath);
    if (found) return found;
  }
  if (manifestRoots.length > 0) {
    const activeFolder = activeUri ? vscode.workspace.getWorkspaceFolder(activeUri)?.uri.fsPath : undefined;
    const inFolder = activeFolder
      ? manifestRoots.find((r) => r === activeFolder || r.startsWith(activeFolder + path.sep))
      : undefined;
    return inFolder ?? manifestRoots[0];
  }
  return workspaceFolderRoot();
}

interface ChiibManifest {
  chiib_version?: string;
  name?: string;
  lang?: string;
  entry?: string;
  luau_entry?: string;
  hot?: boolean;
  android?: unknown;
}

function readProjectManifest(): ChiibManifest | undefined {
  const manifestPath = path.join(projectRoot(), 'chiib.json');
  if (!fs.existsSync(manifestPath)) return undefined;
  try {
    return JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as ChiibManifest;
  } catch {
    return undefined;
  }
}

function projectLang(): 'odin' | 'luau' | undefined {
  const m = readProjectManifest();
  if (!m) return undefined;
  const explicit = (m.lang ?? '').trim().toLowerCase();
  if (explicit === 'luau') return 'luau';
  if (explicit === 'odin') return 'odin';
  if (typeof m.luau_entry === 'string' && m.luau_entry.trim().length > 0) return 'luau';
  return 'odin';
}

function readProjectVersion(): string | undefined {
  const m = readProjectManifest();
  const v = m?.chiib_version?.trim();
  return v && v.length > 0 ? v : undefined;
}

function projectHasAndroid(): boolean {
  const manifestPath = path.join(projectRoot(), 'chiib.json');
  if (!fs.existsSync(manifestPath)) return false;
  try {
    const m = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { android?: unknown };
    return typeof m.android === 'object' && m.android !== null;
  } catch {
    return false;
  }
}

function versionBinDir(ver: string): string {
  return globalVersionsRoot ? path.join(globalVersionsRoot, ver, 'bin') : '';
}

function configuredCliPath(): string {
  const configured = vscode.workspace.getConfiguration('chiib').get<string>('cliPath', 'chiib').trim();
  if (!configured || configured === 'chiib') return '';
  return path.isAbsolute(configured) ? configured : path.join(projectRoot(), configured);
}

function toolsEnv(): { [key: string]: string } {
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
  const extDir = versionBinDir(extensionVersion);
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

function resolveCli(): string {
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
  const managed = path.join(versionBinDir(extensionVersion), 'chiib');
  if (fs.existsSync(managed)) return managed;
  const localBin = path.join(os.homedir(), '.local', 'bin', 'chiib');
  if (fs.existsSync(localBin)) return localBin;
  return 'chiib';
}

function resolveBin(name: string): string {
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
  const managed = path.join(versionBinDir(extensionVersion), name);
  if (fs.existsSync(managed)) return managed;
  const localBin = path.join(os.homedir(), '.local', 'bin', name);
  if (fs.existsSync(localBin)) return localBin;
  return name;
}

function quoteArg(a: string): string {
  return /\s/.test(a) ? `"${a.replace(/"/g, '\\"')}"` : a;
}

function execBin(name: string, args: string[], opts: ExecOptions = {}): Promise<ExecResult> {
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

function execChiib(args: string[], opts: ExecOptions = {}): Promise<ExecResult> {
  return execBin('chiib', args, opts);
}

function execRpc(args: string[]): Promise<ExecResult> {
  return execBin('chiib-rpc', args);
}

function majorMinor(ver: string): string {
  const parts = ver.replace(/^v/, '').split('.');
  return parts.length >= 2 ? `${parts[0]}.${parts[1]}` : ver;
}

function downloadToolsVersion(ver: string): void {
  if (process.platform !== 'linux' || process.arch !== 'x64') {
    void vscode.window.showWarningMessage('Automatic chiib tool download is currently available only for Linux x86_64.');
    return;
  }
  const dir = versionBinDir(ver);
  if (!dir) return;
  fs.mkdirSync(dir, { recursive: true });
  const tag = ver.startsWith('v') ? ver : `v${ver}`;
  const url = `https://github.com/goddrinksjava/chiib/releases/download/${tag}/chiib-tools-linux-x86_64.tar.gz`;
  const term = vscode.window.createTerminal({ name: `chiib: Install ${tag}`, cwd: dir });
  term.show(true);
  term.sendText(`curl -fsSL ${url} | tar -xz && echo "chiib tools ${tag} installed"`);
}

async function checkToolsInstalled(): Promise<void> {
  const pinned = readProjectVersion();
  const desired = pinned ?? extensionVersion;
  const res = await execChiib(['--version', '--json'], { quiet: true });

  if (res.code === 0) {
    try {
      const info = JSON.parse(res.stdout) as { version?: string };
      if (info.version && majorMinor(info.version) !== majorMinor(desired)) {
        const msg = pinned
          ? `chiib.json pins chiib ${pinned}, but active chiib is ${info.version}.`
          : `chiib ${info.version} differs from extension version ${extensionVersion}.`;
        const choice = await vscode.window.showWarningMessage(msg, `Download v${desired}`, 'Configure Path');
        if (choice === `Download v${desired}`) {
          downloadToolsVersion(desired);
        } else if (choice === 'Configure Path') {
          void vscode.commands.executeCommand('workbench.action.openSettings', 'chiib.cliPath');
        }
      }
    } catch {
      // ignore non-JSON output from older binaries
    }
    return;
  }

  const root = workspaceFolderRoot();
  const hasInstallScript = fs.existsSync(path.join(root, 'scripts', 'install-tools.sh'));
  const dlLabel = `Download v${desired}`;
  const actions = hasInstallScript
    ? ['Build Locally', dlLabel, 'Configure Path']
    : [dlLabel, 'Open Releases', 'Configure Path'];

  const choice = await vscode.window.showInformationMessage(
    `chiib was not found. Install chiib developer tools (${desired})?`,
    ...actions,
  );
  if (choice === 'Build Locally') {
    const term = vscode.window.createTerminal({ name: 'chiib: Install Tools', cwd: root });
    term.show(true);
    term.sendText('sh scripts/install-tools.sh');
  } else if (choice === dlLabel) {
    downloadToolsVersion(desired);
  } else if (choice === 'Open Releases') {
    void vscode.env.openExternal(vscode.Uri.parse('https://github.com/goddrinksjava/chiib/releases'));
  } else if (choice === 'Configure Path') {
    void vscode.commands.executeCommand('workbench.action.openSettings', 'chiib.cliPath');
  }
}

function resolveAppDir(): string | undefined {
  const configured = vscode.workspace.getConfiguration('chiib').get<string>('appDir', '').trim();
  if (configured.length > 0) {
    return path.isAbsolute(configured) ? configured : path.join(projectRoot(), configured);
  }
  const root = projectRoot();
  const manifestPath = path.join(root, 'chiib.json');
  if (fs.existsSync(manifestPath)) {
    try {
      const m = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { entry?: string };
      const entry = m.entry && m.entry.length > 0 ? m.entry : 'src';
      return path.join(root, entry);
    } catch {
      // fall through to editor-based discovery
    }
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

function updateTargetStatus(): void {
  if (targetStatus) {
    const icon = selectedTarget.id === 'desktop' ? '$(vm)' : '$(device-mobile)';
    targetStatus.text = `${icon} ${selectedTarget.name} $(chevron-down)`;
    targetStatus.tooltip = `Target: ${selectedTarget.name} (${selectedTarget.id})\nClick to switch chiib deployment target (Desktop / Android)`;
  }
  void vscode.commands.executeCommand(
    'setContext',
    'chiib.hasAndroidDevice',
    cachedTargets.some((t) => t.id !== 'desktop' && t.state === 'device'),
  );
}

function updateRunStatus(): void {
  if (!runStatus) return;
  if (activeRunExecution) {
    runStatus.text = '$(debug-stop) Stop';
    runStatus.tooltip = 'Stop running chiib app';
    runStatus.command = 'chiib.stop';
  } else {
    runStatus.text = '$(play) Run';
    runStatus.tooltip = `Run chiib app on ${selectedTarget.name}`;
    runStatus.command = 'chiib.run';
  }
}

function persistTarget(context: vscode.ExtensionContext): void {
  void context.workspaceState.update('chiib.selectedTarget', selectedTarget);
}

async function refreshTargets(notify = false): Promise<boolean> {
  const res = await execChiib(['devices', '--json'], { quiet: !notify });
  if (res.code !== 0) {
    if (notify) vscode.window.showErrorMessage(`chiib devices failed: ${res.stderr || res.stdout}`);
    return false;
  }
  let targets: ChiibTarget[] = [];
  try {
    targets = JSON.parse(res.stdout) as ChiibTarget[];
  } catch {
    if (notify) vscode.window.showErrorMessage('chiib devices returned invalid JSON.');
    return false;
  }
  cachedTargets = targets;
  const match = targets.find((t) => t.id === selectedTarget.id);
  if (match) selectedTarget = { ...selectedTarget, ...match };
  else if (selectedTarget.id !== 'desktop') selectedTarget = targets[0] ?? { id: 'desktop', kind: 'Desktop', name: 'Desktop', state: 'ready' };
  updateTargetStatus();
  return true;
}

async function cmdSelectTarget(): Promise<void> {
  await refreshTargets(true);
  type TargetPick = vscode.QuickPickItem & { target?: ChiibTarget; refresh?: boolean };
  const items: TargetPick[] = cachedTargets.map((t) => ({
    label: `${t.id === 'desktop' ? '$(vm)' : '$(device-mobile)'} ${t.name}`,
    description: `${t.id}  [${t.state}${t.abi ? ', ' + t.abi : ''}]${t.id === selectedTarget.id ? '  — current' : ''}`,
    target: t,
  }));
  items.push({
    label: '$(refresh) Refresh devices',
    description: 'Re-scan desktop and Android targets',
    refresh: true,
  });
  const picked = await vscode.window.showQuickPick(items, { placeHolder: 'Select chiib target device' });
  if (!picked) return;
  if (picked.refresh) {
    await refreshTargets(true);
    return;
  }
  if (picked.target) {
    selectedTarget = picked.target;
    persistTarget(currentContext);
    updateTargetStatus();
    updateRunStatus();
  }
}

let currentContext: vscode.ExtensionContext;

async function cmdNewProject(): Promise<void> {
  const lang = await vscode.window.showQuickPick(
    [
      { label: 'odin', description: 'Odin app (native state/UI; chiib-hot DLL reload on desktop)' },
      { label: 'luau', description: 'Luau app (thin Odin host + reloadable scripts/app.luau)' },
    ],
    { placeHolder: 'Step 1/2: Select language' },
  );
  if (!lang) return;

  const platform = await vscode.window.showQuickPick(
    [
      { label: 'desktop', description: 'Desktop (Linux/Wayland + Vulkan, chiib-hot for Odin)' },
      { label: 'mobile', description: 'Mobile (Material 3 widgets + AndroidManifest.xml + remote inspector)' },
      { label: 'both', description: 'Desktop + Mobile (adaptive layout + AndroidManifest.xml)' },
    ],
    { placeHolder: 'Step 2/2: Select target platform(s)' },
  );
  if (!platform) return;

  const name = await vscode.window.showInputBox({ prompt: 'Project name', value: 'my_chiib_app' });
  if (!name) return;

  const parentUris = await vscode.window.showOpenDialog({
    canSelectFiles: false,
    canSelectFolders: true,
    canSelectMany: false,
    openLabel: 'Select parent folder',
  });
  if (!parentUris || parentUris.length === 0) return;

  const targetDir = path.join(parentUris[0].fsPath, name);
  const res = await vscode.window.withProgress(
    { location: vscode.ProgressLocation.Notification, title: `Scaffolding ${name} (vendoring chiib submodule)...` },
    () => execChiib(['new', targetDir, '--lang', lang.label, '--platform', platform.label, '--name', name], {
      cwd: parentUris[0].fsPath,
    }),
  );
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib new failed: ${res.stderr || res.stdout}`);
    return;
  }
  await vscode.commands.executeCommand('vscode.openFolder', vscode.Uri.file(targetDir), false);
}

async function runTask(label: string, bin: string, args: string[], cwd = projectRoot()): Promise<vscode.TaskExecution | undefined> {
  const folder = vscode.workspace.getWorkspaceFolder(vscode.Uri.file(cwd)) ?? vscode.workspace.workspaceFolders?.[0];
  if (!folder) {
    vscode.window.showWarningMessage('Open a chiib workspace folder first.');
    return undefined;
  }
  const task = new vscode.Task(
    { type: 'chiib', task: label },
    folder,
    label,
    'chiib',
    new vscode.ProcessExecution(resolveBin(bin), args, { cwd, env: toolsEnv() }),
  );
  task.presentationOptions = {
    reveal: vscode.TaskRevealKind.Always,
    panel: vscode.TaskPanelKind.Dedicated,
    clear: false,
  };
  try {
    return await vscode.tasks.executeTask(task);
  } catch (err) {
    vscode.window.showErrorMessage(`chiib ${label} failed: ${String(err)}`);
    return undefined;
  }
}

async function cmdBuildApk(): Promise<void> {
  const appDir = resolveAppDir();
  const args = ['build-apk'];
  if (appDir) args.push(appDir);
  await runTask('Build Android APK', 'chiib', args);
}

async function cmdRun(): Promise<void> {
  if (activeRunExecution) {
    vscode.window.showInformationMessage('A chiib app is already running. Stop it first.');
    return;
  }
  let appDir = resolveAppDir();
  if (!appDir) {
    const entered = await vscode.window.showInputBox({
      prompt: 'Enter chiib app directory to run',
      value: 'src',
    });
    if (!entered) return;
    appDir = path.isAbsolute(entered) ? entered : path.join(projectRoot(), entered);
  }

  const cfg = vscode.workspace.getConfiguration('chiib');
  const backend = cfg.get<string>('backend', 'auto');
  const inspect = cfg.get<boolean>('runWithInspector', true);
  const args = ['run', appDir, '--target', selectedTarget.id];
  if (inspect) args.push('--inspect');
  if (selectedTarget.id === 'desktop' && backend && backend !== 'auto') args.push('--backend', backend);
  if (selectedTarget.id !== 'desktop' && selectedTarget.abi) args.push('--abi', selectedTarget.abi);

  const exec = await runTask('Run chiib app', 'chiib', args);
  if (exec) {
    activeRunExecution = exec;
    updateRunStatus();
  }
}

function cmdStop(): void {
  if (!activeRunExecution) {
    vscode.window.showInformationMessage('No chiib app launched by this window is running.');
    return;
  }
  activeRunExecution.terminate();
  activeRunExecution = undefined;
  updateRunStatus();
}

async function cmdReload(): Promise<void> {
  const lang = projectLang();
  const args = ['reload'];
  const active = vscode.window.activeTextEditor?.document.uri.fsPath;
  if (lang === 'luau' && active && active.endsWith('.luau')) args.push(active);
  const res = await execChiib(args);
  if (res.code === 0) {
    const label = lang === 'luau' ? 'Luau script reloaded' : 'Hot reloaded';
    vscode.window.setStatusBarMessage(`$(check) chiib: ${label}`, 2500);
  } else {
    vscode.window.showErrorMessage(`chiib reload failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdPushLuau(filePath?: string, silent = false): Promise<void> {
  const targetFile = filePath ?? vscode.window.activeTextEditor?.document.uri.fsPath;
  const useManifestEntry = (!targetFile || !targetFile.endsWith('.luau')) && projectLang() === 'luau';
  if (!useManifestEntry && (!targetFile || !targetFile.endsWith('.luau'))) {
    if (!silent) vscode.window.showWarningMessage('Open a .luau file to push.');
    return;
  }
  const args = useManifestEntry ? ['push'] : ['push', targetFile as string];
  const res = await execChiib(args, { quiet: silent });
  if (res.code === 0) {
    const label = useManifestEntry ? 'Luau entry' : path.basename(targetFile as string);
    vscode.window.setStatusBarMessage(`$(cloud-upload) chiib: Pushed ${label}`, 2500);
  } else if (silent) {
    logLine(`chiib push on save failed for ${targetFile ?? 'luau_entry'}: ${res.stderr || res.stdout}`);
  } else {
    vscode.window.showErrorMessage(`chiib push failed: ${res.stderr || res.stdout}`);
  }
}

function schedulePushOnSave(doc: vscode.TextDocument): void {
  if (!doc.fileName.endsWith('.luau')) return;
  if (!vscode.workspace.getConfiguration('chiib').get<boolean>('pushLuauOnSave', false)) return;
  pendingPushFiles.add(doc.uri.fsPath);
  if (pushTimer) clearTimeout(pushTimer);
  pushTimer = setTimeout(async () => {
    const files = [...pendingPushFiles];
    pendingPushFiles.clear();
    pushTimer = undefined;
    for (const f of files) await cmdPushLuau(f, true);
  }, 350);
}

async function cmdPickInApp(): Promise<void> {
  const res = await execRpc(['pick', 'begin']);
  if (res.code === 0) {
    vscode.window.showInformationMessage('Pick armed — click the desktop target or tap the Android device, then inspect it in the DevTools Companion.');
  } else {
    vscode.window.showErrorMessage(`chiib pick failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdCancelPick(): Promise<void> {
  const res = await execRpc(['pick', 'cancel']);
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib pick cancel failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdOpenInspector(): Promise<void> {
  const appDir = resolveAppDir();
  const args = ['devtools'];
  if (appDir) args.push('--app', appDir);
  const res = await execChiib(args);
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib-inspect launch failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdDebugLuau(): Promise<void> {
  const folder = vscode.workspace.workspaceFolders?.[0];
  await vscode.debug.startDebugging(folder, {
    type: 'chiib-luau',
    name: `chiib Luau (${selectedTarget.id})`,
    request: 'attach',
    target: selectedTarget.id,
    workspace: projectRoot(),
  });
}

async function cmdDebugOdin(): Promise<void> {
  const appDir = resolveAppDir();
  const args = ['debug', '--json', '--target', selectedTarget.id];
  if (appDir) args.push(appDir);
  if (vscode.workspace.getConfiguration('chiib').get<boolean>('runWithInspector', true)) args.push('--inspect');
  if (selectedTarget.id !== 'desktop' && selectedTarget.abi) args.push('--abi', selectedTarget.abi);
  const res = await vscode.window.withProgress(
    { location: vscode.ProgressLocation.Notification, title: `Preparing Odin debug (${selectedTarget.id})...` },
    () => execChiib(args),
  );
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib debug failed: ${res.stderr || res.stdout}`);
    return;
  }
  let info: { mode?: string; program?: string; connect?: string } = {};
  try {
    info = JSON.parse(res.stdout) as typeof info;
  } catch {
    vscode.window.showInformationMessage(res.stdout);
    return;
  }

  const hasCodeLldb = vscode.extensions.getExtension('vadimcn.vscode-lldb') !== undefined;
  const folder = vscode.workspace.workspaceFolders?.[0];
  if (info.mode === 'desktop' && info.program) {
    if (hasCodeLldb) {
      await vscode.debug.startDebugging(folder, {
        type: 'lldb',
        request: 'launch',
        name: 'chiib Odin (Desktop)',
        program: info.program,
        cwd: projectRoot(),
      });
    } else {
      const term = vscode.window.createTerminal({ name: 'chiib: LLDB', cwd: projectRoot() });
      term.show(true);
      term.sendText(`lldb ${quoteArg(info.program)}`);
    }
  } else if (info.mode === 'android' && info.connect) {
    if (hasCodeLldb) {
      await vscode.debug.startDebugging(folder, {
        type: 'lldb',
        request: 'attach',
        name: `chiib Odin (${selectedTarget.id})`,
        initCommands: ['platform select remote-android', `platform connect ${info.connect}`],
      });
    } else {
      vscode.window.showInformationMessage(`Android lldb-server ready at ${info.connect} (install CodeLLDB or attach with lldb).`);
    }
  }
}

function renderQrPanelHtml(svg: string, status: string, isError = false, done = false): string {
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <style>
    body { font-family: var(--vscode-font-family); color: var(--vscode-foreground); background: var(--vscode-editor-background); padding: 24px; text-align: center; }
    .card { display: inline-block; padding: 20px; border-radius: 12px; background: var(--vscode-sideBar-background); border: 1px solid var(--vscode-panel-border); max-width: 360px; }
    .qr { display: inline-block; padding: 12px; background: #ffffff; border-radius: 8px; margin: 12px 0; }
    .status { margin-top: 12px; font-size: 13px; color: ${isError ? 'var(--vscode-errorForeground)' : done ? 'var(--vscode-testing-iconPassed)' : 'var(--vscode-descriptionForeground)'}; }
    ol { text-align: left; font-size: 12px; line-height: 1.6; color: var(--vscode-descriptionForeground); padding-left: 18px; }
    p.hint { font-size: 11px; color: var(--vscode-descriptionForeground); }
  </style>
</head>
<body>
  <div class="card">
    <h2 style="margin:0 0 8px;">Pair Android Device over Wi-Fi</h2>
    <div class="qr">${svg}</div>
    <ol>
      <li>Connect your phone and PC to the same Wi-Fi network.</li>
      <li>Open <b>Developer options → Wireless debugging</b>.</li>
      <li>Tap <b>Pair device with QR code</b> and scan above.</li>
    </ol>
    <div class="status">${status}</div>
    <p class="hint">Close this panel to cancel.</p>
  </div>
</body>
</html>`;
}

async function cmdPairAndroidQr(): Promise<void> {
  const startRes = await execChiib(['android', 'qr-start', '--json']);
  if (startRes.code !== 0) {
    vscode.window.showErrorMessage(`chiib Android QR pairing failed: ${startRes.stderr || startRes.stdout}`);
    return;
  }
  let info: { service?: string; password?: string; payload?: string } = {};
  try {
    info = JSON.parse(startRes.stdout) as typeof info;
  } catch {
    vscode.window.showErrorMessage('chiib Android QR pairing returned invalid JSON.');
    return;
  }
  if (!info.service || !info.password || !info.payload) {
    vscode.window.showErrorMessage('chiib Android QR pairing returned incomplete credentials.');
    return;
  }
  const svg = renderQrSvg(info.payload, 260);
  const panel = vscode.window.createWebviewPanel(
    'chiibAdbQr',
    'chiib: Pair Android Device (QR)',
    vscode.ViewColumn.Beside,
    { enableScripts: false },
  );

  panel.webview.html = renderQrPanelHtml(svg, 'Waiting for phone to scan QR code...');
  let disposed = false;
  panel.onDidDispose(() => { disposed = true; });

  const deadline = Date.now() + 180_000;
  let pairedEndpoint: string | undefined;
  while (!disposed && Date.now() < deadline) {
    const findRes = await execChiib(['android', 'mdns-find', '--service', info.service, '--json'], { quiet: true });
    if (disposed) return;
    if (findRes.code === 0) {
      try {
        const found = JSON.parse(findRes.stdout) as { endpoint?: string };
        if (found.endpoint) {
          pairedEndpoint = found.endpoint;
          break;
        }
      } catch {
        // keep polling
      }
    }
    await new Promise((r) => setTimeout(r, 800));
  }

  if (disposed) return;
  if (!pairedEndpoint) {
    panel.webview.html = renderQrPanelHtml(svg, 'Timed out waiting for QR scan (3 min). Close and re-run the command to try again.', true);
    return;
  }

  panel.webview.html = renderQrPanelHtml(svg, `Found phone at ${pairedEndpoint} — pairing...`);
  const pairRes = await execChiib(['android', 'pair', pairedEndpoint, info.password, '--json']);
  if (disposed) return;
  let pairInfo: { ok?: boolean; message?: string } = {};
  try {
    pairInfo = JSON.parse(pairRes.stdout) as typeof pairInfo;
  } catch {
    // fall through to failure message
  }
  if (pairRes.code !== 0 || !pairInfo.ok) {
    const msg = pairInfo.message || pairRes.stderr || pairRes.stdout || 'pairing failed';
    panel.webview.html = renderQrPanelHtml(svg, `Pairing failed: ${msg}`, true);
    vscode.window.showErrorMessage(`ADB QR pairing failed: ${msg}`);
    return;
  }

  panel.webview.html = renderQrPanelHtml(svg, 'Paired! Waiting for Wireless Debugging connection...', false, true);
  await new Promise((r) => setTimeout(r, 2000));
  if (disposed) return;
  await refreshTargets();
  const android = cachedTargets.find((t) => t.id !== 'desktop' && t.state === 'device');
  if (android) {
    selectedTarget = android;
    persistTarget(currentContext);
    updateTargetStatus();
    panel.webview.html = renderQrPanelHtml(svg, `Connected and selected: ${android.name} (${android.id})`, false, true);
    vscode.window.showInformationMessage(`Android paired & selected: ${android.name} (${android.id})`);
    return;
  }
  panel.webview.html = renderQrPanelHtml(svg, 'Paired successfully! Click the status bar target to select your phone.', false, true);
  vscode.window.showInformationMessage('Android device paired via QR code!');
}

function parseOkMessage(stdout: string, stderr: string, code: number): { ok: boolean; message: string } {
  try {
    const parsed = JSON.parse(stdout) as { ok?: boolean; message?: string; error?: string };
    if (typeof parsed.ok === 'boolean') {
      return { ok: parsed.ok, message: parsed.message ?? parsed.error ?? '' };
    }
  } catch {
    // fall through
  }
  return { ok: code === 0, message: stderr || stdout };
}

async function cmdPairAndroidWifi(): Promise<void> {
  const pairAddr = await vscode.window.showInputBox({
    prompt: 'Wi-Fi Pairing IP:Port (from Developer options -> Wireless debugging -> Pair with pairing code)',
    placeHolder: '192.168.1.42:37123',
  });
  if (!pairAddr) return;
  const code = await vscode.window.showInputBox({
    prompt: '6-digit Wi-Fi pairing code',
    placeHolder: '123456',
  });
  if (!code) return;

  const res = await execChiib(['android', 'pair', pairAddr.trim(), code.trim(), '--json']);
  const info = parseOkMessage(res.stdout, res.stderr, res.code);
  if (!info.ok) {
    vscode.window.showErrorMessage(`adb pair failed: ${info.message}`);
    return;
  }
  vscode.window.showInformationMessage(`Paired: ${info.message}`);
  await cmdConnectAndroidWifi();
}

async function cmdConnectAndroidWifi(): Promise<void> {
  const connAddr = await vscode.window.showInputBox({
    prompt: 'Wireless Debugging IP:Port (shown on main Wireless debugging screen)',
    placeHolder: '192.168.1.42:41234',
  });
  if (!connAddr) return;

  const res = await execChiib(['android', 'connect', connAddr.trim(), '--json']);
  const info = parseOkMessage(res.stdout, res.stderr, res.code);
  if (!info.ok) {
    vscode.window.showErrorMessage(`adb connect failed: ${info.message}`);
    return;
  }
  vscode.window.showInformationMessage(`ADB connected: ${info.message}`);
  await cmdSelectTarget();
}

async function cmdLaunchEmulator(): Promise<void> {
  const res = await execChiib(['android', 'emulators', '--json']);
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib Android emulator list failed: ${res.stderr || res.stdout}`);
    return;
  }
  let avds: string[] = [];
  try {
    const parsed = JSON.parse(res.stdout) as { avds?: string[] };
    avds = parsed.avds ?? [];
  } catch {
    vscode.window.showErrorMessage('chiib Android emulator list returned invalid JSON.');
    return;
  }
  if (avds.length === 0) {
    vscode.window.showWarningMessage('No Android AVDs found (create one in Android Studio Device Manager).');
    return;
  }
  const picked = await vscode.window.showQuickPick(avds, { placeHolder: 'Select Android Emulator (AVD) to launch' });
  if (!picked) return;
  const launch = await execChiib(['android', 'emulator', picked]);
  if (launch.code !== 0) {
    vscode.window.showErrorMessage(`chiib emulator launch failed: ${launch.stderr || launch.stdout}`);
    return;
  }
  vscode.window.showInformationMessage(`Launching emulator "${picked}"...`);
}

async function cmdForwardAndroid(): Promise<void> {
  if (selectedTarget.id === 'desktop') {
    vscode.window.showWarningMessage('Select an Android device from the status bar first.');
    return;
  }
  const res = await execChiib(['android', 'forward', '--target', selectedTarget.id]);
  if (res.code === 0) {
    vscode.window.setStatusBarMessage(`$(plug) ${res.stdout}`, 3500);
  } else {
    vscode.window.showErrorMessage(`chiib forward failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdDoctor(): Promise<void> {
  output?.clear();
  output?.show(true);
  const res = await execChiib(['doctor']);
  logLine(res.stdout || res.stderr || 'No output from chiib doctor');
}

function findChiibLuauDefs(): string | undefined {
  const root = projectRoot();
  const projDefs = path.join(root, '.chiib', 'chiib.d.luau');
  if (fs.existsSync(projDefs)) return '.chiib/chiib.d.luau';
  const localDefs = path.join(root, 'luau', 'chiib.d.luau');
  if (fs.existsSync(localDefs)) return 'luau/chiib.d.luau';
  if (extensionRoot) {
    const bundled = path.join(extensionRoot, 'chiib.d.luau');
    if (fs.existsSync(bundled)) return bundled;
  }
  return undefined;
}

async function cmdConfigureLuauLsp(): Promise<void> {
  const sync = await execChiib(['sync-types']);
  if (sync.code !== 0) {
    vscode.window.showWarningMessage(`Could not sync chiib Luau definitions: ${sync.stderr || sync.stdout}`);
  }
  const defs = findChiibLuauDefs();
  if (!defs) {
    vscode.window.showWarningMessage('Could not locate luau/chiib.d.luau (run chiib sync-types or check CHIIB_ROOT).');
    return;
  }
  const cfg = vscode.workspace.getConfiguration('luau-lsp');
  const current = cfg.get<string[]>('types.definitionFiles', []);
  if (!current.includes(defs)) {
    await cfg.update('types.definitionFiles', [...current, defs], vscode.ConfigurationTarget.Workspace);
  }
  await cfg.update('platform.type', 'standard', vscode.ConfigurationTarget.Workspace);
  vscode.window.showInformationMessage(`Configured luau-lsp with ${defs}.`);
}

async function scanManifestRoots(): Promise<string[]> {
  const files = await vscode.workspace.findFiles('**/chiib.json', '**/{node_modules,vendor}/**', 32);
  const roots = files.map((f) => path.dirname(f.fsPath));
  roots.sort((a, b) => a.localeCompare(b));
  return roots;
}

function updateReloadStatus(): void {
  if (!reloadStatus) return;
  const lang = projectLang();
  reloadStatus.text = '$(debug-restart)';
  reloadStatus.tooltip = lang === 'luau'
    ? 'Reload Luau app (chiib reload → push scripts/app.luau)'
    : 'Hot Reload Odin app (chiib reload → chiib-hot DLL swap)';
}

function setupProjectUi(): void {
  if (projectUiReady) {
    if (!projectUiVisible) {
      targetStatus.show();
      runStatus.show();
      reloadStatus.show();
      inspStatus.show();
      projectUiVisible = true;
    }
    return;
  }
  projectUiReady = true;
  projectUiVisible = true;

  targetStatus = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 100);
  targetStatus.command = 'chiib.selectTarget';
  updateTargetStatus();
  targetStatus.show();

  runStatus = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 99);
  updateRunStatus();
  runStatus.show();

  reloadStatus = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 98);
  reloadStatus.command = 'chiib.reload';
  updateReloadStatus();
  reloadStatus.show();

  inspStatus = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 97);
  inspStatus.text = '$(inspect)';
  inspStatus.tooltip = 'Open native chiib DevTools Companion';
  inspStatus.command = 'chiib.openInspector';
  inspStatus.show();

  currentContext.subscriptions.push(targetStatus, runStatus, reloadStatus, inspStatus);
}

function startRefreshTimer(): void {
  if (refreshTimer) return;
  refreshTimer = setInterval(() => {
    if (!vscode.window.state.focused || !projectUiVisible) return;
    void refreshTargets();
  }, 10000);
}

function stopRefreshTimer(): void {
  if (!refreshTimer) return;
  clearInterval(refreshTimer);
  refreshTimer = undefined;
}

function teardownProjectUi(): void {
  stopRefreshTimer();
  if (!projectUiVisible) return;
  projectUiVisible = false;
  targetStatus?.hide();
  runStatus?.hide();
  reloadStatus?.hide();
  inspStatus?.hide();
}

async function refreshProjectState(): Promise<void> {
  const seq = ++projectScanSeq;
  const roots = await scanManifestRoots();
  if (seq !== projectScanSeq) return;
  manifestRoots = roots;
  const isProject = roots.length > 0;
  const lang = isProject ? projectLang() : undefined;
  await vscode.commands.executeCommand('setContext', 'chiib.isProject', isProject);
  await vscode.commands.executeCommand('setContext', 'chiib.isLuauProject', lang === 'luau');
  await vscode.commands.executeCommand('setContext', 'chiib.isOdinProject', lang === 'odin');
  await vscode.commands.executeCommand('setContext', 'chiib.hasAndroid', isProject && projectHasAndroid());
  if (!isProject) {
    await vscode.commands.executeCommand('setContext', 'chiib.hasAndroidDevice', false);
    teardownProjectUi();
    return;
  }
  setupProjectUi();
  updateReloadStatus();
  startRefreshTimer();
  if (!toolsChecked) {
    toolsChecked = true;
    void checkToolsInstalled();
  }
  await refreshTargets();
}

export function activate(context: vscode.ExtensionContext): void {
  currentContext = context;
  extensionRoot = context.extensionPath;
  globalVersionsRoot = path.join(context.globalStorageUri.fsPath, 'versions');
  const pkgVer = (context.extension.packageJSON as { version?: string })?.version;
  if (pkgVer) extensionVersion = pkgVer;
  output = vscode.window.createOutputChannel('chiib');
  context.subscriptions.push(output);

  const saved = context.workspaceState.get<ChiibTarget>('chiib.selectedTarget');
  if (saved && saved.id) selectedTarget = saved;

  const manifestWatcher = vscode.workspace.createFileSystemWatcher('**/chiib.json');
  const onManifestChanged = () => { void refreshProjectState(); };
  manifestWatcher.onDidCreate(onManifestChanged);
  manifestWatcher.onDidChange(onManifestChanged);
  manifestWatcher.onDidDelete(onManifestChanged);

  context.subscriptions.push(
    manifestWatcher,
    vscode.commands.registerCommand('chiib.newProject', cmdNewProject),
    vscode.commands.registerCommand('chiib.run', cmdRun),
    vscode.commands.registerCommand('chiib.stop', cmdStop),
    vscode.commands.registerCommand('chiib.debugLuau', cmdDebugLuau),
    vscode.commands.registerCommand('chiib.debugOdin', cmdDebugOdin),
    vscode.commands.registerCommand('chiib.forwardAndroid', cmdForwardAndroid),
    vscode.commands.registerCommand('chiib.pairAndroidQr', cmdPairAndroidQr),
    vscode.commands.registerCommand('chiib.pairAndroidWifi', cmdPairAndroidWifi),
    vscode.commands.registerCommand('chiib.connectAndroidWifi', cmdConnectAndroidWifi),
    vscode.commands.registerCommand('chiib.launchEmulator', cmdLaunchEmulator),
    vscode.commands.registerCommand('chiib.buildApk', cmdBuildApk),
    vscode.commands.registerCommand('chiib.reload', cmdReload),
    vscode.commands.registerCommand('chiib.pushLuau', () => cmdPushLuau()),
    vscode.commands.registerCommand('chiib.selectTarget', cmdSelectTarget),
    vscode.commands.registerCommand('chiib.openInspector', cmdOpenInspector),
    vscode.commands.registerCommand('chiib.pickInApp', cmdPickInApp),
    vscode.commands.registerCommand('chiib.cancelPick', cmdCancelPick),
    vscode.commands.registerCommand('chiib.doctor', cmdDoctor),
    vscode.commands.registerCommand('chiib.configureLuauLsp', cmdConfigureLuauLsp),
    vscode.debug.registerDebugAdapterDescriptorFactory('chiib-luau', {
      createDebugAdapterDescriptor: () =>
        new vscode.DebugAdapterExecutable(resolveBin('chiib-dap'), [], {
          cwd: projectRoot(),
          env: toolsEnv(),
        }),
    }),
    vscode.workspace.onDidSaveTextDocument(schedulePushOnSave),
    vscode.workspace.onDidChangeWorkspaceFolders(() => { void refreshProjectState(); }),
    vscode.window.onDidChangeWindowState((state) => {
      if (state.focused && projectUiVisible) void refreshTargets();
    }),
    vscode.tasks.onDidEndTaskProcess((e) => {
      if (e.execution === activeRunExecution) {
        activeRunExecution = undefined;
        updateRunStatus();
      }
    }),
  );

  void refreshProjectState();
}

export function deactivate(): void {
  stopRefreshTimer();
  if (pushTimer) {
    clearTimeout(pushTimer);
    pushTimer = undefined;
  }
  pendingPushFiles.clear();
}
