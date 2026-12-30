import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';
import { projectRoot } from './cli';

const ODIN_ERR_RE = /^(.+\.odin)\((\d+):(\d+)\)\s+(Error|Warning|Syntax Error):\s*(.+)$/;
const LUAU_ERR_RE = /(?:\[string "([^"]+)"\]|([A-Za-z0-9_./\\-]+\.luau)):(\d+):\s*(.+)$/;

function resolveDiagnosticFile(rawPath: string): vscode.Uri | undefined {
  const cleaned = rawPath.replace(/^=/, '').trim();
  if (!cleaned) return undefined;
  const root = projectRoot();
  const candidates = path.isAbsolute(cleaned)
    ? [cleaned]
    : [
        path.join(root, cleaned),
        path.join(root, 'scripts', cleaned),
      ];
  for (const c of candidates) {
    if (fs.existsSync(c)) return vscode.Uri.file(c);
  }
  return undefined;
}

export class ChiibDiagnostics {
  private readonly collection: vscode.DiagnosticCollection;

  constructor() {
    this.collection = vscode.languages.createDiagnosticCollection('chiib');
  }

  clear(): void {
    this.collection.clear();
  }

  dispose(): void {
    this.collection.dispose();
  }

  /**
   * Parses Odin compiler errors and Luau compile/runtime errors from CLI output
   * and populates VS Code Problems diagnostics.
   */
  reportFromOutput(text: string, fallbackFile?: string): void {
    this.collection.clear();
    if (!text) return;

    const byUri = new Map<string, { uri: vscode.Uri; list: vscode.Diagnostic[] }>();
    const pushDiag = (uri: vscode.Uri, line: number, col: number, sev: vscode.DiagnosticSeverity, msg: string) => {
      const l = Math.max(0, line - 1);
      const c = Math.max(0, col - 1);
      const range = new vscode.Range(l, c, l, c + 120);
      const d = new vscode.Diagnostic(range, msg, sev);
      d.source = 'chiib';
      const key = uri.toString();
      const entry = byUri.get(key) ?? { uri, list: [] };
      entry.list.push(d);
      byUri.set(key, entry);
    };

    for (const rawLine of text.split(/\r?\n/)) {
      const line = rawLine.trim();
      if (!line) continue;

      const om = ODIN_ERR_RE.exec(line);
      if (om) {
        const uri = resolveDiagnosticFile(om[1]);
        if (uri) {
          const sev = om[4] === 'Warning' ? vscode.DiagnosticSeverity.Warning : vscode.DiagnosticSeverity.Error;
          pushDiag(uri, parseInt(om[2], 10), parseInt(om[3], 10), sev, om[5].trim());
        }
        continue;
      }

      const lm = LUAU_ERR_RE.exec(line);
      if (lm) {
        const file = lm[1] ?? lm[2];
        const uri = resolveDiagnosticFile(file) ?? (fallbackFile ? vscode.Uri.file(fallbackFile) : undefined);
        if (uri) {
          pushDiag(uri, parseInt(lm[3], 10), 1, vscode.DiagnosticSeverity.Error, lm[4].trim());
        }
      }
    }

    for (const { uri, list } of byUri.values()) {
      this.collection.set(uri, list);
    }
  }
}
