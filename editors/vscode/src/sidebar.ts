import * as vscode from 'vscode';
import { ChiibSession, ChiibTarget, projectHasAndroid, projectLang } from './cli';

class SidebarItem extends vscode.TreeItem {
  constructor(
    label: string,
    description: string | undefined,
    icon: string,
    command?: vscode.Command,
    contextValue?: string,
  ) {
    super(label, vscode.TreeItemCollapsibleState.None);
    this.description = description;
    this.iconPath = new vscode.ThemeIcon(icon);
    this.command = command;
    this.contextValue = contextValue;
  }
}

export class TargetsTreeProvider implements vscode.TreeDataProvider<SidebarItem> {
  private readonly emitter = new vscode.EventEmitter<SidebarItem | undefined>();
  readonly onDidChangeTreeData = this.emitter.event;

  constructor(
    private readonly getTargets: () => ChiibTarget[],
    private readonly getSelectedId: () => string,
  ) {}

  refresh(): void {
    this.emitter.fire(undefined);
  }

  getTreeItem(element: SidebarItem): vscode.TreeItem {
    return element;
  }

  getChildren(): SidebarItem[] {
    const targets = this.getTargets();
    const activeId = this.getSelectedId();
    const items: SidebarItem[] = targets.map((t) => {
      const isSelected = t.id === activeId;
      const icon = t.id === 'desktop' ? 'vm' : 'device-mobile';
      const desc = `${t.state}${t.abi ? ' · ' + t.abi : ''}${isSelected ? ' · active' : ''}`;
      return new SidebarItem(
        t.name,
        desc,
        isSelected ? 'check' : icon,
        { command: 'chiib.selectTargetById', title: 'Select Target', arguments: [t.id] },
        t.id === 'desktop' ? 'targetDesktop' : 'targetAndroid',
      );
    });
    if (items.length === 0) {
      items.push(new SidebarItem('Desktop', 'ready', 'vm', { command: 'chiib.selectTarget', title: 'Select Target' }));
    }
    items.push(
      new SidebarItem('Pair Android (QR Code)', 'Wi-Fi', 'qrcode', { command: 'chiib.pairAndroidQr', title: 'Pair QR' }),
      new SidebarItem('Connect Android (Wi-Fi)', 'ADB', 'link', { command: 'chiib.connectAndroidWifi', title: 'Connect Wi-Fi' }),
      new SidebarItem('Launch Android Emulator', 'AVD', 'play-circle', { command: 'chiib.launchEmulator', title: 'Launch Emulator' }),
    );
    return items;
  }
}

export class ProjectActionsProvider implements vscode.TreeDataProvider<SidebarItem> {
  private readonly emitter = new vscode.EventEmitter<SidebarItem | undefined>();
  readonly onDidChangeTreeData = this.emitter.event;

  constructor(private readonly isRunning: () => boolean) {}

  refresh(): void {
    this.emitter.fire(undefined);
  }

  getTreeItem(element: SidebarItem): vscode.TreeItem {
    return element;
  }

  getChildren(): SidebarItem[] {
    const running = this.isRunning();
    const lang = projectLang();
    const items: SidebarItem[] = [
      running
        ? new SidebarItem('Stop App', 'running', 'debug-stop', { command: 'chiib.stop', title: 'Stop' })
        : new SidebarItem('Run App', lang ?? 'chiib', 'play', { command: 'chiib.run', title: 'Run' }),
      new SidebarItem(
        lang === 'luau' ? 'Reload Luau' : 'Hot Reload',
        'Ctrl+Shift+F5',
        'debug-restart',
        { command: 'chiib.reload', title: 'Reload' },
      ),
    ];
    if (lang === 'luau') {
      items.push(new SidebarItem('Push Luau File', 'live push', 'cloud-upload', { command: 'chiib.pushLuau', title: 'Push Luau' }));
    }
    if (projectHasAndroid()) {
      items.push(new SidebarItem('Build Android APK', 'native Odin', 'package', { command: 'chiib.buildApk', title: 'Build APK' }));
      items.push(new SidebarItem('Benchmark Android App', 'size / startup / jank / Perfetto', 'dashboard', { command: 'chiib.benchAndroid', title: 'Benchmark Android App' }));
    }
    items.push(
      new SidebarItem('Open DevTools Companion', 'inspector', 'inspect', { command: 'chiib.openInspector', title: 'Inspector' }),
      new SidebarItem('Pick Element in App', 'inspect', 'location', { command: 'chiib.pickInApp', title: 'Pick' }),
      new SidebarItem(
        lang === 'luau' ? 'Debug Luau (Attach)' : 'Debug Odin (LLDB)',
        'debugger',
        'bug',
        { command: lang === 'luau' ? 'chiib.debugLuau' : 'chiib.debugOdin', title: 'Debug' },
      ),
      new SidebarItem('Configure luau-lsp', 'definitions', 'symbol-interface', { command: 'chiib.configureLuauLsp', title: 'luau-lsp' }),
      new SidebarItem('Run Doctor', 'check toolchain', 'pulse', { command: 'chiib.doctor', title: 'Doctor' }),
    );
    return items;
  }
}

export class SessionsTreeProvider implements vscode.TreeDataProvider<SidebarItem> {
  private readonly emitter = new vscode.EventEmitter<SidebarItem | undefined>();
  readonly onDidChangeTreeData = this.emitter.event;

  constructor(private readonly getSessions: () => ChiibSession[]) {}

  refresh(): void {
    this.emitter.fire(undefined);
  }

  getTreeItem(element: SidebarItem): vscode.TreeItem {
    return element;
  }

  getChildren(): SidebarItem[] {
    const sessions = this.getSessions();
    if (sessions.length === 0) {
      return [new SidebarItem('No live sessions', 'run an app to inspect', 'circle-slash')];
    }
    return sessions.map((s) => {
      const icon = s.kind === 'Hot_Host' ? 'flame' : 'radio-tower';
      const desc = `${s.host}:${s.port} · pid ${s.pid}`;
      return new SidebarItem(
        s.app || s.id,
        desc,
        icon,
        { command: 'chiib.openInspector', title: 'Open DevTools Companion' },
        'liveSession',
      );
    });
  }
}
