import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';
import {
  ChiibSession,
  ChiibTarget,
  cliState,
  execChiib,
  execRpc,
  logLine,
  projectHasAndroid,
  projectLang,
  projectRoot,
  quoteArg,
  readProjectVersion,
  resolveAppDir,
  resolveBin,
  toolsEnv,
  versionBinDir,
  workspaceFolderRoot,
} from './cli';
import { registerDebugSupport } from './debug';
import { ChiibDiagnostics } from './diagnostics';
import { renderQrSvg } from './qr';
import { ProjectActionsProvider, SessionsTreeProvider, TargetsTreeProvider } from './sidebar';

let selectedTarget: ChiibTarget = {
  id: 'desktop',
  kind: 'Desktop',
  name: 'Desktop',
  state: 'ready',
};
let cachedTargets: ChiibTarget[] = [];
let cachedSessions: ChiibSession[] = [];
let targetStatus: vscode.StatusBarItem;
let runStatus: vscode.StatusBarItem;
let reloadStatus: vscode.StatusBarItem;
let inspStatus: vscode.StatusBarItem;
let activeRunExecution: vscode.TaskExecution | undefined;
let refreshTimer: NodeJS.Timeout | undefined;
let pushTimer: NodeJS.Timeout | undefined;
const pendingPushFiles = new Set<string>();
let projectUiReady = false;
let projectUiVisible = false;
let toolsChecked = false;
let projectScanSeq = 0;

let currentContext: vscode.ExtensionContext;
let diagnostics: ChiibDiagnostics;
let targetsTree: TargetsTreeProvider;
let actionsTree: ProjectActionsProvider;
let sessionsTree: SessionsTreeProvider;

function refreshAllViews(): void {
  targetsTree?.refresh();
  actionsTree?.refresh();
  sessionsTree?.refresh();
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
  const desired = pinned ?? cliState.extensionVersion;
  const res = await execChiib(['--version', '--json'], { quiet: true });

  if (res.code === 0) {
    try {
      const info = JSON.parse(res.stdout) as { version?: string };
      if (info.version && desired && majorMinor(info.version) !== majorMinor(desired)) {
        const msg = pinned
          ? `chiib.json pins chiib ${pinned}, but active chiib is ${info.version}.`
          : `chiib ${info.version} differs from extension version ${cliState.extensionVersion}.`;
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
  targetsTree?.refresh();
}

function updateRunStatus(): void {
  if (runStatus) {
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
  actionsTree?.refresh();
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
  else if (selectedTarget.id !== 'desktop') {
    selectedTarget = targets[0] ?? { id: 'desktop', kind: 'Desktop', name: 'Desktop', state: 'ready' };
  }
  updateTargetStatus();
  return true;
}

async function refreshSessions(): Promise<void> {
  const res = await execChiib(['sessions', '--json'], { quiet: true });
  if (res.code !== 0) {
    cachedSessions = [];
    sessionsTree?.refresh();
    return;
  }
  try {
    cachedSessions = (JSON.parse(res.stdout) as ChiibSession[]) ?? [];
  } catch {
    cachedSessions = [];
  }
  sessionsTree?.refresh();
}

function cmdSelectTargetById(targetId: string): void {
  const found = cachedTargets.find((t) => t.id === targetId);
  if (!found) return;
  selectedTarget = found;
  persistTarget(currentContext);
  updateTargetStatus();
  updateRunStatus();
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

async function runTask(
  label: string,
  bin: string,
  args: string[],
  cwd = projectRoot(),
  problemMatchers: string[] = ['$chiib-odin'],
): Promise<vscode.TaskExecution | undefined> {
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
    problemMatchers,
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

async function cmdBenchAndroid(): Promise<void> {
  const mode = await vscode.window.showQuickPick(
    [
      { label: 'Full device benchmark', description: 'APK size, 5x cold start (TTID/TTFD), gfxinfo, meminfo', id: 'full' },
      { label: 'Full + Perfetto trace', description: 'Includes ATrace Perfetto capture to build/chiib.perfetto-trace', id: 'perfetto' },
      { label: 'APK size only', description: 'Offline APK zip breakdown (no device required)', id: 'apk' },
    ],
    { placeHolder: 'Select Android benchmark mode' }
  );
  if (!mode) return;
  const appDir = resolveAppDir();
  const args = ['android', 'bench'];
  if (appDir) args.push(appDir);
  if (mode.id === 'apk') {
    args.push('--apk-only');
  } else {
    if (selectedTarget.id && selectedTarget.id !== 'desktop') {
      args.push('--target', selectedTarget.id);
    }
    if (mode.id === 'perfetto') {
      const root = projectRoot();
      args.push('--perfetto', path.join(root, 'build', 'chiib.perfetto-trace'));
    }
  }
  await runTask('Benchmark Android App', 'chiib', args);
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

  diagnostics.clear();
  const exec = await runTask('Run chiib app', 'chiib', args);
  if (exec) {
    activeRunExecution = exec;
    updateRunStatus();
    setTimeout(() => { void refreshSessions(); }, 1500);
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
  void refreshSessions();
}

async function cmdReload(): Promise<void> {
  const lang = projectLang();
  const args = ['reload'];
  const active = vscode.window.activeTextEditor?.document.uri.fsPath;
  if (lang === 'luau' && active && active.endsWith('.luau')) args.push(active);
  const res = await execChiib(args);
  if (res.code === 0) {
    diagnostics.clear();
    const label = lang === 'luau' ? 'Luau script reloaded' : 'Hot reloaded';
    vscode.window.setStatusBarMessage(`$(check) chiib: ${label}`, 2500);
  } else {
    const combined = [res.stderr, res.stdout].filter(Boolean).join('\n');
    diagnostics.reportFromOutput(combined, active);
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
    diagnostics.clear();
    const label = useManifestEntry ? 'Luau entry' : path.basename(targetFile as string);
    vscode.window.setStatusBarMessage(`$(cloud-upload) chiib: Pushed ${label}`, 2500);
  } else {
    const combined = [res.stderr, res.stdout].filter(Boolean).join('\n');
    diagnostics.reportFromOutput(combined, targetFile);
    if (silent) {
      logLine(`chiib push on save failed for ${targetFile ?? 'luau_entry'}: ${res.stderr || res.stdout}`);
    } else {
      vscode.window.showErrorMessage(`chiib push failed: ${res.stderr || res.stdout}`);
    }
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
    // fall through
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
  cliState.output?.clear();
  cliState.output?.show(true);
  const res = await execChiib(['doctor']);
  logLine(res.stdout || res.stderr || 'No output from chiib doctor');
}

function findChiibLuauDefs(): string | undefined {
  const root = projectRoot();
  const projDefs = path.join(root, '.chiib', 'chiib.d.luau');
  if (fs.existsSync(projDefs)) return '.chiib/chiib.d.luau';
  const localDefs = path.join(root, 'luau', 'chiib.d.luau');
  if (fs.existsSync(localDefs)) return 'luau/chiib.d.luau';
  if (cliState.extensionRoot) {
    const bundled = path.join(cliState.extensionRoot, 'chiib.d.luau');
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
    void refreshSessions();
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
  cliState.manifestRoots = roots;
  const isProject = roots.length > 0;
  const lang = isProject ? projectLang() : undefined;
  await vscode.commands.executeCommand('setContext', 'chiib.isProject', isProject);
  await vscode.commands.executeCommand('setContext', 'chiib.isLuauProject', lang === 'luau');
  await vscode.commands.executeCommand('setContext', 'chiib.isOdinProject', lang === 'odin');
  await vscode.commands.executeCommand('setContext', 'chiib.hasAndroid', isProject && projectHasAndroid());
  if (!isProject) {
    await vscode.commands.executeCommand('setContext', 'chiib.hasAndroidDevice', false);
    teardownProjectUi();
    refreshAllViews();
    return;
  }
  setupProjectUi();
  updateReloadStatus();
  startRefreshTimer();
  if (!toolsChecked) {
    toolsChecked = true;
    void checkToolsInstalled();
  }
  await Promise.all([refreshTargets(), refreshSessions()]);
  refreshAllViews();
}

export function activate(context: vscode.ExtensionContext): void {
  currentContext = context;
  cliState.extensionRoot = context.extensionPath;
  cliState.globalVersionsRoot = path.join(context.globalStorageUri.fsPath, 'versions');
  const pkgVer = (context.extension.packageJSON as { version?: string })?.version;
  if (pkgVer) cliState.extensionVersion = pkgVer;
  cliState.output = vscode.window.createOutputChannel('chiib');
  diagnostics = new ChiibDiagnostics();
  context.subscriptions.push(cliState.output, diagnostics);

  const saved = context.workspaceState.get<ChiibTarget>('chiib.selectedTarget');
  if (saved && saved.id) selectedTarget = saved;

  targetsTree = new TargetsTreeProvider(() => cachedTargets, () => selectedTarget.id);
  actionsTree = new ProjectActionsProvider(() => activeRunExecution !== undefined);
  sessionsTree = new SessionsTreeProvider(() => cachedSessions);

  registerDebugSupport(context, () => selectedTarget.id);

  const manifestWatcher = vscode.workspace.createFileSystemWatcher('**/chiib.json');
  const onManifestChanged = () => { void refreshProjectState(); };
  manifestWatcher.onDidCreate(onManifestChanged);
  manifestWatcher.onDidChange(onManifestChanged);
  manifestWatcher.onDidDelete(onManifestChanged);

  context.subscriptions.push(
    manifestWatcher,
    vscode.window.registerTreeDataProvider('chiib.targetsView', targetsTree),
    vscode.window.registerTreeDataProvider('chiib.actionsView', actionsTree),
    vscode.window.registerTreeDataProvider('chiib.sessionsView', sessionsTree),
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
    vscode.commands.registerCommand('chiib.benchAndroid', cmdBenchAndroid),
    vscode.commands.registerCommand('chiib.reload', cmdReload),
    vscode.commands.registerCommand('chiib.pushLuau', () => cmdPushLuau()),
    vscode.commands.registerCommand('chiib.selectTarget', cmdSelectTarget),
    vscode.commands.registerCommand('chiib.selectTargetById', cmdSelectTargetById),
    vscode.commands.registerCommand('chiib.refreshSidebar', async () => {
      await Promise.all([refreshTargets(true), refreshSessions()]);
      refreshAllViews();
    }),
    vscode.commands.registerCommand('chiib.openInspector', cmdOpenInspector),
    vscode.commands.registerCommand('chiib.pickInApp', cmdPickInApp),
    vscode.commands.registerCommand('chiib.cancelPick', cmdCancelPick),
    vscode.commands.registerCommand('chiib.doctor', cmdDoctor),
    vscode.commands.registerCommand('chiib.configureLuauLsp', cmdConfigureLuauLsp),
    vscode.workspace.onDidSaveTextDocument(schedulePushOnSave),
    vscode.workspace.onDidChangeWorkspaceFolders(() => { void refreshProjectState(); }),
    vscode.window.onDidChangeWindowState((state) => {
      if (state.focused && projectUiVisible) {
        void refreshTargets();
        void refreshSessions();
      }
    }),
    vscode.tasks.onDidEndTaskProcess((e) => {
      if (e.execution === activeRunExecution) {
        activeRunExecution = undefined;
        updateRunStatus();
        void refreshSessions();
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
