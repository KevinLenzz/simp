// Run in a VS Code extension development host on examples/projects/library_desk.
const vscode = require('vscode');
const assert = require('node:assert/strict');

exports.run = async function () {
  const root = vscode.workspace.workspaceFolders[0].uri;
  const uri = vscode.Uri.joinPath(root, 'src', 'main.simp');
  const document = await vscode.workspace.openTextDocument(uri);
  await vscode.window.showTextDocument(document);
  const extension = vscode.extensions.getExtension('simp.simp-language');
  await extension.activate();
  const execute = vscode.commands.executeCommand;
  const position = new vscode.Position(8, 15);
  const definitions = await execute('vscode.executeDefinitionProvider', uri, position);
  assert(definitions.some(d => (d.uri || d.targetUri).path.endsWith('/Library.simp')));
  const hover = await execute('vscode.executeHoverProvider', uri, position);
  assert(hover.some(h => h.contents.some(c => /make\\?_book/.test(c.value || c))), JSON.stringify(hover));
  const symbols = await execute('vscode.executeDocumentSymbolProvider', uri);
  assert(symbols.some(s => s.name === 'books'));
  assert.equal(vscode.languages.getDiagnostics(uri).length, 0);
  await execute('simp.restartServer');
  const after = await execute('vscode.executeDefinitionProvider', uri, position);
  assert(after.length);
  if (process.env.SIMP_TEST_CLOSED) {
    await execute('simp.checkWorkspace');
    assert(await execute('simp.checkWorkspace') > 0, 'Expected cache reuse');
    const target = vscode.Uri.joinPath(root, 'nested', 'src', 'broken.simp');
    const check = () => vscode.languages.getDiagnostics(target)
      .some(d => d.message.includes('missing_value'));
    if (!check()) await new Promise((resolve, reject) => {
      const listener = vscode.languages.onDidChangeDiagnostics(() => {
        if (check()) {
          clearTimeout(timer);
          listener.dispose();
          resolve();
        }
      });
      const timer = setTimeout(() => {
        listener.dispose();
        reject(new Error('No closed-file diagnostics for nested project'));
      }, 15000);
    });
  }
  if (process.env.SIMP_TEST_MANIFEST) {
    const manifest = vscode.Uri.joinPath(root, 'invalid', 'simp.toml');
    await execute('simp.checkWorkspace');
    const issues = vscode.languages.getDiagnostics(manifest);
    assert(issues.some(d => d.source === 'simp' && d.code === 'manifest' &&
      d.message.includes('Invalid module repository')), JSON.stringify(issues));
    const source = vscode.Uri.joinPath(root, 'invalid', 'src', 'main.simp');
    assert(vscode.languages.getDiagnostics(source).some(d => d.message.includes('absent_name')));
  }
  const scratch = await vscode.workspace.openTextDocument({
    language: 'simp', content: 'total := 1\nprint("😀", toatl)\n',
  });
  await vscode.window.showTextDocument(scratch);
  const problem = () => vscode.languages.getDiagnostics(scratch.uri)
    .find(d => d.message.includes('toatl'));
  if (!problem()) await new Promise((resolve, reject) => {
    const watcher = vscode.languages.onDidChangeDiagnostics(() => {
      if (problem()) {
        clearTimeout(timer);
        watcher.dispose();
        resolve();
      }
    });
    const timer = setTimeout(() => {
      watcher.dispose();
      reject(new Error('Missing typo diagnostic'));
    }, 10000);
  });
  assert.equal(scratch.getText(problem().range), 'toatl');
  const fixes = await execute('vscode.executeCodeActionProvider',
    scratch.uri, problem().range, 'quickfix');
  const fix = fixes.find(f => f.title === 'Replace toatl with total');
  assert(fix?.edit);
  assert(await vscode.workspace.applyEdit(fix.edit));
  assert(scratch.getText().includes('😀", total)'));
  await execute('workbench.action.revertAndCloseActiveEditor');
  if (process.env.SIMP_TEST_RESULT) {
    require('node:fs').writeFileSync(process.env.SIMP_TEST_RESULT, 'Simp VS Code host checks OK\n');
  }
  console.log('Simp VS Code host checks OK');
};
