import * as fs from 'node:fs';
import * as path from 'node:path';
import * as vscode from 'vscode';
import {
  Executable,
  LanguageClient,
  LanguageClientOptions,
  TransportKind,
} from 'vscode-languageclient/node';

let client: LanguageClient | undefined;
let outputChannel: vscode.OutputChannel;
let statusBar: vscode.StatusBarItem;
let starting: Promise<void> | undefined;

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  outputChannel = vscode.window.createOutputChannel('Simp Language Server');
  statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Left, 0);
  statusBar.command = 'simp.showServerLog';
  context.subscriptions.push(outputChannel, statusBar);

  context.subscriptions.push(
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

  await startClient();
}

async function startClient(): Promise<void> {
  if (client) {
    return;
  }
  if (starting) {
    await starting;
    return;
  }
  starting = doStartClient();
  try {
    await starting;
  } finally {
    starting = undefined;
  }
}

async function doStartClient(): Promise<void> {
  const config = vscode.workspace.getConfiguration('simp');
  const configured = config.get<string>('executablePath', 'simp');
  const executable = resolveServerPath(configured);
  const serverOptions: Executable = {
    command: executable,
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
      configurationSection: 'simp',
    },
  };
  const next = new LanguageClient(
    'simp',
    'Simp Language Server',
    serverOptions,
    clientOptions,
  );
  try {
    await next.start();
    client = next;
    statusBar.text = '$(check) Simp';
    statusBar.tooltip = 'Simp language server is running';
    statusBar.show();
    outputChannel.appendLine(`simp language server started: ${executable} serve`);
  } catch (error) {
    statusBar.text = '$(error) Simp';
    statusBar.tooltip = 'Simp language server failed to start';
    statusBar.show();
    outputChannel.appendLine(`Failed to start \`${executable} serve\`: ${String(error)}`);
    const action = await vscode.window.showErrorMessage(
      'Simp language server failed to start. Build it with `go build -o simp ./cmd/simp` or set `simp.executablePath`.',
      'Open Settings',
      'Show Log',
    );
    if (action === 'Open Settings') {
      await vscode.commands.executeCommand('workbench.action.openSettings', 'simp.executablePath');
    } else if (action === 'Show Log') {
      outputChannel.show(true);
    }
  }
}

async function stopClient(): Promise<void> {
  const current = client;
  client = undefined;
  if (!current) {
    return;
  }
  try {
    await current.stop();
  } catch (error) {
    outputChannel.appendLine(`Error while stopping simp language server: ${String(error)}`);
  }
}

async function restartClient(): Promise<void> {
  await stopClient();
  await startClient();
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
  await stopClient();
}
