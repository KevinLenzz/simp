import * as fs from 'node:fs';
import * as path from 'node:path';
import { createHash } from 'node:crypto';
import * as vscode from 'vscode';
import {
  Executable,
  LanguageClient,
  LanguageClientOptions,
  State,
  TransportKind,
  Diagnostic as ProtocolDiagnostic,
} from 'vscode-languageclient/node';

let client: LanguageClient | undefined;
let outputChannel: vscode.OutputChannel;
let statusBar: vscode.StatusBarItem;
let lifecycle: Promise<void> = Promise.resolve();
let watcher: vscode.FileSystemWatcher;
let storage: vscode.Memento;
let closed: vscode.DiagnosticCollection;
let generation = 0;
let pending: NodeJS.Timeout | undefined;

function scheduleScan(): void {
  const revision = ++generation;
  clearTimeout(pending);
  pending = setTimeout(() => {
    const owner = client;
    if (owner) void scanProjects(owner, revision).catch(error => {
      outputChannel.appendLine(`Workspace diagnostics: ${String(error)}`);
    });
  }, 500);
}

// Keep background work to one outstanding request so edits can interleave.
async function scanProjects(owner: LanguageClient, revision: number): Promise<number | undefined> {
  let hits = 0;
  const exclude = '**/{.git,.simp,node_modules,target,vendor,packages}/**';
  const manifests = await vscode.workspace.findFiles('**/simp.toml', exclude);
  const files = await vscode.workspace.findFiles('**/*.simp', exclude);
  const active = () => owner === client && revision === generation;
  const isOpen = (uri: vscode.Uri) =>
    vscode.workspace.textDocuments.some(d => d.uri.toString() === uri.toString());
  const roots = manifests.map(m => path.dirname(m.fsPath) + path.sep)
    .sort((a, b) => b.length - a.length);
  const cacheKey = 'simp.workspaceDiagnostics.v13';
  type Cache = Record<string, { stamp: string; items: ProtocolDiagnostic[] }>;
  const saved = storage.get<Cache>(cacheKey, {});
  const updated: Cache = {};
  const dirty = vscode.workspace.textDocuments.some(d => d.isDirty && d.languageId === 'simp');
  if (!active()) return;
  closed.clear();
  for (const root of roots) {
    const project = files.filter(f => roots.find(r => f.fsPath.startsWith(r)) === root);
    const hash = createHash('sha256');
    for (const file of [vscode.Uri.file(root + 'simp.toml'), ...project]) {
      if (!active()) return;
      const bytes = await vscode.workspace.fs.readFile(file);
      hash.update(JSON.stringify([file.fsPath, bytes.length])).update(bytes);
    }
    const stamp = hash.digest('hex');
    for (const file of project) {
      if (!active()) return;
      if (isOpen(file)) continue;
      const uri = file.toString();
      let items: ProtocolDiagnostic[] | null;
      try {
        if (!dirty && saved[uri]?.stamp === stamp) {
          hits++;
          items = saved[uri].items;
        } else {
          items = await owner.sendRequest<ProtocolDiagnostic[] | null>('simp/checkFile', { uri });
        }
      } catch (error) {
        if (!active()) return;
        outputChannel.appendLine(`Cannot check ${uri}: ${String(error)}`);
        continue;
      }
      if (!items || isOpen(file) || !active()) continue;
      const converted = await owner.protocol2CodeConverter.asDiagnostics(items);
      if (!active()) return;
      if (!isOpen(file)) closed.set(file, converted);
      if (!dirty) updated[uri] = { stamp, items };
    }
  }
  if (active() && !dirty) await storage.update(cacheKey, updated);
  return hits;
}

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  storage = context.workspaceState;
  closed = vscode.languages.createDiagnosticCollection('simp-workspace');
  outputChannel = vscode.window.createOutputChannel('Simp Language Server');
  statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 0);
  statusBar.command = 'simp.showServerLog';
  watcher = vscode.workspace.createFileSystemWatcher('**/{*.simp,simp.toml}');
  context.subscriptions.push(outputChannel, statusBar, watcher, closed,
    watcher.onDidCreate(scheduleScan), watcher.onDidChange(scheduleScan),
    watcher.onDidDelete(scheduleScan), vscode.workspace.onDidChangeWorkspaceFolders(scheduleScan),
    vscode.workspace.onDidOpenTextDocument(d => closed.delete(d.uri)),
    vscode.workspace.onDidCloseTextDocument(d => {
      if (d.languageId === 'simp') scheduleScan();
    }),
    vscode.workspace.onDidChangeTextDocument(e => {
      if (e.document.languageId === 'simp') scheduleScan();
    }));

  context.subscriptions.push(
    vscode.commands.registerCommand('simp.checkWorkspace', async () => {
      clearTimeout(pending);
      if (client) return scanProjects(client, ++generation);
    }),
    vscode.commands.registerCommand('simp.restartServer', async () => {
      await restartClient();
    }),
    vscode.commands.registerCommand('simp.showServerLog', () => {
      outputChannel.show(true);
    }),
    vscode.workspace.onDidChangeConfiguration(async (event) => {
      if (event.affectsConfiguration('simp.executablePath')) {
        await restartClient();
      }
    }),
  );

  await restartClient();
}

async function doStartClient(): Promise<void> {
  const config = vscode.workspace.getConfiguration('simp', vscode.workspace.workspaceFolders?.[0]?.uri ?? null);
  const configured = config.get<string>('executablePath', 'simp');
  const executable = resolveServerPath(configured);
  const serverOptions: Executable = {
    command: executable,
    // LanguageClient appends --stdio for this transport.
    args: ['serve'],
    transport: TransportKind.stdio,
    options: {
      cwd: workspaceDirectory(),
      env: { ...process.env },
    },
  };
  const clientOptions: LanguageClientOptions = {
    documentSelector: [
      { scheme: 'file', language: 'simp' },
      { scheme: 'untitled', language: 'simp' },
      { scheme: 'vscode-notebook-cell', language: 'simp' },
    ],
    outputChannel,
    traceOutputChannel: outputChannel,
    synchronize: {
      fileEvents: watcher,
      configurationSection: 'simp',
    },
  };
  const next = new LanguageClient(
    'simp',
    'Simp Language Server',
    serverOptions,
    clientOptions,
  );
  next.onDidChangeState(({ newState }) => {
    if (client !== next) return;
    const running = newState === State.Running;
    statusBar.text = running ? '$(check) Simp' : '$(debug-disconnect) Simp';
    statusBar.tooltip = running ? executable : 'Simp 语言服务器未连接，点击查看日志';
  });
  try {
    await next.start();
    client = next;
    scheduleScan();
    statusBar.text = '$(check) Simp';
    statusBar.tooltip = 'Simp language server is running';
    statusBar.show();
    outputChannel.appendLine(`simp language server started: ${executable} serve`);
  } catch (error) {
    await next.dispose().catch(reason => outputChannel.appendLine(`Cleanup: ${String(reason)}`));
    statusBar.text = '$(error) Simp';
    statusBar.tooltip = 'Simp language server failed to start';
    statusBar.show();
    outputChannel.appendLine(`Failed to start \`${executable} serve\`: ${String(error)}`);
    void vscode.window.showErrorMessage(
      'Simp 启动失败。请检查 LuaJIT 和 simp.executablePath（需支持 serve --stdio）。',
      'Open Settings',
      'Show Log',
    ).then(action => {
      if (action === 'Open Settings') {
        void vscode.commands.executeCommand('workbench.action.openSettings', 'simp.executablePath');
      } else if (action === 'Show Log') {
        outputChannel.show(true);
      }
    });
  }
}

async function stopClient(): Promise<void> {
  ++generation;
  clearTimeout(pending);
  closed.clear();
  const current = client;
  client = undefined;
  if (!current) {
    return;
  }
  try {
    await current.dispose();
  } catch (error) {
    outputChannel.appendLine(`Error while stopping simp language server: ${String(error)}`);
  }
}

function restartClient(): Promise<void> {
  // Serialize config changes and manual restarts so only one server owns diagnostics.
  lifecycle = lifecycle.then(stopClient, stopClient).then(doStartClient);
  return lifecycle;
}

function workspaceDirectory(): string | undefined {
  return vscode.workspace.workspaceFolders?.[0]?.uri.fsPath;
}

function resolveServerPath(configured: string): string {
  const value = (configured || 'simp').trim() || 'simp';
  if (path.isAbsolute(value)) {
    return value;
  }
  if (value.includes('/') || value.includes('\\')) {
    for (const folder of vscode.workspace.workspaceFolders ?? []) {
      const candidate = path.resolve(folder.uri.fsPath, value);
      if (fs.existsSync(candidate)) {
        return candidate;
      }
    }
    return value;
  }
  // A bare command name is resolved through PATH by the language client.
  return value;
}

export async function deactivate(): Promise<void> {
  await lifecycle.then(stopClient, stopClient);
}
