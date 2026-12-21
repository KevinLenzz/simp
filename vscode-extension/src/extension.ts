import * as fs from 'node:fs';
import * as path from 'node:path';
import { createHash } from 'node:crypto';
import * as vscode from 'vscode';
import {
  type Executable,
  LanguageClient,
  type LanguageClientOptions,
  State,
  TransportKind,
  type Diagnostic as ProtocolDiagnostic,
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

function updateStatus(): void {
  if (client?.state !== State.Running) return;
  const document = vscode.window.activeTextEditor?.document;
  const issues = document ? vscode.languages.getDiagnostics(document.uri)
    .filter(d => d.source === 'simp') : [];
  const errors = issues.filter(d => d.severity === vscode.DiagnosticSeverity.Error).length;
  const warnings = issues.filter(d => d.severity === vscode.DiagnosticSeverity.Warning).length;
  if (errors || warnings) {
    statusBar.text = `Simp $(error) ${errors} $(warning) ${warnings}`;
    statusBar.tooltip = '当前文件的 Simp 诊断，点击打开问题面板';
    statusBar.command = 'workbench.actions.view.problems';
  } else {
    statusBar.text = '$(check) Simp';
    statusBar.tooltip = 'Simp 语言服务器已连接，点击查看日志';
    statusBar.command = 'simp.showServerLog';
  }
}

function scheduleScan(): void {
  const revision = ++generation;
  clearTimeout(pending);
  const settings = vscode.workspace.getConfiguration('simp');
  if (!settings.get('workspaceDiagnostics', true)) {
    closed.clear();
    return;
  }
  pending = setTimeout(() => {
    const owner = client;
    if (owner) void scanProjects(owner, revision).catch(error => {
      outputChannel.appendLine(`Workspace diagnostics: ${String(error)}`);
    });
  }, settings.get<number>('diagnosticDelay', 750));
}

// Keep background work to one outstanding request so edits can interleave.
async function scanProjects(owner: LanguageClient, revision: number): Promise<number | undefined> {
  let hits = 0;
  const exclude = '**/{.git,.simp,node_modules,target,vendor,packages}/**';
  const manifests = await vscode.workspace.findFiles('**/simp.toml', exclude);
  const files = (await vscode.workspace.findFiles('**/*.simp', exclude))
    .sort((left, right) => left.fsPath.localeCompare(right.fsPath));
  const active = () => owner === client && revision === generation;
  const isOpen = (uri: vscode.Uri) =>
    vscode.workspace.textDocuments.some(d => d.uri.toString() === uri.toString());
  const roots = manifests.map(m => path.dirname(m.fsPath) + path.sep)
    .sort((a, b) => b.length - a.length);
  const cacheKey = 'simp.workspaceDiagnostics.v14';
  type Cache = Record<string, { stamp: string; items: ProtocolDiagnostic[] }>;
  const saved = storage.get<Cache>(cacheKey, {});
  const updated: Cache = {};
  const dirtyFiles = new Set(vscode.workspace.textDocuments
    .filter(d => d.isDirty && d.languageId === 'simp').map(d => d.uri.toString()));
  if (!active()) return;
  const retained = new Set<string>();
  for (const root of roots) {
    if (!active()) return;
    const project = files.filter(f => roots.find(r => f.fsPath.startsWith(r)) === root);
    const dirty = project.some(f => dirtyFiles.has(f.toString()));
    const manifest = vscode.Uri.file(root + 'simp.toml');
    const doc = vscode.workspace.textDocuments.find(d => d.uri.toString() === manifest.toString());
    let text: string;
    try {
      text = doc?.getText() ?? Buffer.from(await vscode.workspace.fs.readFile(manifest)).toString('utf8');
    } catch (error) {
      outputChannel.appendLine(`Cannot read ${manifest.fsPath}: ${String(error)}`);
      continue;
    }
    try {
      const issues = await owner.sendRequest<ProtocolDiagnostic[]>('simp/checkManifest', { text });
      const results = await owner.protocol2CodeConverter.asDiagnostics(issues);
      if (!active()) return;
      closed.set(manifest, results);
      retained.add(manifest.toString());
    } catch (error) {
      outputChannel.appendLine(`Cannot check ${manifest.fsPath}: ${String(error)}`);
    }
    const hash = createHash('sha256');
    hash.update(JSON.stringify([root, text]));
    for (const file of project) {
      if (!active()) return;
      try {
        const bytes = await vscode.workspace.fs.readFile(file);
        hash.update(JSON.stringify([file.fsPath, bytes.length])).update(bytes);
      } catch (error) {
        outputChannel.appendLine(`Cannot read ${file.fsPath}: ${String(error)}`);
      }
    }
    const stamp = hash.digest('hex');
    for (const file of project) {
      if (!active()) return;
      if (isOpen(file)) continue;
      const uri = file.toString();
      let items: ProtocolDiagnostic[] | null;
      try {
        if (!dirty && !doc?.isDirty && saved[uri]?.stamp === stamp) {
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
      if (!isOpen(file)) {
        closed.set(file, converted);
        retained.add(uri);
      }
      if (!dirty && !doc?.isDirty) updated[uri] = { stamp, items };
    }
  }
  if (active()) {
    for (const [uri] of closed) {
      if (!retained.has(uri.toString())) closed.delete(uri);
    }
    if (!dirtyFiles.size) await storage.update(cacheKey, updated);
  }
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
    vscode.window.onDidChangeActiveTextEditor(updateStatus),
    vscode.languages.onDidChangeDiagnostics(event => {
      const current = vscode.window.activeTextEditor?.document.uri.toString();
      if (event.uris.some(uri => uri.toString() === current)) updateStatus();
    }),
    watcher.onDidCreate(scheduleScan), watcher.onDidChange(scheduleScan),
    watcher.onDidDelete(scheduleScan), vscode.workspace.onDidChangeWorkspaceFolders(scheduleScan),
    vscode.workspace.onDidOpenTextDocument(d => {
      if (d.languageId === 'simp') closed.delete(d.uri);
    }),
    vscode.workspace.onDidCloseTextDocument(d => {
      if (d.languageId === 'simp' || path.basename(d.fileName) === 'simp.toml') scheduleScan();
    }),
    vscode.workspace.onDidChangeTextDocument(e => {
      if (e.contentChanges.length && (e.document.languageId === 'simp' ||
          path.basename(e.document.fileName) === 'simp.toml')) scheduleScan();
    }));

  context.subscriptions.push(
    vscode.commands.registerCommand('simp.checkWorkspace', async () => {
      clearTimeout(pending);
      const owner = client;
      if (owner) return vscode.window.withProgress({
        location: vscode.ProgressLocation.Window, title: 'Simp: 检查工作区',
      }, () => scanProjects(owner, ++generation));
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
      } else if (event.affectsConfiguration('simp.workspaceDiagnostics') ||
                 event.affectsConfiguration('simp.diagnosticDelay')) {
        scheduleScan();
      }
    }),
  );

  await restartClient();
}

async function doStartClient(): Promise<void> {
  const config = vscode.workspace.getConfiguration('simp', vscode.workspace.workspaceFolders?.[0]?.uri ?? null);
  const configured = config.get<string>('executablePath', 'simpc');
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
    statusBar.command = 'simp.showServerLog';
    statusBar.text = running ? '$(check) Simp' : '$(debug-disconnect) Simp';
    statusBar.tooltip = running ? executable : 'Simp 语言服务器未连接，点击查看日志';
  });
  try {
    await next.start();
    client = next;
    scheduleScan();
    updateStatus();
    statusBar.show();
    outputChannel.appendLine(`simpc language server started: ${executable} serve`);
  } catch (error) {
    await next.dispose().catch(reason => outputChannel.appendLine(`Cleanup: ${String(reason)}`));
    statusBar.text = '$(error) Simp';
    statusBar.command = 'simp.showServerLog';
    statusBar.tooltip = 'Simp language server failed to start';
    statusBar.show();
    outputChannel.appendLine(`Failed to start \`${executable} serve\`: ${String(error)}`);
    void vscode.window.showErrorMessage(
      'Simp 启动失败。请检查 simp.executablePath 指向的 simpc 可执行文件（需支持 serve --stdio）。',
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
    outputChannel.appendLine(`Error while stopping simpc language server: ${String(error)}`);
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
  const value = (configured || 'simpc').trim() || 'simpc';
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
