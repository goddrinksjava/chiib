import * as vscode from 'vscode';
import { projectLang, projectRoot, resolveBin, toolsEnv } from './cli';

export function registerDebugSupport(
  context: vscode.ExtensionContext,
  getSelectedTargetId: () => string,
): void {
  const provider: vscode.DebugConfigurationProvider = {
    provideDebugConfigurations(): vscode.ProviderResult<vscode.DebugConfiguration[]> {
      const lang = projectLang();
      if (lang === 'luau') {
        return [
          {
            type: 'chiib-luau',
            request: 'attach',
            name: 'chiib: Attach Luau Debugger',
            target: getSelectedTargetId(),
            workspace: '${workspaceFolder}',
          },
        ];
      }
      return [
        {
          type: 'chiib-luau',
          request: 'attach',
          name: 'chiib: Attach Luau Debugger',
          target: 'desktop',
        },
      ];
    },

    resolveDebugConfiguration(
      _folder: vscode.WorkspaceFolder | undefined,
      config: vscode.DebugConfiguration,
    ): vscode.ProviderResult<vscode.DebugConfiguration> {
      // Zero-config F5: if user hits F5 with no launch.json, auto-fill Luau attach.
      if (!config.type && !config.request && !config.name) {
        return {
          type: 'chiib-luau',
          request: 'attach',
          name: `chiib Luau (${getSelectedTargetId()})`,
          target: getSelectedTargetId(),
          workspace: projectRoot(),
        };
      }
      if (config.type === 'chiib-luau') {
        if (!config.target) config.target = getSelectedTargetId();
        if (!config.workspace) config.workspace = projectRoot();
      }
      return config;
    },
  };

  context.subscriptions.push(
    vscode.debug.registerDebugConfigurationProvider('chiib-luau', provider),
    vscode.debug.registerDebugAdapterDescriptorFactory('chiib-luau', {
      createDebugAdapterDescriptor: () =>
        new vscode.DebugAdapterExecutable(resolveBin('chiib-dap'), [], {
          cwd: projectRoot(),
          env: toolsEnv(),
        }),
    }),
  );
}
