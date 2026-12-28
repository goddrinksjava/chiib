import * as cp from 'child_process';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import * as vscode from 'vscode';

interface ChiibTarget {
  id: string;
  kind: string;
  name: string;
  model?: string;
  state: string;
  abi?: string;
}

let selectedTarget: ChiibTarget = {
  id: 'desktop',
  kind: 'Desktop',
  name: 'Desktop',
  state: 'ready',
};
let runTerminal: vscode.Terminal | undefined;
let targetStatus: vscode.StatusBarItem;
let globalVersionsRoot = '';
let extensionVersion = '0.1.0';

function readProjectVersion(): string | undefined {
  const manifestPath = path.join(workspaceRoot(), 'chiib.json');
  if (!fs.existsSync(manifestPath)) return undefined;
  try {
    const m = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { chiib_version?: string };
    const v = m.chiib_version?.trim();
    return v && v.length > 0 ? v : undefined;
  } catch {
    return undefined;
  }
}

function versionBinDir(ver: string): string {
  return globalVersionsRoot ? path.join(globalVersionsRoot, ver, 'bin') : '';
}

function toolsEnv(): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...process.env };
  const cfg = vscode.workspace.getConfiguration('chiib');
  const extra: string[] = [];
  const toolsDir = cfg.get<string>('toolsDir', '').trim();
  if (toolsDir.length > 0) extra.push(toolsDir);
  const pinned = readProjectVersion();
  if (pinned) {
    const pdir = versionBinDir(pinned);
    if (pdir) extra.push(pdir);
  }
  extra.push(path.join(os.homedir(), '.local', 'bin'));
  const extDir = versionBinDir(extensionVersion);
  if (extDir) extra.push(extDir);
  env.PATH = [...extra, env.PATH ?? ''].filter(Boolean).join(path.delimiter);

  const androidSdk = cfg.get<string>('androidSdkPath', '').trim();
  if (androidSdk.length > 0) env.ANDROID_HOME = androidSdk;
  const androidNdk = cfg.get<string>('androidNdkPath', '').trim();
  if (androidNdk.length > 0) env.ANDROID_NDK_HOME = androidNdk;
  return env;
}

// Precedence:
//   1. Explicit chiib.ctlPath or chiib.toolsDir
//   2. Project-pinned chiib_version in globalStorageUri/versions/<ver>/bin
//   3. System PATH / ~/.local/bin
//   4. Extension-managed fallback in globalStorageUri/versions/<ext-ver>/bin
function ctlPath(): string {
  const cfg = vscode.workspace.getConfiguration('chiib');
  const configured = cfg.get<string>('ctlPath', 'chiib-ctl').trim();
  if (configured.length > 0 && configured !== 'chiib-ctl') {
    return configured;
  }
  const toolsDir = cfg.get<string>('toolsDir', '').trim();
  if (toolsDir.length > 0) {
    const c = path.join(toolsDir, 'chiib-ctl');
    if (fs.existsSync(c)) return c;
  }
  const pinned = readProjectVersion();
  if (pinned) {
    const c = path.join(versionBinDir(pinned), 'chiib-ctl');
    if (fs.existsSync(c)) return c;
  }
  const localBin = path.join(os.homedir(), '.local', 'bin', 'chiib-ctl');
  if (fs.existsSync(localBin)) return localBin;

  const managed = path.join(versionBinDir(extensionVersion), 'chiib-ctl');
  if (fs.existsSync(managed)) return managed;

  return 'chiib-ctl';
}

function workspaceRoot(): string {
  return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath ?? process.cwd();
}

function isChiibWorkspace(): boolean {
  const folders = vscode.workspace.workspaceFolders;
  if (!folders || folders.length === 0) return false;
  for (const f of folders) {
    const root = f.uri.fsPath;
    if (fs.existsSync(path.join(root, 'chiib.json'))) return true;
    if (fs.existsSync(path.join(root, 'ui', 'declare.odin'))) return true;
    const olsPath = path.join(root, 'ols.json');
    if (fs.existsSync(olsPath)) {
      try {
        const text = fs.readFileSync(olsPath, 'utf8');
        if (text.includes('"chiib"')) return true;
      } catch {
        // ignore unreadable ols.json
      }
    }
  }
  return false;
}

function execCtl(args: string[]): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((resolve) => {
    cp.execFile(ctlPath(), args, { cwd: workspaceRoot(), env: toolsEnv() }, (err, stdout, stderr) => {
      const code = err && typeof (err as cp.ExecFileException).code === 'number'
        ? ((err as cp.ExecFileException).code as number)
        : err ? 1 : 0;
      resolve({ code, stdout: stdout.trim(), stderr: stderr.trim() });
    });
  });
}

function majorMinor(ver: string): string {
  const parts = ver.replace(/^v/, '').split('.');
  return parts.length >= 2 ? `${parts[0]}.${parts[1]}` : ver;
}

function downloadToolsVersion(ver: string): void {
  const dir = versionBinDir(ver);
  if (!dir) return;
  fs.mkdirSync(dir, { recursive: true });
  const tag = ver.startsWith('v') ? ver : `v${ver}`;
  const url = `https://github.com/goddrinksjava/chiib/releases/download/${tag}/chiib-tools-linux-x86_64.tar.gz`;
  const term = vscode.window.createTerminal({ name: `chiib: Install ${tag}`, cwd: dir });
  term.show(true);
  term.sendText(`curl -fsSL ${url} | tar -xz`);
}

async function checkToolsInstalled(): Promise<void> {
  const pinned = readProjectVersion();
  const desired = pinned ?? extensionVersion;
  const res = await execCtl(['--version', '--json']);

  if (res.code === 0) {
    try {
      const info = JSON.parse(res.stdout) as { version?: string };
      if (info.version && majorMinor(info.version) !== majorMinor(desired)) {
        const msg = pinned
          ? `chiib.json pins chiib ${pinned}, but active chiib-ctl is ${info.version}.`
          : `chiib-ctl ${info.version} differs from extension version ${extensionVersion}.`;
        const choice = await vscode.window.showWarningMessage(
          msg,
          `Download v${desired}`,
          'Configure Path',
        );
        if (choice === `Download v${desired}`) {
          downloadToolsVersion(desired);
        } else if (choice === 'Configure Path') {
          void vscode.commands.executeCommand('workbench.action.openSettings', 'chiib.toolsDir');
        }
      }
    } catch {
      // ignore non-JSON output from older binaries
    }
    return;
  }

  const root = workspaceRoot();
  const hasInstallScript = fs.existsSync(path.join(root, 'scripts', 'install-tools.sh'));
  const dlLabel = `Download v${desired}`;
  const actions = hasInstallScript
    ? ['Build Locally', dlLabel, 'Configure Path']
    : [dlLabel, 'Open Releases', 'Configure Path'];

  const choice = await vscode.window.showInformationMessage(
    `chiib-ctl was not found. Install chiib developer tools (${desired})?`,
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
    void vscode.commands.executeCommand('workbench.action.openSettings', 'chiib.toolsDir');
  }
}

function resolveAppDir(): string | undefined {
  const configured = vscode.workspace.getConfiguration('chiib').get<string>('appDir', '').trim();
  if (configured.length > 0) {
    return configured;
  }
  const root = workspaceRoot();
  const manifestPath = path.join(root, 'chiib.json');
  if (fs.existsSync(manifestPath)) {
    try {
      const m = JSON.parse(fs.readFileSync(manifestPath, 'utf8')) as { entry?: string };
      return m.entry && m.entry.length > 0 ? m.entry : 'src';
    } catch {
      // fall through to editor-based discovery
    }
  }
  const active = vscode.window.activeTextEditor?.document.uri.fsPath;
  if (active) {
    let dir = path.dirname(active);
    for (let i = 0; i < 6; i++) {
      if (fs.existsSync(path.join(dir, 'main.odin'))) {
        return path.relative(root, dir) || '.';
      }
      const parent = path.dirname(dir);
      if (parent === dir || !dir.startsWith(root)) break;
      dir = parent;
    }
  }
  return undefined;
}

function updateTargetStatus(): void {
  const icon = selectedTarget.id === 'desktop' ? '$(vm)' : '$(device-mobile)';
  targetStatus.text = `${icon} ${selectedTarget.name} (${selectedTarget.id})`;
  targetStatus.tooltip = 'Click to switch chiib deployment target (Desktop / Android)';
}

async function cmdSelectTarget(): Promise<void> {
  const res = await execCtl(['devices', '--json']);
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib-ctl devices failed: ${res.stderr || res.stdout}`);
    return;
  }
  let targets: ChiibTarget[] = [];
  try {
    targets = JSON.parse(res.stdout) as ChiibTarget[];
  } catch {
    vscode.window.showErrorMessage('chiib-ctl devices returned invalid JSON.');
    return;
  }
  const picked = await vscode.window.showQuickPick(
    targets.map((t) => ({
      label: `${t.id === 'desktop' ? '$(vm)' : '$(device-mobile)'} ${t.name}`,
      description: `${t.id}  [${t.state}${t.abi ? ', ' + t.abi : ''}]`,
      target: t,
    })),
    { placeHolder: 'Select chiib target device' },
  );
  if (picked) {
    selectedTarget = picked.target;
    updateTargetStatus();
  }
}

async function cmdNewProject(): Promise<void> {
  const lang = await vscode.window.showQuickPick(
    [
      { label: 'odin', description: 'Pure Odin app' },
      { label: 'luau', description: 'Luau-first app (thin Odin host + live-reloading scripts/app.luau)' },
      { label: 'hybrid', description: 'Mixed Odin + Luau app (Odin host UI + embedded Luau applet)' },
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

  const name = await vscode.window.showInputBox({
    prompt: 'Project name',
    value: 'my_chiib_app',
  });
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
    () => execCtl(['new', targetDir, '--lang', lang.label, '--platform', platform.label, '--name', name]),
  );
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib-ctl new failed: ${res.stderr || res.stdout}`);
    return;
  }
  await vscode.commands.executeCommand('vscode.openFolder', vscode.Uri.file(targetDir), false);
}

function getOrCreateRunTerminal(): vscode.Terminal {
  if (!runTerminal || runTerminal.exitStatus !== undefined) {
    runTerminal = vscode.window.createTerminal({
      name: 'chiib: Run',
      cwd: workspaceRoot(),
      env: toolsEnv() as { [key: string]: string },
    });
  }
  return runTerminal;
}

async function cmdBuildApk(): Promise<void> {
  const term = getOrCreateRunTerminal();
  term.show(true);
  term.sendText(`${ctlPath()} build-apk`);
}

async function cmdRun(): Promise<void> {
  let appDir = resolveAppDir();
  if (!appDir) {
    appDir = await vscode.window.showInputBox({
      prompt: 'Enter chiib app directory to run',
      value: 'examples/mobile_demo',
    });
  }
  if (!appDir) return;

  const backend = vscode.workspace.getConfiguration('chiib').get<string>('backend', 'auto');
  const args = ['run', appDir, '--target', selectedTarget.id, '--inspect'];
  if (selectedTarget.id === 'desktop' && backend && backend !== 'auto') {
    args.push('--backend', backend);
  }
  if (selectedTarget.id !== 'desktop' && selectedTarget.abi) {
    args.push('--abi', selectedTarget.abi);
  }

  const term = getOrCreateRunTerminal();
  term.show(true);
  term.sendText(`${ctlPath()} ${args.map((a) => (a.includes(' ') ? `"${a}"` : a)).join(' ')}`);
}

async function cmdReload(): Promise<void> {
  const editor = vscode.window.activeTextEditor;
  if (editor?.document.fileName.endsWith('.luau')) {
    await cmdPushLuau();
    return;
  }
  const res = await execCtl(['reload']);
  if (res.code === 0) {
    vscode.window.setStatusBarMessage('$(check) chiib: Hot reloaded', 2500);
  } else {
    vscode.window.showErrorMessage(`chiib reload failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdPushLuau(filePath?: string): Promise<void> {
  const targetFile = filePath ?? vscode.window.activeTextEditor?.document.uri.fsPath;
  if (!targetFile || !targetFile.endsWith('.luau')) {
    vscode.window.showWarningMessage('Open a .luau file to push.');
    return;
  }
  const res = await execCtl(['push', targetFile]);
  if (res.code === 0) {
    vscode.window.setStatusBarMessage(`$(cloud-upload) chiib: Pushed ${path.basename(targetFile)}`, 2500);
  } else {
    vscode.window.showErrorMessage(`chiib push failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdOpenInspector(): Promise<void> {
  const appDir = resolveAppDir();
  const args = ['inspect'];
  if (appDir) args.push('--app', appDir);
  const res = await execCtl(args);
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
    workspace: workspaceRoot(),
  });
}

async function cmdDebugOdin(): Promise<void> {
  const appDir = resolveAppDir();
  const args = ['debug', '--json', '--target', selectedTarget.id];
  if (appDir) args.push(appDir);
  if (selectedTarget.id !== 'desktop' && selectedTarget.abi) {
    args.push('--abi', selectedTarget.abi);
  }
  const res = await vscode.window.withProgress(
    { location: vscode.ProgressLocation.Notification, title: `Preparing Odin debug (${selectedTarget.id})...` },
    () => execCtl(args),
  );
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib-ctl debug failed: ${res.stderr || res.stdout}`);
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
        cwd: workspaceRoot(),
      });
    } else {
      const term = vscode.window.createTerminal({ name: 'chiib: LLDB', cwd: workspaceRoot() });
      term.show(true);
      term.sendText(`lldb "${info.program}"`);
    }
  } else if (info.mode === 'android' && info.connect) {
    if (hasCodeLldb) {
      await vscode.debug.startDebugging(folder, {
        type: 'lldb',
        request: 'attach',
        name: `chiib Odin (${selectedTarget.id})`,
        initCommands: [`platform select remote-android`, `platform connect ${info.connect}`],
      });
    } else {
      vscode.window.showInformationMessage(`Android lldb-server ready at ${info.connect} (install CodeLLDB or attach with lldb).`);
    }
  }
}

function resolvedAndroidSdk(): string {
  const cfg = vscode.workspace.getConfiguration('chiib').get<string>('androidSdkPath', '').trim();
  if (cfg.length > 0) return cfg;
  return process.env.ANDROID_HOME || process.env.ANDROID_SDK_ROOT || path.join(os.homedir(), 'Android', 'Sdk');
}

function findAdbBinary(): string {
  const cand = path.join(resolvedAndroidSdk(), 'platform-tools', 'adb');
  return fs.existsSync(cand) ? cand : 'adb';
}

function findEmulatorBinary(): string {
  const cand = path.join(resolvedAndroidSdk(), 'emulator', 'emulator');
  return fs.existsSync(cand) ? cand : 'emulator';
}

async function cmdPairAndroidWifi(): Promise<void> {
  const adb = findAdbBinary();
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

  const pairRes = await new Promise<{ ok: boolean; msg: string }>((resolve) => {
    cp.execFile(adb, ['pair', pairAddr.trim(), code.trim()], (err, stdout, stderr) => {
      resolve({ ok: !err, msg: (stdout || stderr || String(err)).trim() });
    });
  });
  if (!pairRes.ok) {
    vscode.window.showErrorMessage(`adb pair failed: ${pairRes.msg}`);
    return;
  }
  vscode.window.showInformationMessage(`Paired: ${pairRes.msg}`);
  await cmdConnectAndroidWifi();
}

async function cmdConnectAndroidWifi(): Promise<void> {
  const adb = findAdbBinary();
  const connAddr = await vscode.window.showInputBox({
    prompt: 'Wireless Debugging IP:Port (shown on main Wireless debugging screen)',
    placeHolder: '192.168.1.42:41234',
  });
  if (!connAddr) return;

  const res = await new Promise<{ ok: boolean; msg: string }>((resolve) => {
    cp.execFile(adb, ['connect', connAddr.trim()], (err, stdout, stderr) => {
      resolve({ ok: !err, msg: (stdout || stderr || String(err)).trim() });
    });
  });
  if (!res.ok || res.msg.toLowerCase().includes('failed') || res.msg.toLowerCase().includes('unable')) {
    vscode.window.showErrorMessage(`adb connect failed: ${res.msg}`);
    return;
  }
  vscode.window.showInformationMessage(`ADB connected: ${res.msg}`);
  await cmdSelectTarget();
}

async function cmdLaunchEmulator(): Promise<void> {
  const emu = findEmulatorBinary();
  const avds = await new Promise<string[]>((resolve) => {
    cp.execFile(emu, ['-list-avds'], (err, stdout) => {
      if (err) return resolve([]);
      resolve(stdout.split(/\r?\n/).map((s) => s.trim()).filter(Boolean));
    });
  });
  if (avds.length === 0) {
    vscode.window.showWarningMessage('No Android AVDs found (create one in Android Studio Device Manager).');
    return;
  }
  const picked = await vscode.window.showQuickPick(avds, { placeHolder: 'Select Android Emulator (AVD) to launch' });
  if (!picked) return;
  const child = cp.spawn(emu, ['-avd', picked], { detached: true, stdio: 'ignore' });
  child.unref();
  vscode.window.showInformationMessage(`Launching emulator "${picked}"...`);
}

async function cmdForwardAndroid(): Promise<void> {
  if (selectedTarget.id === 'desktop') {
    vscode.window.showWarningMessage('Select an Android device from the status bar first.');
    return;
  }
  const res = await execCtl(['forward', '--target', selectedTarget.id]);
  if (res.code === 0) {
    vscode.window.setStatusBarMessage(`$(plug) ${res.stdout}`, 3500);
  } else {
    vscode.window.showErrorMessage(`chiib-ctl forward failed: ${res.stderr || res.stdout}`);
  }
}

async function cmdDoctor(): Promise<void> {
  const out = vscode.window.createOutputChannel('chiib Doctor');
  out.clear();
  out.show(true);
  const res = await execCtl(['doctor']);
  out.appendLine(res.stdout || res.stderr || 'No output from chiib-ctl doctor');
}

let extensionRoot = '';

function findChiibLuauDefs(): string | undefined {
  const root = workspaceRoot();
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
  const defs = findChiibLuauDefs();
  if (!defs) {
    vscode.window.showWarningMessage('Could not locate luau/chiib.d.luau (check ols.json chiib collection or CHIIB_ROOT).');
    return;
  }
  const cfg = vscode.workspace.getConfiguration('luau-lsp');
  const current = cfg.get<string[]>('types.definitionFiles', []);
  if (!current.includes(defs)) {
    await cfg.update('types.definitionFiles', [...current, defs], vscode.ConfigurationTarget.Workspace);
    await cfg.update('platform.type', 'standard', vscode.ConfigurationTarget.Workspace);
    vscode.window.showInformationMessage(`Configured luau-lsp with ${defs}.`);
  } else {
    vscode.window.showInformationMessage('luau/chiib.d.luau is already configured for luau-lsp.');
  }
}

export function activate(context: vscode.ExtensionContext): void {
  extensionRoot = context.extensionPath;
  globalVersionsRoot = path.join(context.globalStorageUri.fsPath, 'versions');
  const pkgVer = (context.extension.packageJSON as { version?: string })?.version;
  if (pkgVer) extensionVersion = pkgVer;
  const isProject = isChiibWorkspace();
  void vscode.commands.executeCommand('setContext', 'chiib.isProject', isProject);

  context.subscriptions.push(
    vscode.commands.registerCommand('chiib.newProject', cmdNewProject),
    vscode.commands.registerCommand('chiib.run', cmdRun),
    vscode.commands.registerCommand('chiib.debugLuau', cmdDebugLuau),
    vscode.commands.registerCommand('chiib.debugOdin', cmdDebugOdin),
    vscode.commands.registerCommand('chiib.forwardAndroid', cmdForwardAndroid),
    vscode.commands.registerCommand('chiib.pairAndroidWifi', cmdPairAndroidWifi),
    vscode.commands.registerCommand('chiib.connectAndroidWifi', cmdConnectAndroidWifi),
    vscode.commands.registerCommand('chiib.launchEmulator', cmdLaunchEmulator),
    vscode.commands.registerCommand('chiib.buildApk', cmdBuildApk),
    vscode.commands.registerCommand('chiib.reload', cmdReload),
    vscode.commands.registerCommand('chiib.pushLuau', () => cmdPushLuau()),
    vscode.commands.registerCommand('chiib.selectTarget', cmdSelectTarget),
    vscode.commands.registerCommand('chiib.openInspector', cmdOpenInspector),
    vscode.commands.registerCommand('chiib.doctor', cmdDoctor),
    vscode.commands.registerCommand('chiib.configureLuauLsp', cmdConfigureLuauLsp),
    vscode.debug.registerDebugAdapterDescriptorFactory('chiib-luau', {
      createDebugAdapterDescriptor: () =>
        new vscode.DebugAdapterExecutable(ctlPath(), ['dap'], {
          cwd: workspaceRoot(),
          env: toolsEnv() as { [key: string]: string },
        }),
    }),
  );

  if (!isProject) {
    return;
  }

  void checkToolsInstalled();

  targetStatus = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 100);
  targetStatus.command = 'chiib.selectTarget';
  updateTargetStatus();
  targetStatus.show();

  const runBtn = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 99);
  runBtn.text = '$(play) chiib';
  runBtn.tooltip = 'Run chiib app on selected target';
  runBtn.command = 'chiib.run';
  runBtn.show();

  const dbgBtn = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 98.5);
  dbgBtn.text = '$(debug-alt)';
  dbgBtn.tooltip = 'Attach chiib Luau Remote Debugger';
  dbgBtn.command = 'chiib.debugLuau';
  dbgBtn.show();

  const reloadBtn = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 98);
  reloadBtn.text = '$(debug-restart)';
  reloadBtn.tooltip = 'Hot Reload (Odin) / Push (Luau)';
  reloadBtn.command = 'chiib.reload';
  reloadBtn.show();

  const inspBtn = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 97);
  inspBtn.text = '$(inspect)';
  inspBtn.tooltip = 'Open native chiib DevTools Companion';
  inspBtn.command = 'chiib.openInspector';
  inspBtn.show();

  context.subscriptions.push(
    targetStatus,
    runBtn,
    dbgBtn,
    reloadBtn,
    inspBtn,
    vscode.workspace.onDidSaveTextDocument((doc) => {
      if (
        doc.fileName.endsWith('.luau') &&
        vscode.workspace.getConfiguration('chiib').get<boolean>('autoPushLuauOnSave', false)
      ) {
        void cmdPushLuau(doc.uri.fsPath);
      }
    }),
  );
}

export function deactivate(): void {
  // Terminals and status bar items are cleaned up via context.subscriptions.
}
