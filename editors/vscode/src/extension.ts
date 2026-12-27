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
let globalBinDir = '';

function toolsEnv(): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = { ...process.env };
  const extra: string[] = [];
  const toolsDir = vscode.workspace.getConfiguration('chiib').get<string>('toolsDir', '').trim();
  if (toolsDir.length > 0) extra.push(toolsDir);
  if (globalBinDir.length > 0) extra.push(globalBinDir);
  extra.push(path.join(os.homedir(), '.local', 'bin'));
  env.PATH = [...extra, env.PATH ?? ''].filter(Boolean).join(path.delimiter);
  return env;
}

function ctlPath(): string {
  const cfg = vscode.workspace.getConfiguration('chiib');
  const configured = cfg.get<string>('ctlPath', 'chiib-ctl').trim();
  if (configured.length > 0 && configured !== 'chiib-ctl') {
    return configured;
  }
  const toolsDir = cfg.get<string>('toolsDir', '').trim();
  const candidates = [
    toolsDir ? path.join(toolsDir, 'chiib-ctl') : '',
    path.join(os.homedir(), '.local', 'bin', 'chiib-ctl'),
    globalBinDir ? path.join(globalBinDir, 'chiib-ctl') : '',
  ].filter(Boolean);
  for (const c of candidates) {
    if (fs.existsSync(c)) return c;
  }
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

async function checkToolsInstalled(): Promise<void> {
  const res = await execCtl(['devices', '--json']);
  if (res.code === 0) return;

  const root = workspaceRoot();
  const hasInstallScript = fs.existsSync(path.join(root, 'scripts', 'install-tools.sh'));
  const actions = hasInstallScript
    ? ['Build Locally', 'Open Releases', 'Configure Path']
    : ['Download Latest', 'Open Releases', 'Configure Path'];

  const choice = await vscode.window.showInformationMessage(
    'chiib-ctl was not found on PATH. Install chiib developer tools?',
    ...actions,
  );
  if (choice === 'Build Locally') {
    const term = vscode.window.createTerminal({ name: 'chiib: Install Tools', cwd: root });
    term.show(true);
    term.sendText('sh scripts/install-tools.sh');
  } else if (choice === 'Download Latest') {
    if (globalBinDir) {
      fs.mkdirSync(globalBinDir, { recursive: true });
      const term = vscode.window.createTerminal({ name: 'chiib: Install Tools', cwd: globalBinDir });
      term.show(true);
      term.sendText(
        'curl -fsSL https://github.com/goddrinksjava/chiib/releases/latest/download/chiib-tools-linux-x86_64.tar.gz | tar -xz',
      );
    }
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
  const tmpl = await vscode.window.showQuickPick(
    [
      { label: 'desktop', description: 'Odin desktop app with chiib-hot hot reload' },
      { label: 'mobile', description: 'Odin mobile app (widgets/mobile + storage + remote inspector)' },
      { label: 'hybrid', description: 'Odin + Luau app with live script.reload' },
    ],
    { placeHolder: 'Select chiib project template' },
  );
  if (!tmpl) return;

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
  const res = await execCtl(['new', targetDir, '--template', tmpl.label, '--name', name]);
  if (res.code !== 0) {
    vscode.window.showErrorMessage(`chiib-ctl new failed: ${res.stderr || res.stdout}`);
    return;
  }
  await vscode.commands.executeCommand('vscode.openFolder', vscode.Uri.file(targetDir), false);
}

async function cmdBuildApk(): Promise<void> {
  if (!runTerminal || runTerminal.exitStatus !== undefined) {
    runTerminal = vscode.window.createTerminal({ name: 'chiib: Run', cwd: workspaceRoot() });
  }
  runTerminal.show(true);
  runTerminal.sendText(`${ctlPath()} build-apk`);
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

  if (!runTerminal || runTerminal.exitStatus !== undefined) {
    runTerminal = vscode.window.createTerminal({ name: 'chiib: Run', cwd: workspaceRoot() });
  }
  runTerminal.show(true);
  runTerminal.sendText(`${ctlPath()} ${args.map((a) => (a.includes(' ') ? `"${a}"` : a)).join(' ')}`);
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

async function cmdDoctor(): Promise<void> {
  const out = vscode.window.createOutputChannel('chiib Doctor');
  out.clear();
  out.show(true);
  const res = await execCtl(['doctor']);
  out.appendLine(res.stdout || res.stderr || 'No output from chiib-ctl doctor');
}

async function cmdConfigureLuauLsp(): Promise<void> {
  const defs = path.join(workspaceRoot(), 'luau', 'chiib.d.luau');
  if (!fs.existsSync(defs)) {
    vscode.window.showWarningMessage(`Could not find ${defs}`);
    return;
  }
  const cfg = vscode.workspace.getConfiguration('luau-lsp');
  const current = cfg.get<string[]>('types.definitionFiles', []);
  if (!current.includes(defs)) {
    await cfg.update('types.definitionFiles', [...current, defs], vscode.ConfigurationTarget.Workspace);
    vscode.window.showInformationMessage('Added luau/chiib.d.luau to luau-lsp.types.definitionFiles.');
  } else {
    vscode.window.showInformationMessage('luau/chiib.d.luau is already configured for luau-lsp.');
  }
}

export function activate(context: vscode.ExtensionContext): void {
  globalBinDir = path.join(context.globalStorageUri.fsPath, 'bin');
  const isProject = isChiibWorkspace();
  void vscode.commands.executeCommand('setContext', 'chiib.isProject', isProject);

  context.subscriptions.push(
    vscode.commands.registerCommand('chiib.newProject', cmdNewProject),
    vscode.commands.registerCommand('chiib.run', cmdRun),
    vscode.commands.registerCommand('chiib.buildApk', cmdBuildApk),
    vscode.commands.registerCommand('chiib.reload', cmdReload),
    vscode.commands.registerCommand('chiib.pushLuau', () => cmdPushLuau()),
    vscode.commands.registerCommand('chiib.selectTarget', cmdSelectTarget),
    vscode.commands.registerCommand('chiib.openInspector', cmdOpenInspector),
    vscode.commands.registerCommand('chiib.doctor', cmdDoctor),
    vscode.commands.registerCommand('chiib.configureLuauLsp', cmdConfigureLuauLsp),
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
